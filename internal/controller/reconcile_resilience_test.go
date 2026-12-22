// SPDX-License-Identifier: Apache-2.0

package controller

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	storagev1 "k8s.io/api/storage/v1"
	"k8s.io/apimachinery/pkg/api/meta"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/tools/events"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	api "github.com/derhornspieler/storage-autoscaler/api/v1alpha1"
)

const (
	resilienceNS = "resilience-a"
	resilienceClaim = "data"
	resiliencePolicy = "policy"
	resilienceClass = "expandable"
)

// A real HTTP exchange against an in-process Prometheus-compatible server
// exercises the reconciler's actual query/error path. No external Prometheus,
// cloud account, kubelet, or live CSI backend is needed.
type resilienceMetrics struct {
	used string
	capacity string
	inodesUsed string
	inodes string
	health string
	outage bool
	empty bool
	stale bool
	malformed bool
}

func defaultResilienceMetrics() resilienceMetrics {
	return resilienceMetrics{used: "90", capacity: "100", inodesUsed: "1", inodes: "100", health: "0"}
}

func resiliencePrometheus(t *testing.T, sample func(string) resilienceMetrics) string {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		query := req.URL.Query().Get("query")
		if req.URL.Path != "/api/v1/query" || !strings.Contains(query, "namespace=") || !strings.Contains(query, "persistentvolumeclaim=") {
			http.Error(w, "claim-scoped instant query required", http.StatusBadRequest)
			return
		}
		m := sample(query)
		if m.outage {
			http.Error(w, "metrics unavailable", http.StatusServiceUnavailable)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		if m.malformed {
            fmt.Fprint(w, `{"status":`)
            return
        }
        // Model the empty vector returned when the selector filters old samples.
        if m.empty || (m.stale && strings.Contains(query, "timestamp(") && strings.Contains(query, ">= time() - 120")) {
			fmt.Fprint(w, `{"status":"success","data":{"resultType":"vector","result":[]}}`)
			return
		}
		var value string
		switch {
		case strings.Contains(query, "kubelet_volume_stats_used_bytes"):
			value = m.used
		case strings.Contains(query, "kubelet_volume_stats_capacity_bytes"):
			value = m.capacity
		case strings.Contains(query, "kubelet_volume_stats_inodes_used"):
			value = m.inodesUsed
		case strings.Contains(query, "kubelet_volume_stats_inodes"):
			value = m.inodes
		case strings.Contains(query, "kubelet_volume_stats_health_abnormal"):
			value = m.health
		default:
			http.Error(w, "unexpected metric", http.StatusBadRequest)
			return
		}
		fmt.Fprintf(w, `{"status":"success","data":{"resultType":"vector","result":[{"metric":{},"value":[%d,%q]}]}}`, time.Now().Unix(), value)
	}))
	t.Cleanup(server.Close)
	return server.URL
}

func resilienceScheme(t *testing.T) *runtime.Scheme {
	t.Helper()
	scheme := runtime.NewScheme()
	for _, add := range []func(*runtime.Scheme) error{corev1.AddToScheme, storagev1.AddToScheme, api.AddToScheme} {
		if err := add(scheme); err != nil { t.Fatal(err) }
	}
	return scheme
}

func resilienceObjects(ns, name, driver, promURL string) (*api.VolumeAutoscaler, *corev1.PersistentVolumeClaim, *corev1.PersistentVolume, *storagev1.StorageClass) {
	size := resource.MustParse("2Gi")
	increase := resource.MustParse("1Gi")
	enabled := true
	class := resilienceClass
	pvName := ns + "-" + name
	va := &api.VolumeAutoscaler{
		ObjectMeta: metav1.ObjectMeta{Namespace: ns, Name: resiliencePolicy, Generation: 1},
		Spec: api.VolumeAutoscalerSpec{
			Target: api.VolumeAutoscalerTarget{PVCName:name},
			PrometheusURL: promURL, ThresholdPercent: 75, MaxSize: resource.MustParse("4Gi"),
			IncreasePercent: 1, IncreaseMinimum: &increase,
			PollInterval: &metav1.Duration{Duration:15*time.Second},
			CooldownPeriod: &metav1.Duration{Duration:time.Minute},
		},
	}
	pvc := &corev1.PersistentVolumeClaim{
		ObjectMeta: metav1.ObjectMeta{Namespace: ns, Name: name, Labels: map[string]string{"role":"scale"}},
		Spec: corev1.PersistentVolumeClaimSpec{
			VolumeName: pvName, StorageClassName: &class,
			Resources: corev1.VolumeResourceRequirements{Requests:corev1.ResourceList{corev1.ResourceStorage:size}},
		},
		Status: corev1.PersistentVolumeClaimStatus{Phase:corev1.ClaimBound, Capacity:corev1.ResourceList{corev1.ResourceStorage:size}},
	}
	pv := &corev1.PersistentVolume{
		ObjectMeta: metav1.ObjectMeta{Name:pvName},
		Spec: corev1.PersistentVolumeSpec{
			PersistentVolumeSource:corev1.PersistentVolumeSource{CSI:&corev1.CSIPersistentVolumeSource{
				Driver:driver, VolumeHandle:pvName,
			}},
		},
	}
	sc := &storagev1.StorageClass{ObjectMeta:metav1.ObjectMeta{Name:class}, Provisioner:driver, AllowVolumeExpansion:&enabled}
	return va,pvc,pv,sc
}

