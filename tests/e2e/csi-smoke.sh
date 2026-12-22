#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Online expansion smoke test. Only run on an approved disposable test environment.
set -Eeuo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ ${1:-} == --run-disposable-test && $# == 4 ]] ||
  die "Usage: $0 --run-disposable-test KUBE_CONTEXT STORAGE_CLASS PROMETHEUS_URL"
context=$2
class=$3
prom=$4
[[ -n "$context" && "$class" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "Invalid context or StorageClass"
[[ "$prom" =~ ^https?://[a-z0-9]([a-z0-9-]*[a-z0-9])?\.[a-z0-9]([a-z0-9-]*[a-z0-9])?\.svc(\.cluster\.local)?(:[0-9]+)?/?$ ]] || die "Use a cluster-local Prometheus service.namespace.svc URL without credentials or a path"
command -v kubectl >/dev/null || die "kubectl required"
k() { kubectl --context "$context" --request-timeout=30s "$@"; }
[[ $(k get storageclass "$class" -o jsonpath='{.allowVolumeExpansion}') == true ]] || die "Expansion disabled"
[[ $(k get storageclass "$class" -o jsonpath='{.reclaimPolicy}') == Delete ]] || die "Use a disposable StorageClass with Delete reclaim policy"
driver=$(k get storageclass "$class" -o jsonpath='{.provisioner}')
[[ -n "$driver" && "$driver" != kubernetes.io/* ]] || die "Expected a CSI provisioner"
k get csidriver "$driver" >/dev/null
k -n storage-autoscaler get deployment storage-autoscaler >/dev/null
k get crd volumeautoscalers.autoscaling.volume-autoscaler.io >/dev/null
printf 'Context: %s\nStorageClass: %s\nCSI driver: %s\n' "$context" "$class" "$driver"
k version
k -n storage-autoscaler get pods -l app.kubernetes.io/name=storage-autoscaler -o custom-columns=NAME:.metadata.name,IMAGE:.status.containerStatuses[*].imageID
ns=""
pv=""
cleanup() {
  rc=$?
  trap - EXIT
  if [[ -n "$ns" ]]; then
    if (( rc != 0 )); then
      k -n "$ns" get pvc,pod,volumeautoscaler -o wide >&2 || true
      k -n "$ns" get events --sort-by=.metadata.creationTimestamp >&2 || true
    fi
    # Discover a late-bound PV before deleting the namespace if possible.
    if [[ -z "$pv" ]]; then
      pv=$(k -n "$ns" get pvc data -o jsonpath='{.spec.volumeName}' 2>/dev/null || true)
    fi
    if ! k delete namespace "$ns" --wait=false; then
      echo "Cleanup failed; remove ONLY test namespace $ns manually." >&2
      exit 1
    fi
    # Wait with bounded individual requests, including namespace finalization.
    for ((i=0; i<60; i++)); do
      ns_left=$(k get namespace "$ns" --ignore-not-found -o name) || ns_left=unknown
      pv_left=""
      if [[ -n "$pv" ]]; then
        pv_left=$(k get pv "$pv" --ignore-not-found -o name) || pv_left=unknown
      fi
      if [[ -z "$ns_left" && -z "$pv_left" ]]; then
        printf 'Cleanup: test namespace and recorded PV removed. Verify backend reclamation separately.\n'
        exit "$rc"
      fi
      sleep 5
    done
    echo "Cleanup incomplete: check namespace $ns and recorded PV $pv; verify backend reclamation." >&2
    exit 1
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
created_ns=$(printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  generateName: storage-autoscaler-smoke-\n' | k create -f - -o jsonpath='{.metadata.name}')
[[ "$created_ns" == storage-autoscaler-smoke-* ]] || die "Unexpected namespace name; inspect test namespace creation manually"
ns=$created_ns
kn() { k -n "$ns" "$@"; }

# A 1Gi -> 2Gi test is intentionally bounded. The caller must approve
# this capacity and select a compatible storage class and utility image.
image=${SMOKE_IMAGE:-busybox:1.37}
[[ "$image" =~ ^[a-zA-Z0-9._/:@-]+$ ]] || die "Invalid utility image"
kn create -f - <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: data
spec:
  storageClassName: "$class"
  volumeMode: Filesystem
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: writer
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 65532
    runAsGroup: 65532
    fsGroup: 65532
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: writer
      image: $image
      command: ["sh", "-c", "sleep 3600"]
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
      resources:
        requests:
          cpu: 10m
          memory: 16Mi
        limits:
          cpu: 100m
          memory: 64Mi
      volumeMounts:
        - name: data
          mountPath: /data
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: data
YAML
# Use polling with per-request timeouts rather than a potentially long watch.
for ((i=0; i<120; i++)); do
  ready=$(kn get pod writer -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
  [[ "$ready" == True ]] && break
  sleep 5
done
[[ "$ready" == True ]] || die "Writer pod did not become ready"
pv=$(kn get pvc data -o jsonpath='{.spec.volumeName}')
[[ -n "$pv" ]] || die "PVC not bound"
[[ $(k get pv "$pv" -o jsonpath='{.spec.csi.driver}') == "$driver" ]] || die "Unexpected CSI driver"
[[ $(k get pv "$pv" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}') == Delete ]] || die "PV is not configured for reclamation"
uid=$(kn get pod writer -o jsonpath='{.metadata.uid}')
fs_size() { kn exec writer -- df -Pk /data | awk 'END {print $2}'; }
before=$(fs_size)
[[ "$before" =~ ^[0-9]+$ && "$before" -gt 0 ]] || die "Cannot read filesystem capacity"
kn exec writer -- dd if=/dev/zero of=/data/test.bin bs=1M count=128
checksum=$(kn exec writer -- sha256sum /data/test.bin)
printf 'Before: PVC request/status %s / %s; filesystem %s KiB\n' "$(kn get pvc data -o jsonpath='{.spec.resources.requests.storage}')" "$(kn get pvc data -o jsonpath='{.status.capacity.storage}')" "$before"
kn create -f - <<YAML
apiVersion: autoscaling.volume-autoscaler.io/v1alpha1
kind: VolumeAutoscaler
metadata:
  name: smoke
spec:
  target:
    pvcName: data
  thresholdPercent: 5
  maxSize: 2Gi
  increasePercent: 100
  increaseMinimum: 1Gi
  pollInterval: 30s
  cooldownPeriod: 30m
  prometheusURL: "$prom"
YAML
# Wait up to 20 minutes for actual CSI and filesystem growth.
for ((i=0; i<120; i++)); do
  request=$(kn get pvc data -o jsonpath='{.spec.resources.requests.storage}')
  capacity=$(kn get pvc data -o jsonpath='{.status.capacity.storage}')
  after=$(fs_size)
  if [[ "$request" == 2Gi && "$capacity" == 2Gi && "$after" =~ ^[0-9]+$ && "$after" -gt "$before" ]]; then
    break
  fi
  sleep 10
done
[[ "$request" == 2Gi && "$capacity" == 2Gi && "$after" =~ ^[0-9]+$ && "$after" -gt "$before" ]] || die "Requested, reported and mounted capacity did not converge"
# Allow at least two additional polls to detect unexpected further expansion.
sleep 75
[[ $(kn get pvc data -o jsonpath='{.spec.resources.requests.storage}') == 2Gi ]] || die "Capacity cap violated"
[[ $(kn get pod writer -o jsonpath='{.metadata.uid}') == "$uid" ]] || die "Pod replaced"
[[ $(kn get pod writer -o jsonpath='{.status.containerStatuses[0].restartCount}') == 0 ]] || die "Writer restarted"
[[ $(kn exec writer -- sha256sum /data/test.bin) == "$checksum" ]] || die "Data checksum changed"
[[ $(kn get volumeautoscaler smoke -o jsonpath='{.status.totalScaleEvents}') == 1 ]] || die "Expected precisely one autoscaler scale event"
printf 'PASS online expansion: request/status 2Gi; filesystem %s -> %s KiB; original pod and checksum preserved.\n' "$before" "$after"
kn get volumeautoscaler smoke -o yaml
