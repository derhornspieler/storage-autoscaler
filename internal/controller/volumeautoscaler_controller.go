/*
Copyright 2026 Volume Autoscaler Authors.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

package controller

import (
	"context"
	"fmt"
	"math"
	"sync"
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
	logf "sigs.k8s.io/controller-runtime/pkg/log"

	autoscalingv1alpha1 "github.com/derhornspieler/storage-autoscaler/api/v1alpha1"
	appmetrics "github.com/derhornspieler/storage-autoscaler/internal/metrics"
	promclient "github.com/derhornspieler/storage-autoscaler/internal/prometheus"
)

const (
	conditionReady     = "Ready"
	defaultPollSecs    = 60
	defaultCooldownSec = 300
	requeueOnError     = 30 * time.Second

)

// promClientCache stores Prometheus clients keyed by URL to avoid re-creating them.
var (
	promClients   = make(map[string]*promclient.Client)
	promClientsMu sync.Mutex
)

func getPromClient(url string) *promclient.Client {
	promClientsMu.Lock()
	defer promClientsMu.Unlock()
	if c, ok := promClients[url]; ok {
		return c
	}
	c := promclient.NewClient(url)
	promClients[url] = c
	return c
}

// VolumeAutoscalerReconciler reconciles a VolumeAutoscaler object.
type VolumeAutoscalerReconciler struct {
	client.Client
	Scheme   *runtime.Scheme
	Recorder events.EventRecorder
}

// +kubebuilder:rbac:groups=autoscaling.volume-autoscaler.io,resources=volumeautoscalers,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=autoscaling.volume-autoscaler.io,resources=volumeautoscalers/status,verbs=get;update;patch
// +kubebuilder:rbac:groups=autoscaling.volume-autoscaler.io,resources=volumeautoscalers/finalizers,verbs=update
// +kubebuilder:rbac:groups="",resources=persistentvolumeclaims,verbs=get;list;watch;patch
// +kubebuilder:rbac:groups="",resources=persistentvolumes,verbs=get;list;watch
// +kubebuilder:rbac:groups=storage.k8s.io,resources=storageclasses,verbs=get;list;watch
// +kubebuilder:rbac:groups=events.k8s.io,resources=events,verbs=create;patch
// +kubebuilder:rbac:groups=coordination.k8s.io,resources=leases,verbs=get;list;watch;create;update;patch;delete


const lastScaleAnnotation = "volume-autoscaler.io/last-expansion"

func (r *VolumeAutoscalerReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
  log := logf.FromContext(ctx)
  start := time.Now()
  defer func(){ appmetrics.ReconcileDurationSeconds.Observe(time.Since(start).Seconds()) }()
  var va autoscalingv1alpha1.VolumeAutoscaler
  if err := r.Get(ctx, req.NamespacedName, &va); err != nil { return ctrl.Result{}, client.IgnoreNotFound(err) }
  interval := time.Minute
  if va.Spec.PollInterval != nil && va.Spec.PollInterval.Duration >= 15*time.Second { interval = va.Spec.PollInterval.Duration }
  cooldown := 5*time.Minute
  if va.Spec.CooldownPeriod != nil && va.Spec.CooldownPeriod.Duration > 0 { cooldown = va.Spec.CooldownPeriod.Duration }
  pvcs, err := r.resolvePVCs(ctx, &va)
  if err != nil || len(pvcs)==0 {
    r.setCondition(&va, metav1.ConditionFalse, "NoPVCsFound", "No matching PVCs or invalid target")
    return ctrl.Result{RequeueAfter:interval}, r.Status().Update(ctx,&va)
  }
  url := va.Spec.PrometheusURL
  if url == "" { url = "http://prometheus.monitoring.svc.cluster.local:9090" }
  prom := getPromClient(url)
  previous := map[string]autoscalingv1alpha1.PVCStatus{}
  for _, status := range va.Status.PVCs { previous[status.Name] = status }
  va.Status.PVCs = nil
  now := metav1.Now()
  va.Status.LastPollTime = &now
  va.Status.ObservedGeneration = va.Generation
  healthy := true
  threshold := va.Spec.ThresholdPercent
  if threshold == 0 { threshold = 80 }
  for i := range pvcs {
    pvc := &pvcs[i]
    current := pvc.Status.Capacity[corev1.ResourceStorage]
    status := previous[pvc.Name]
    status.Name = pvc.Name
    status.CurrentSize = current
    labels := fmt.Sprintf("{namespace=%q,persistentvolumeclaim=%q}",pvc.Namespace,pvc.Name)
    // Instant aggregate timestamps reflect evaluation time. Filter each
    // source series before max so a stale high value cannot win.
    query := func(metric string) (float64,error) {
      series := metric+labels
      if metric == "kubelet_volume_stats_health_abnormal" {
        return prom.Query(ctx,"max("+series+")")
      }
      return prom.Query(ctx,"max("+series+" and (timestamp("+series+") >= time() - 120))")
    }
    used, e1 := query("kubelet_volume_stats_used_bytes")
    capacity, e2 := query("kubelet_volume_stats_capacity_bytes")
    if e1 != nil || e2 != nil || !finite(used) || !finite(capacity) || used < 0 || capacity <= 0 {
      healthy = false
      appmetrics.PollErrorsTotal.WithLabelValues(va.Namespace,va.Name,"prometheus_query").Inc()
      va.Status.PVCs = append(va.Status.PVCs,status)
      continue
    }
    status.UsageBytes = int64(used)
    status.UsagePercent = int32(math.Min(100,math.Round(100*used/capacity)))
    appmetrics.PVCUsagePercent.WithLabelValues(pvc.Namespace,pvc.Name,va.Name).Set(float64(status.UsagePercent))
    crossed := 100*used/capacity >= float64(threshold)
    if va.Spec.InodeThresholdPercent > 0 {
      iu, ie := query("kubelet_volume_stats_inodes_used")
      it, te := query("kubelet_volume_stats_inodes")
      crossed = crossed || (ie == nil && te == nil && finite(iu) && finite(it) && iu >= 0 && it > 0 && 100*iu/it >= float64(va.Spec.InodeThresholdPercent))
    }
    if !crossed && va.Spec.ForecastSeconds > 0 {
      predicted, err := prom.Query(ctx,fmt.Sprintf("max(predict_linear(kubelet_volume_stats_used_bytes%s[6h], %d) and (timestamp(kubelet_volume_stats_used_bytes%s) >= time() - 120))",labels,va.Spec.ForecastSeconds,labels))
      crossed = err == nil && finite(predicted) && predicted > used && 100*predicted/capacity >= float64(threshold)
    }
    if crossed {
      if abnormal, err := query("kubelet_volume_stats_health_abnormal"); err == nil && abnormal > 0 {
        log.Info("Unhealthy PVC; expansion skipped","pvc",pvc.Name)
      } else if err := r.safetyChecks(ctx,&va,pvc,&status,cooldown); err != nil {
        log.Info("Expansion blocked","pvc",pvc.Name,"reason",err.Error())
      } else {
        size := r.calculateNewSize(&va,&current)
        if size.Cmp(current)>0 {
          patch := client.MergeFromWithOptions(pvc.DeepCopy(), client.MergeFromWithOptimisticLock{})
          if pvc.Annotations == nil { pvc.Annotations = map[string]string{} }
          pvc.Annotations[lastScaleAnnotation] = now.Time.UTC().Format(time.RFC3339Nano)
          pvc.Spec.Resources.Requests[corev1.ResourceStorage] = size
          if err := r.Patch(ctx,pvc,patch); err != nil {
            healthy = false
            log.Error(err,"PVC expansion request failed","pvc",pvc.Name)
            appmetrics.PollErrorsTotal.WithLabelValues(va.Namespace,va.Name,"patch_pvc").Inc()
          } else {
            status.LastScaleTime = &now
            status.LastScaleSize = &size
            va.Status.TotalScaleEvents++
            appmetrics.ScaleEventsTotal.WithLabelValues(pvc.Namespace,pvc.Name,va.Name).Inc()
            r.Recorder.Eventf(&va,nil,corev1.EventTypeNormal,"ExpansionRequested","ExpandVolume","Requested %s for PVC %s",size.String(),pvc.Name)
          }
        }
      }
    }
    va.Status.PVCs = append(va.Status.PVCs,status)
  }
  if healthy { r.setCondition(&va,metav1.ConditionTrue,"Polling","Polling volume metrics") } else { r.setCondition(&va,metav1.ConditionFalse,"PollError","Metrics or expansion request failed; retrying") }
  return ctrl.Result{RequeueAfter:interval},r.Status().Update(ctx,&va)
}

func finite(v float64) bool { return !math.IsNaN(v) && !math.IsInf(v,0) }

// resolvePVCs returns the PVCs targeted by the VolumeAutoscaler CR.
func (r *VolumeAutoscalerReconciler) resolvePVCs(ctx context.Context, va *autoscalingv1alpha1.VolumeAutoscaler) ([]corev1.PersistentVolumeClaim, error) {
	if (va.Spec.Target.PVCName != "") == (va.Spec.Target.Selector != nil) {
		return nil, fmt.Errorf("specify exactly one target")
	}
	if va.Spec.Target.PVCName != "" {
		var pvc corev1.PersistentVolumeClaim
		if err := r.Get(ctx, types.NamespacedName{
			Namespace: va.Namespace,
			Name:      va.Spec.Target.PVCName,
		}, &pvc); err != nil {
			return nil, err
		}
		return []corev1.PersistentVolumeClaim{pvc}, nil
	}

	if va.Spec.Target.Selector != nil {
		if len(va.Spec.Target.Selector.MatchLabels) == 0 && len(va.Spec.Target.Selector.MatchExpressions) == 0 { return nil, fmt.Errorf("empty selector is not allowed") }
		selector, err := metav1.LabelSelectorAsSelector(va.Spec.Target.Selector)
		if err != nil {
			return nil, fmt.Errorf("invalid label selector: %w", err)
		}
		var pvcList corev1.PersistentVolumeClaimList
		if err := r.List(ctx, &pvcList,
			client.InNamespace(va.Namespace),
			client.MatchingLabelsSelector{Selector: selector},
		); err != nil {
			return nil, err
		}
		return pvcList.Items, nil
	}

	return nil, fmt.Errorf("target must specify either pvcName or selector")
}


func (r *VolumeAutoscalerReconciler) safetyChecks(ctx context.Context, va *autoscalingv1alpha1.VolumeAutoscaler, pvc *corev1.PersistentVolumeClaim, status *autoscalingv1alpha1.PVCStatus, cooldown time.Duration) error {
  if pvc.Status.Phase != corev1.ClaimBound || pvc.Spec.VolumeName == "" || pvc.DeletionTimestamp != nil { return fmt.Errorf("PVC is not bound and available") }
  if pvc.Spec.VolumeMode != nil && *pvc.Spec.VolumeMode == corev1.PersistentVolumeBlock { return fmt.Errorf("raw block volume lacks filesystem utilization metrics") }
  current := pvc.Status.Capacity[corev1.ResourceStorage]
  requested := pvc.Spec.Resources.Requests[corev1.ResourceStorage]
  if current.Sign() <= 0 || requested.Cmp(current)>0 { return fmt.Errorf("capacity unavailable or resize pending") }
  for _, condition := range pvc.Status.Conditions {
    if condition.Status == corev1.ConditionTrue { return fmt.Errorf("PVC condition %s is active",condition.Type) }
  }
  if len(pvc.Status.AllocatedResourceStatuses)>0 { return fmt.Errorf("PVC resource resize status is active") }
  if current.Cmp(va.Spec.MaxSize)>=0 { return fmt.Errorf("maximum size reached") }
  if status.LastScaleTime != nil && time.Since(status.LastScaleTime.Time)<cooldown { return fmt.Errorf("cooldown active") }
  if stamp := pvc.Annotations[lastScaleAnnotation]; stamp != "" {
    last, err := time.Parse(time.RFC3339Nano,stamp)
    if err != nil || time.Since(last)<cooldown { return fmt.Errorf("PVC expansion cooldown active or timestamp invalid") }
  }
  if pvc.Spec.StorageClassName == nil || *pvc.Spec.StorageClassName == "" { return fmt.Errorf("no expandable StorageClass") }
  var sc storagev1.StorageClass
  if err := r.Get(ctx,types.NamespacedName{Name:*pvc.Spec.StorageClassName},&sc); err != nil { return err }
  if sc.AllowVolumeExpansion == nil || !*sc.AllowVolumeExpansion { return fmt.Errorf("StorageClass does not allow expansion") }
  var pv corev1.PersistentVolume
  if err := r.Get(ctx,types.NamespacedName{Name:pvc.Spec.VolumeName},&pv); err != nil { return err }
  if pv.Spec.CSI == nil { return fmt.Errorf("PV is not CSI-backed") }
  return nil
}

// calculateNewSize computes the target size after expansion.
func (r *VolumeAutoscalerReconciler) calculateNewSize(
	va *autoscalingv1alpha1.VolumeAutoscaler,
	currentSize *resource.Quantity,
) resource.Quantity {
	increasePercent := va.Spec.IncreasePercent
	if increasePercent == 0 {
		increasePercent = 20
	}

	// Calculate percentage-based increase
	currentBytes := currentSize.Value()
	increaseBytes := currentBytes * int64(increasePercent) / 100

	// Apply minimum floor
	if va.Spec.IncreaseMinimum != nil {
		minBytes := va.Spec.IncreaseMinimum.Value()
		if increaseBytes < minBytes {
			increaseBytes = minBytes
		}
	} else {
		// Default minimum: 1Gi
		oneGi := func() int64 { q := resource.MustParse("1Gi"); return q.Value() }()
		if increaseBytes < oneGi {
			increaseBytes = oneGi
		}
	}

	newBytes := currentBytes + increaseBytes
	newSize := *resource.NewQuantity(newBytes, resource.BinarySI)

	// Cap at maxSize
	if newSize.Cmp(va.Spec.MaxSize) > 0 {
		newSize = va.Spec.MaxSize.DeepCopy()
	}

	return newSize
}

// setCondition updates or adds a condition on the VolumeAutoscaler status.
func (r *VolumeAutoscalerReconciler) setCondition(
	va *autoscalingv1alpha1.VolumeAutoscaler,
	status metav1.ConditionStatus,
	reason, message string,
) {
	meta.SetStatusCondition(&va.Status.Conditions, metav1.Condition{
		Type:               conditionReady,
		Status:             status,
		ObservedGeneration: va.Generation,
		LastTransitionTime: metav1.Now(),
		Reason:             reason,
		Message:            message,
	})
}

// SetupWithManager sets up the controller with the Manager.
func (r *VolumeAutoscalerReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&autoscalingv1alpha1.VolumeAutoscaler{}).
		Named("volumeautoscaler").
		Complete(r)
}