func resilienceReconciler(t *testing.T, objects ...client.Object) *VolumeAutoscalerReconciler {
	t.Helper()
	scheme := resilienceScheme(t)
	return &VolumeAutoscalerReconciler{
		Scheme:scheme,
		Client:fake.NewClientBuilder().WithScheme(scheme).
			WithStatusSubresource(&api.VolumeAutoscaler{}, &corev1.PersistentVolumeClaim{}).
			WithObjects(objects...).Build(),
		Recorder:events.NewFakeRecorder(100),
	}
}

func runResilienceReconcile(t *testing.T, r *VolumeAutoscalerReconciler, ns string) {
	t.Helper()
	result, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName:types.NamespacedName{Namespace:ns,Name:resiliencePolicy}})
	if err != nil { t.Fatal(err) }
	if result.RequeueAfter != 15*time.Second { t.Fatalf("expected 15s poll, got %v",result) }
}

func resiliencePVC(t *testing.T, r *VolumeAutoscalerReconciler, ns, name string) *corev1.PersistentVolumeClaim {
	t.Helper()
	var pvc corev1.PersistentVolumeClaim
	if err := r.Get(context.Background(),types.NamespacedName{Namespace:ns,Name:name},&pvc); err != nil { t.Fatal(err) }
	return &pvc
}

func resilienceVA(t *testing.T, r *VolumeAutoscalerReconciler, ns string) *api.VolumeAutoscaler {
	t.Helper()
	var va api.VolumeAutoscaler
	if err := r.Get(context.Background(),types.NamespacedName{Namespace:ns,Name:resiliencePolicy},&va); err != nil { t.Fatal(err) }
	return &va
}

func assertResilienceRequest(t *testing.T, pvc *corev1.PersistentVolumeClaim, want string) {
	t.Helper()
	got := pvc.Spec.Resources.Requests[corev1.ResourceStorage]
	if got.Cmp(resource.MustParse(want)) != 0 { t.Fatalf("%s/%s request=%s want=%s",pvc.Namespace,pvc.Name,got.String(),want) }
}

