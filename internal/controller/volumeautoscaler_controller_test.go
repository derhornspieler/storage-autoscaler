package controller

import (
 "context"
 "testing"
 "time"
 corev1 "k8s.io/api/core/v1"
 storagev1 "k8s.io/api/storage/v1"
 "k8s.io/apimachinery/pkg/api/resource"
 metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
 "k8s.io/apimachinery/pkg/runtime"
 "sigs.k8s.io/controller-runtime/pkg/client/fake"
 api "github.com/derhornspieler/svc-aegisgroup-storage-autoscaler/api/v1alpha1"
)

func TestSafetyChecksAcrossDrivers(t *testing.T) {
 for _, driver := range []string{"ebs.csi.aws.com","driver.longhorn.io","disk.csi.azure.com","csi.vsphere.vmware.com","rook-ceph.rbd.csi.ceph.com"} {
  t.Run(driver,func(t *testing.T){
   scheme:=runtime.NewScheme()
   if err:=corev1.AddToScheme(scheme);err!=nil {t.Fatal(err)}
   if err:=storagev1.AddToScheme(scheme);err!=nil {t.Fatal(err)}
   enabled:=true
   scName:="expandable"
   size:=resource.MustParse("10Gi")
   sc:= &storagev1.StorageClass{ObjectMeta:metav1.ObjectMeta{Name:scName},Provisioner:driver,AllowVolumeExpansion:&enabled}
   pv:= &corev1.PersistentVolume{ObjectMeta:metav1.ObjectMeta{Name:"pv"},Spec:corev1.PersistentVolumeSpec{PersistentVolumeSource:corev1.PersistentVolumeSource{CSI:&corev1.CSIPersistentVolumeSource{Driver:driver,VolumeHandle:"volume"}}}}
   pvc:= &corev1.PersistentVolumeClaim{ObjectMeta:metav1.ObjectMeta{Name:"data",Namespace:"default"},Spec:corev1.PersistentVolumeClaimSpec{VolumeName:"pv",StorageClassName:&scName,Resources:corev1.VolumeResourceRequirements{Requests:corev1.ResourceList{corev1.ResourceStorage:size}}},Status:corev1.PersistentVolumeClaimStatus{Phase:corev1.ClaimBound,Capacity:corev1.ResourceList{corev1.ResourceStorage:size}}}
   va:= &api.VolumeAutoscaler{Spec:api.VolumeAutoscalerSpec{MaxSize:resource.MustParse("30Gi")}}
   r:= &VolumeAutoscalerReconciler{Client:fake.NewClientBuilder().WithScheme(scheme).WithObjects(sc,pv).Build()}
   check:=func()error{return r.safetyChecks(context.Background(),va,pvc,&api.PVCStatus{},time.Hour)}
   if err:=check();err!=nil {t.Fatalf("eligible volume rejected: %v",err)}
   pvc.Spec.Resources.Requests[corev1.ResourceStorage]=resource.MustParse("20Gi")
   if err:=check();err==nil {t.Fatal("pending expansion allowed")}
   pvc.Spec.Resources.Requests[corev1.ResourceStorage]=size
   pvc.Annotations=map[string]string{lastScaleAnnotation:time.Now().Format(time.RFC3339Nano)}
   if err:=check();err==nil {t.Fatal("cooldown ignored")}
  })
 }
}
func TestCalculateNewSizeCap(t *testing.T) {
 r:=&VolumeAutoscalerReconciler{}
 va:=&api.VolumeAutoscaler{Spec:api.VolumeAutoscalerSpec{MaxSize:resource.MustParse("11Gi"),IncreasePercent:50}}
 current:=resource.MustParse("10Gi")
 want:=resource.MustParse("11Gi")
 got:=r.calculateNewSize(va,&current)
 if got.Cmp(want)!=0 {t.Fatalf("got %s, want %s",got.String(),want.String())}
}