func TestReconcileResilienceFaults(t *testing.T) {
	type mutateFn func(*api.VolumeAutoscaler,*corev1.PersistentVolumeClaim,*corev1.PersistentVolume,*storagev1.StorageClass,*resilienceMetrics)
	cases := []struct{
		name string
		mutate mutateFn
		request string
		count int32
		reason string
	}{
		{name:"byte pressure",request:"3Gi",count:1,reason:"Polling"},
		{name:"no pressure",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.used="20"},request:"2Gi",reason:"Polling"},
		{name:"metrics outage",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.outage=true},request:"2Gi",reason:"PollError"},
		{name:"missing metrics",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.empty=true},request:"2Gi",reason:"PollError"},
		{name:"NaN usage",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.used="NaN"},request:"2Gi",reason:"PollError"},
		{name:"zero capacity",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.capacity="0"},request:"2Gi",reason:"PollError"},
		{name:"inode only",mutate:func(v *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){v.Spec.InodeThresholdPercent=80;m.used="20";m.inodesUsed="90"},request:"3Gi",count:1,reason:"Polling"},
		{name:"inode disabled",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.used="20";m.inodesUsed="90"},request:"2Gi",reason:"Polling"},
		{name:"abnormal CSI health",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,m *resilienceMetrics){m.health="1"},request:"2Gi",reason:"Polling"},
		{name:"nonexpandable class",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,s *storagev1.StorageClass,_ *resilienceMetrics){enabled:=false;s.AllowVolumeExpansion=&enabled},request:"2Gi",reason:"Polling"},
		{name:"expansion capability absent",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,s *storagev1.StorageClass,_ *resilienceMetrics){s.AllowVolumeExpansion=nil},request:"2Gi",reason:"Polling"},
		{name:"not CSI",mutate:func(_ *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,p *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){p.Spec.CSI=nil},request:"2Gi",reason:"Polling"},
		{name:"CSI resize pending",mutate:func(_ *api.VolumeAutoscaler,p *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){p.Spec.Resources.Requests[corev1.ResourceStorage]=resource.MustParse("3Gi")},request:"3Gi",reason:"Polling"},
		{name:"filesystem resize pending",mutate:func(_ *api.VolumeAutoscaler,p *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){p.Status.Conditions=[]corev1.PersistentVolumeClaimCondition{{Type:corev1.PersistentVolumeClaimFileSystemResizePending,Status:corev1.ConditionTrue}}},request:"2Gi",reason:"Polling"},
		{name:"CSI allocated resize failure",mutate:func(_ *api.VolumeAutoscaler,p *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){p.Status.AllocatedResourceStatuses=map[corev1.ResourceName]corev1.ClaimResourceStatus{corev1.ResourceStorage:corev1.ClaimResourceStatus("ControllerResizeFailed")}},request:"2Gi",reason:"Polling"},
		{name:"raw block",mutate:func(_ *api.VolumeAutoscaler,p *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){mode:=corev1.PersistentVolumeBlock;p.Spec.VolumeMode=&mode},request:"2Gi",reason:"Polling"},
		{name:"unbound",mutate:func(_ *api.VolumeAutoscaler,p *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){p.Status.Phase=corev1.ClaimPending},request:"2Gi",reason:"Polling"},
		{name:"cooldown timestamp invalid",mutate:func(_ *api.VolumeAutoscaler,p *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){p.Annotations=map[string]string{lastScaleAnnotation:"invalid"}},request:"2Gi",reason:"Polling"},
		{name:"already at cap",mutate:func(v *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){v.Spec.MaxSize=resource.MustParse("2Gi")},request:"2Gi",reason:"Polling"},
		{name:"clamp to cap",mutate:func(v *api.VolumeAutoscaler,_ *corev1.PersistentVolumeClaim,_ *corev1.PersistentVolume,_ *storagev1.StorageClass,_ *resilienceMetrics){v.Spec.MaxSize=resource.MustParse("2500Mi")},request:"2500Mi",count:1,reason:"Polling"},
	}
	for _, driver := range []string{"ebs.csi.aws.com","disk.csi.azure.com","pd.csi.storage.gke.io","driver.longhorn.io","example.com/custom-csi"} {
		for _, tc := range cases {
			t.Run(driver+"/"+tc.name,func(t *testing.T){
				m := defaultResilienceMetrics()
				va,pvc,pv,sc := resilienceObjects(resilienceNS,resilienceClaim,driver,"")
				if tc.mutate != nil { tc.mutate(va,pvc,pv,sc,&m) }
				va.Spec.PrometheusURL = resiliencePrometheus(t,func(string) resilienceMetrics{return m})
				r := resilienceReconciler(t,va,pvc,pv,sc)
				runResilienceReconcile(t,r,resilienceNS)
				got := resiliencePVC(t,r,resilienceNS,resilienceClaim)
				assertResilienceRequest(t,got,tc.request)
				status := resilienceVA(t,r,resilienceNS).Status
				if status.TotalScaleEvents != tc.count {t.Fatalf("scale events=%d want=%d",status.TotalScaleEvents,tc.count)}
				cond := meta.FindStatusCondition(status.Conditions,conditionReady)
				if cond==nil || cond.Reason!=tc.reason {t.Fatalf("ready condition=%+v want=%s",cond,tc.reason)}
				if tc.count>0 && got.Annotations[lastScaleAnnotation]=="" {t.Fatal("missing persistent resize timestamp")}
			})
		}
	}
}

func TestReconcileRecoversFromMetricsOutage(t *testing.T) {
	var mu sync.Mutex
	m := defaultResilienceMetrics()
	m.outage=true
	url := resiliencePrometheus(t,func(string) resilienceMetrics {mu.Lock();defer mu.Unlock();return m})
	va,pvc,pv,sc := resilienceObjects(resilienceNS,resilienceClaim,"example.com/custom-csi",url)
	r := resilienceReconciler(t,va,pvc,pv,sc)
	runResilienceReconcile(t,r,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,r,resilienceNS,resilienceClaim),"2Gi")
	mu.Lock();m.outage=false;mu.Unlock()
	runResilienceReconcile(t,r,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,r,resilienceNS,resilienceClaim),"3Gi")
	got := resilienceVA(t,r,resilienceNS)
	if got.Status.TotalScaleEvents!=1 || !meta.IsStatusConditionTrue(got.Status.Conditions,conditionReady) {t.Fatalf("did not recover: %+v",got.Status)}
}

func TestReconcileRestartPendingCooldownAndCap(t *testing.T) {
	ctx := context.Background()
	url := resiliencePrometheus(t,func(string) resilienceMetrics{return defaultResilienceMetrics()})
	va,pvc,pv,sc := resilienceObjects(resilienceNS,resilienceClaim,"example.com/custom-csi",url)
	first := resilienceReconciler(t,va,pvc,pv,sc)
	runResilienceReconcile(t,first,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,first,resilienceNS,resilienceClaim),"3Gi")

	// Recreate the reconciler, retaining only externally stored objects.
	restarted := &VolumeAutoscalerReconciler{Client:first.Client,Scheme:first.Scheme,Recorder:events.NewFakeRecorder(100)}
	runResilienceReconcile(t,restarted,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,restarted,resilienceNS,resilienceClaim),"3Gi")
	if got:=resilienceVA(t,restarted,resilienceNS).Status.TotalScaleEvents;got!=1 {t.Fatalf("duplicate scale event pending: %d",got)}

	// Simulate CSI convergence, then verify cooldown blocks growth despite
	// pressure and room before maxSize.
	current := resiliencePVC(t,restarted,resilienceNS,resilienceClaim)
	current.Status.Capacity[corev1.ResourceStorage]=resource.MustParse("3Gi")
	if err:=restarted.Status().Update(ctx,current);err!=nil {t.Fatal(err)}
	runResilienceReconcile(t,restarted,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,restarted,resilienceNS,resilienceClaim),"3Gi")

	// Simulate lost CR status after PVC patch: the PVC annotation alone
	// must preserve cooldown across a reconciler restart.
	state := resilienceVA(t,restarted,resilienceNS)
	state.Status=api.VolumeAutoscalerStatus{}
	if err:=restarted.Status().Update(ctx,state);err!=nil {t.Fatal(err)}
	runResilienceReconcile(t,restarted,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,restarted,resilienceNS,resilienceClaim),"3Gi")
	if got:=resilienceVA(t,restarted,resilienceNS).Status.TotalScaleEvents;got!=0 {t.Fatalf("duplicate expansion after lost status: %d",got)}

	// Advance the persisted timestamp rather than sleeping for a real cloud
	// cooldown. This represents a backend ready for another resize.
	current=resiliencePVC(t,restarted,resilienceNS,resilienceClaim)
	current.Annotations[lastScaleAnnotation]=time.Now().Add(-2*time.Minute).UTC().Format(time.RFC3339Nano)
	if err:=restarted.Update(ctx,current);err!=nil {t.Fatal(err)}
	runResilienceReconcile(t,restarted,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,restarted,resilienceNS,resilienceClaim),"4Gi")
	current=resiliencePVC(t,restarted,resilienceNS,resilienceClaim)
	current.Status.Capacity[corev1.ResourceStorage]=resource.MustParse("4Gi")
	if err:=restarted.Status().Update(ctx,current);err!=nil {t.Fatal(err)}
	current=resiliencePVC(t,restarted,resilienceNS,resilienceClaim)
	current.Annotations[lastScaleAnnotation]=time.Now().Add(-2*time.Minute).UTC().Format(time.RFC3339Nano)
	if err:=restarted.Update(ctx,current);err!=nil {t.Fatal(err)}
	state=resilienceVA(t,restarted,resilienceNS)
	state.Status.PVCs[0].LastScaleTime=&metav1.Time{Time:time.Now().Add(-2*time.Minute)}
	if err:=restarted.Status().Update(ctx,state);err!=nil {t.Fatal(err)}
	runResilienceReconcile(t,restarted,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,restarted,resilienceNS,resilienceClaim),"4Gi")
	if got:=resilienceVA(t,restarted,resilienceNS).Status.TotalScaleEvents;got!=1 {t.Fatalf("unexpected additional event: %d",got)}
}

func TestReconcileSelectorConcurrentNamespaces(t *testing.T) {
	const other="resilience-b"
	url := resiliencePrometheus(t,func(query string) resilienceMetrics{
		m:=defaultResilienceMetrics()
		// The same claim name in separate namespaces must result in a
		// separate claim-scoped query and independent reconciliation.
		if !strings.Contains(query,`namespace="resilience-a"`) && !strings.Contains(query,`namespace="resilience-b"`) {m.outage=true}
		return m
	})
	a,pvcA,pvA,sc := resilienceObjects(resilienceNS,"data","example.com/custom-csi",url)
	b,pvcB,pvB,_ := resilienceObjects(other,"data","example.com/custom-csi",url)
	_,ignored,pvIgnored,_:=resilienceObjects(resilienceNS,"ignored","example.com/custom-csi",url)
	ignored.Labels["role"]="other"
	for _,va:=range []*api.VolumeAutoscaler{a,b} {va.Spec.Target=api.VolumeAutoscalerTarget{Selector:&metav1.LabelSelector{MatchLabels:map[string]string{"role":"scale"}}}}
	r:=resilienceReconciler(t,a,b,pvcA,pvcB,ignored,pvA,pvB,pvIgnored,sc)
	// A alone cannot select B even though the names and labels match.
	runResilienceReconcile(t,r,resilienceNS)
	assertResilienceRequest(t,resiliencePVC(t,r,other,"data"),"2Gi")
	assertResilienceRequest(t,resiliencePVC(t,r,resilienceNS,"ignored"),"2Gi")
	errs := make(chan error,2)
	for _,ns:=range []string{resilienceNS,other} {
		go func(ns string){ _,err:=r.Reconcile(context.Background(),ctrl.Request{NamespacedName:types.NamespacedName{Namespace:ns,Name:resiliencePolicy}});errs<-err }(ns)
	}
	for i:=0;i<2;i++ {if err:=<-errs;err!=nil {t.Fatal(err)}}
	for _,ns:=range []string{resilienceNS,other}{
		assertResilienceRequest(t,resiliencePVC(t,r,ns,"data"),"3Gi")
		if status:=resilienceVA(t,r,ns).Status;status.TotalScaleEvents!=1 || len(status.PVCs)!=1 || status.PVCs[0].Name!="data" {t.Fatalf("namespace %s isolated status incorrect: %+v",ns,status)}
	}
	assertResilienceRequest(t,resiliencePVC(t,r,resilienceNS,"ignored"),"2Gi")
}

func TestReconcileFaultRecovery(t *testing.T) {
    for _, fault := range []string{"stale", "malformed JSON", "missing", "CSI failure"} {
        t.Run(fault, func(t *testing.T) {
            var mu sync.Mutex
            m := defaultResilienceMetrics()
            m.stale = fault == "stale"
            m.malformed = fault == "malformed JSON"
            m.empty = fault == "missing"
            url := resiliencePrometheus(t, func(string) resilienceMetrics {
                mu.Lock()
                defer mu.Unlock()
                return m
            })
            va, pvc, pv, sc := resilienceObjects(resilienceNS, resilienceClaim, "example.com/test-csi", url)
            if fault == "CSI failure" {
                pvc.Status.AllocatedResourceStatuses = map[corev1.ResourceName]corev1.ClaimResourceStatus{
                    corev1.ResourceStorage: corev1.ClaimResourceStatus("ControllerResizeFailed"),
                }
            }
            r := resilienceReconciler(t, va, pvc, pv, sc)
            for i := 0; i < 2; i++ {
                runResilienceReconcile(t, r, resilienceNS)
                assertResilienceRequest(t, resiliencePVC(t, r, resilienceNS, resilienceClaim), "2Gi")
                if resilienceVA(t, r, resilienceNS).Status.TotalScaleEvents != 0 {
                    t.Fatal("scale event while fault active")
                }
            }
            if fault == "CSI failure" {
                current := resiliencePVC(t, r, resilienceNS, resilienceClaim)
                current.Status.AllocatedResourceStatuses = nil
                if err := r.Status().Update(context.Background(), current); err != nil {
                    t.Fatal(err)
                }
            }
            mu.Lock()
            m = defaultResilienceMetrics()
            mu.Unlock()
            for i := 0; i < 2; i++ {
                runResilienceReconcile(t, r, resilienceNS)
            }
            assertResilienceRequest(t, resiliencePVC(t, r, resilienceNS, resilienceClaim), "3Gi")
            if resilienceVA(t, r, resilienceNS).Status.TotalScaleEvents != 1 {
                t.Fatal("expected one expansion after recovery")
            }
        })
    }
}
