#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Real CSI resilience checks. Never run outside an approved disposable cluster.
set -Eeuo pipefail
die() { echo "ERROR: $*" >&2; exit 1; }
[[ ( ${1:-} == --run-disposable-test || ${1:-} == --validate-config ) && $# == 4 ]] ||
  die "Usage: $0 {--run-disposable-test|--validate-config} KUBE_CONTEXT EXPANDABLE_STORAGECLASS PROMETHEUS_URL"
mode=$1; context=$2; class=$3; prom=$4
[[ -n "$context" && "$class" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die 'Invalid context or class'
[[ "$prom" =~ ^(https?)://([a-z0-9]([a-z0-9-]*[a-z0-9])?)\.([a-z0-9]([a-z0-9-]*[a-z0-9])?)\.svc(\.cluster\.local)?(:([0-9]+))?/?$ ]] || die 'Prometheus must be a cluster-local service URL'
scheme=${BASH_REMATCH[1]}; service=${BASH_REMATCH[2]}; promns=${BASH_REMATCH[4]}; port=${BASH_REMATCH[8]:-80}
[[ "$scheme" != https || -n "${BASH_REMATCH[8]}" ]] || port=443
# The caller explicitly approves zero application-pod restarts and one restart
# of the dedicated lab's autoscaler deployment only.
image=${UTILITY_IMAGE:-busybox:1.37}
[[ "$image" =~ ^[a-zA-Z0-9._/@:-]+$ ]] || die 'Invalid utility image'
if [[ "$mode" == --validate-config ]]; then
  printf 'Prometheus proxy: /api/v1/namespaces/%s/services/%s:%s:%s/proxy/api/v1/query\n' "$promns" "$scheme" "$service" "$port"
  echo 'Three 1Gi claims; two planned 2Gi expansions; max temporary cap 3Gi; restart dedicated operator once'
  exit 0
fi
for bin in kubectl python3; do command -v "$bin" >/dev/null || die "$bin required"; done
k() { kubectl --context "$context" --request-timeout=20s "$@"; }
[[ $(k get sc "$class" -o jsonpath='{.allowVolumeExpansion}') == true ]] || die 'StorageClass expansion disabled'
[[ $(k get sc "$class" -o jsonpath='{.reclaimPolicy}') == Delete ]] || die 'Require Delete reclaim policy'
driver=$(k get sc "$class" -o jsonpath='{.provisioner}')
[[ -n "$driver" && "$driver" != kubernetes.io/* ]] || die 'CSI required'
k get csidriver "$driver" >/dev/null
k get crd volumeautoscalers.autoscaling.volume-autoscaler.io >/dev/null
[[ $(k -n storage-autoscaler get deploy storage-autoscaler -o jsonpath='{.status.availableReplicas}') == 1 ]] ||
  die 'Require exactly one ready disposable autoscaler replica'
# Refuse cluster-wide controller restart if policies already exist. This test
# still requires a dedicated lab; a policy could be created concurrently.
[[ -z $(k get volumeautoscalers -A -o name) ]] || die 'Existing autoscaler policies; use an empty dedicated lab'
printf 'CSI=%s; initial 3x1Gi; bounded cap 3Gi/2Gi/1Gi; utility image=%s\n' "$driver" "$image"
k version
k -n storage-autoscaler get pods -l app.kubernetes.io/name=storage-autoscaler -o custom-columns=NAME:.metadata.name,IMAGE:.status.containerStatuses[*].imageID
a=''; b=''; denyclass=''; pvs=()
cleanup() {
  local rc=$? bad=0 n pv left
  trap - EXIT
  for n in "$a" "$b"; do
    [[ -n "$n" ]] || continue
    if ((rc)); then k -n "$n" get pvc,pod,volumeautoscaler -o wide >&2 || true; k -n "$n" get events --sort-by=.metadata.creationTimestamp >&2 || true; fi
    # Also discover a PV bound just before an error; preserve IDs for
    # independent provider-side reclaim verification.
    while read -r pv; do [[ -z "$pv" ]] || pvs+=("$pv"); done < <(k -n "$n" get pvc -o jsonpath='{range .items[*]}{.spec.volumeName}{"\n"}{end}' 2>/dev/null || true)
    k delete namespace "$n" --wait=false --ignore-not-found || bad=1
  done
  local deadline=$((SECONDS+360))
  while ((SECONDS<deadline)); do
    left=''
    for n in "$a" "$b"; do [[ -z "$n" ]] || left+=$(k get ns "$n" --ignore-not-found -o name 2>/dev/null || echo unknown); done
    for pv in "${pvs[@]}"; do left+=$(k get pv "$pv" --ignore-not-found -o name 2>/dev/null || echo unknown); done
    [[ -n "$left" ]] || break
    sleep 5
  done
  if [[ -n "$left" ]]; then bad=1; echo "Cleanup incomplete: $left" >&2; fi
  if [[ -n "$denyclass" && -z "$left" ]]; then k delete sc "$denyclass" --ignore-not-found || bad=1; fi
  ((bad==0)) || exit 1
  echo 'Cleanup: generated namespaces and recorded PVs removed; verify backend reclaim independently'
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
namespace() { printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  generateName: storage-autoscaler-resilience-\n' | k create -f - -o jsonpath='{.metadata.name}'; }
n=$(namespace); [[ "$n" == storage-autoscaler-resilience-* ]] || die 'Unexpected namespace'; a=$n
n=$(namespace); [[ "$n" == storage-autoscaler-resilience-* ]] || die 'Unexpected namespace'; b=$n
# Clone only required StorageClass fields to a unique, non-default class.
# Do not modify any existing class or CSI workload.
newclass="$a-deny"
k get sc "$class" -o json | python3 -c 'import json,sys; x=json.load(sys.stdin); keys=("provisioner","parameters","mountOptions","volumeBindingMode","allowedTopologies"); y={k:x[k] for k in keys if k in x}; y.update(apiVersion="storage.k8s.io/v1",kind="StorageClass",metadata={"name":sys.argv[1]},allowVolumeExpansion=False,reclaimPolicy="Delete"); print(json.dumps(y))' "$newclass" |
  k create -f - >/dev/null
denyclass=$newclass
make_claim() {
  local ns=$1 name=$2 sc=$3 label=$4
  k -n "$ns" create -f - <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: $name
  labels: {resilience-role: $label}
spec:
  storageClassName: "$sc"
  accessModes: [ReadWriteOnce]
  volumeMode: Filesystem
  resources:
    requests: {storage: 1Gi}
---
apiVersion: v1
kind: Pod
metadata:
  name: $name
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 65532
    runAsGroup: 65532
    fsGroup: 65532
    seccompProfile: {type: RuntimeDefault}
  containers:
  - name: writer
    image: "$image"
    command: ["sh", "-c", "sleep 3600"]
    securityContext:
      allowPrivilegeEscalation: false
      capabilities: {drop: ["ALL"]}
    resources:
      requests: {cpu: 10m, memory: 16Mi}
      limits: {cpu: 200m, memory: 64Mi}
    volumeMounts: [{name: data, mountPath: /data}]
  volumes:
  - name: data
    persistentVolumeClaim: {claimName: $name}
YAML
}
make_claim "$a" data "$class" scale
make_claim "$b" data "$class" scale
make_claim "$a" denied "$denyclass" deny
ready_claim() {
  local ns=$1 name=$2 pv
  k -n "$ns" wait --for=condition=Ready "pod/$name" --timeout=15s >/dev/null || return 1
  pv=$(k -n "$ns" get pvc "$name" -o jsonpath='{.spec.volumeName}')
  [[ -n "$pv" ]] || return 1
  [[ $(k get pv "$pv" -o jsonpath='{.spec.csi.driver}') == "$driver" && $(k get pv "$pv" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}') == Delete ]] || die 'Unexpected backing PV'
  pvs+=("$pv")
  printf 'PV %s/%s %s backendHandle=%s (redact public evidence)\n' "$ns" "$name" "$pv" "$(k get pv "$pv" -o jsonpath='{.spec.csi.volumeHandle}')"
}
# Aggregate provisioning wait is bounded globally; both A and B provision in parallel.
deadline=$((SECONDS+420))
for pair in "$a:data" "$b:data" "$a:denied"; do
  until ready_claim "${pair%:*}" "${pair#*:}"; do ((SECONDS<deadline)) || die "PVC not ready: $pair"; sleep 5; done
done
request() { k -n "$1" get pvc "$2" -o jsonpath='{.spec.resources.requests.storage}'; }
capacity() { k -n "$1" get pvc "$2" -o jsonpath='{.status.capacity.storage}'; }
uid() { k -n "$1" get pod "$2" -o jsonpath='{.metadata.uid}'; }
restart_count() { k -n "$1" get pod "$2" -o jsonpath='{.status.containerStatuses[0].restartCount}'; }
fs() { k -n "$1" exec "$2" -- df -Pk /data | awk 'END{print $2}'; }
checksum() { k -n "$1" exec "$2" -- sha256sum /data/sentinel; }
# Use full CR resource name; CRD does not promise short names.
events() { k -n "$1" get volumeautoscaler "$2" -o jsonpath='{.status.totalScaleEvents}'; }
no_events() { local x; x=$(events "$1" "$2"); [[ -z "$x" || "$x" == 0 ]]; }
condition() { k -n "$1" get volumeautoscaler "$2" -o jsonpath='{.status.conditions[?(@.type=="Ready")].reason}'; }
metric() {
  local ns=$1 pvc=$2 kind=$3 query
  query=$(python3 - "$ns" "$pvc" "$kind" <<'PY'
import sys,urllib.parse
ns,pvc,kind=sys.argv[1:]
suffix='{namespace="'+ns+'",persistentvolumeclaim="'+pvc+'"}'
if kind=="bytes": names=("used_bytes","capacity_bytes")
elif kind=="inode": names=("inodes_used","inodes")
else: raise ValueError(kind)
used,cap=("kubelet_volume_stats_"+v+suffix for v in names)
print(urllib.parse.urlencode({"query":f"max(100 * ({used}/{cap}) and (time()-timestamp({used})<180) and (time()-timestamp({cap})<180))"}))
PY
)
  k get --raw "/api/v1/namespaces/$promns/services/$scheme:$service:$port/proxy/api/v1/query?$query" |
    python3 -c 'import sys,json,math; a=json.load(sys.stdin); r=a["data"]["result"]; assert a["status"]=="success" and len(r)==1; v=float(r[0]["value"][1]); assert math.isfinite(v) and 0<=v<=100; print(f"{v:.3f}")'
}
atleast() { awk -v value="$1" -v threshold="$2" 'BEGIN{exit !(value>=threshold)}'; }
await_metric() {
  local deadline=$((SECONDS+240)) sample=''
  while ((SECONDS<deadline)); do
    sample=$(metric "$1" "$2" "$3" 2>/dev/null || true)
    if [[ -n "$sample" ]] && atleast "$sample" "$4"; then printf '%s' "$sample"; return; fi
    sleep 5
  done
  return 1
}
for pair in "$a:data" "$b:data" "$a:denied"; do
  k -n "${pair%:*}" exec "${pair#*:}" -- sh -c 'printf "storage-autoscaler-resilience-sentinel\n" > /data/sentinel; sync'
done
uid_a=$(uid "$a" data); uid_b=$(uid "$b" data); uid_d=$(uid "$a" denied)
sum_a=$(checksum "$a" data); sum_b=$(checksum "$b" data); sum_d=$(checksum "$a" denied)
before_a=$(fs "$a" data); before_b=$(fs "$b" data)
# Actual bytes; 128MiB is well below the filesystem safety ceiling.
for name in data denied; do k -n "$a" exec "$name" -- dd if=/dev/zero of=/data/load bs=1M count=128; done
bytes_a=$(await_metric "$a" data bytes 5) || die 'Missing high byte metric for A'
bytes_d=$(await_metric "$a" denied bytes 5) || die 'Missing high byte metric for denial'
# Create real inode pressure above a conservative 1% test threshold, without
# exhausting inodes or issuing unbounded writes. Some drivers omit inode stats.
inode_supported=true
inode_count=$(k -n "$b" exec data -- df -Pi /data | awk 'END{print $2, $3}') || inode_count=''
read -r total used <<<"$inode_count"
if [[ "${total:-}" =~ ^[0-9]+$ && "${used:-}" =~ ^[0-9]+$ && "$total" -gt 0 ]]; then
  count=$(( (total*2+99)/100 - used ))
  if ((count>0 && count<=50000)); then
    k -n "$b" exec data -- sh -c 'mkdir /data/inodes; i=0; while [ "$i" -lt "$1" ]; do : > "/data/inodes/$i"; i=$((i+1)); done; sync' -- "$count" || inode_supported=false
  elif ((count>50000)); then inode_supported=false; fi
else inode_supported=false; fi
if [[ "$inode_supported" == true ]]; then
  inode_value=$(await_metric "$b" data inode 1) || inode_supported=false
  byte_b=$(metric "$b" data bytes 2>/dev/null || true)
  if [[ -z "$byte_b" ]] || atleast "$byte_b" 99; then inode_supported=false; fi
fi
if [[ "$inode_supported" == true ]]; then
  echo "Inode-specific pressure B: $inode_value% inodes, $byte_b% bytes"
  threshold_b=99; inode_b=1
else
  echo 'SKIP live inode trigger: missing/unsupported inode metrics or bounded file budget; exercising B byte trigger instead'
  k -n "$b" exec data -- dd if=/dev/zero of=/data/load bs=1M count=128
  await_metric "$b" data bytes 5 >/dev/null || die 'Missing B byte metric'
  threshold_b=5; inode_b=0
fi
policy() {
  local ns=$1 name=$2 label=$3 threshold=$4 inode=$5 cap=$6 url=$7
  k -n "$ns" create -f - <<YAML
apiVersion: autoscaling.volume-autoscaler.io/v1alpha1
kind: VolumeAutoscaler
metadata:
  name: $name
spec:
  target:
    selector:
      matchLabels: {resilience-role: $label}
  thresholdPercent: $threshold
  inodeThresholdPercent: $inode
  maxSize: ${cap}Gi
  increasePercent: 1
  increaseMinimum: 1Gi
  pollInterval: 15s
  cooldownPeriod: 30m
  prometheusURL: "$url"
YAML
}
# A policy exists only in A. A nonexistent local service produces a real
# Prometheus connection/DNS error without disrupting the actual monitor.
policy "$a" bytes scale 5 0 3 "http://unavailable-prometheus.$a.svc:9090"
deadline=$((SECONDS+120))
until [[ $(condition "$a" bytes) == PollError ]]; do ((SECONDS<deadline)) || die 'Expected PollError'; sleep 5; done
sleep 35
[[ $(request "$a" data) == 1Gi && $(request "$b" data) == 1Gi && $(request "$a" denied) == 1Gi ]] || die 'Unexpected resize during outage'
no_events "$a" bytes || die 'Scale event during outage'
[[ $(condition "$a" bytes) == PollError ]] || die 'Missing sustained outage condition'
echo "PASS metrics outage: actual bytes=$bytes_a%, no patch; PollError; untargeted claims unchanged"
policy "$a" deny deny 5 0 2 "$prom"
# Correct endpoint while starting independent namespace B workload policy.
# Neither needs cloud APIs; only the controller is allowed to patch claims.
k -n "$a" patch volumeautoscaler bytes --type=merge -p "{\"spec\":{\"prometheusURL\":\"$prom\"}}"
policy "$b" independent scale "$threshold_b" "$inode_b" 2 "$prom"
# Confirm A selector only matched its own selected claim.
deadline=$((SECONDS+1200)); pending_seen=false; pending_at_restart=false; restarted=false
while ((SECONDS<deadline)); do
  ra=$(request "$a" data); rb=$(request "$b" data); ca=$(capacity "$a" data); cb=$(capacity "$b" data)
  [[ "$ra" == 1Gi || "$ra" == 2Gi ]] && [[ "$rb" == 1Gi || "$rb" == 2Gi ]] || die 'Unexpected additional growth'
  [[ $(request "$a" denied) == 1Gi ]] || die 'Non-expandable class resized'
  if [[ "$ra:$ca" == 2Gi:1Gi || "$rb:$cb" == 2Gi:1Gi ]]; then pending_seen=true; fi
  if [[ "$restarted" == false && "$ra" == 2Gi && "$rb" == 2Gi ]]; then
    # This restart affects only the dedicated operator; never touch managed CSI
    # components, kubelet, nodes or application pods.
    [[ "$ra:$ca" != 2Gi:1Gi && "$rb:$cb" != 2Gi:1Gi ]] || pending_at_restart=true
    k -n storage-autoscaler rollout restart deploy/storage-autoscaler
    kubectl --context "$context" --request-timeout=130s -n storage-autoscaler rollout status deploy/storage-autoscaler --timeout=120s
    restarted=true
    echo "Operator restarted; pending at restart submission=$pending_at_restart"
  fi
  fa=$(fs "$a" data); fb=$(fs "$b" data)
  if [[ "$ra:$ca:$rb:$cb" == 2Gi:2Gi:2Gi:2Gi && "$restarted" == true ]] && ((fa>before_a && fb>before_b)); then break; fi
  sleep 5
done
[[ "$ra:$ca:$rb:$cb" == 2Gi:2Gi:2Gi:2Gi && "$restarted" == true ]] && ((fa>before_a && fb>before_b)) || die 'Both claims failed to converge'
# The restart may race a quick backend. Do not claim a pending-restart test
# merely because a pending PVC was observed before that restart.
[[ "$pending_seen" == true ]] && echo 'Observed genuine CSI pending state; no duplicate request' || echo 'SKIP observation: resize pending state was too brief'
[[ "$pending_at_restart" == true ]] || echo 'SKIP restart-during-pending observation: CSI already converged when both resize requests existed'
[[ $(events "$a" bytes) == 1 && $(events "$b" independent) == 1 ]] || die 'Unexpected scale-event count'
[[ $(condition "$a" bytes) == Polling ]] || die 'Metrics did not recover'
for ns in "$a" "$b"; do
  name=bytes; [[ "$ns" == "$a" ]] || name=independent
  [[ $(k -n "$ns" get volumeautoscaler "$name" -o jsonpath='{.status.pvcs[*].name}') == data ]] || die 'Selector crossed boundary'
done
echo "PASS metric recovery, concurrent namespace-scoped resizes: A filesystem $before_a->$fa KiB; B $before_b->$fb KiB"
[[ "$inode_supported" != true ]] || echo "PASS inode-only trigger: $inode_value%, byte metric=$byte_b% below 99%"
# Sustained real A pressure at 2Gi with room to grow (max3Gi) tests cooldown
# separately from cap; 128MiB remains >5% on a 2Gi filesystem.
pressure=$(await_metric "$a" data bytes 5) || die 'Cannot verify fresh cooldown challenge metric'
sleep 35
[[ $(request "$a" data) == 2Gi && $(events "$a" bytes) == 1 ]] || die 'Cooldown or restart caused duplicate expansion'
after_cooldown_pressure=$(await_metric "$a" data bytes 5) || die 'Cooldown pressure not sustained'
echo "PASS controller restart and cooldown before cap: fresh pressure=$pressure% -> $after_cooldown_pressure%, one scale event"
# Cap test after cooldown elapses, using a lowered cap equal to actual
# capacity (no shrink request); no additional backend mutation is required.
k -n "$a" patch volumeautoscaler bytes --type=merge -p '{"spec":{"maxSize":"2Gi","cooldownPeriod":"1s"}}'
sleep 35
cap_pressure=$(await_metric "$a" data bytes 5) || die 'Missing cap challenge metric'
[[ $(request "$a" data) == 2Gi && $(events "$a" bytes) == 1 ]] || die 'Cap violated'
echo "PASS maximum capacity: 2Gi, fresh pressure=$cap_pressure%, cooldown=1s"
[[ $(condition "$a" deny) == Polling ]] || die 'Denial policy did not poll successfully'
[[ $(request "$a" denied) == 1Gi ]] && no_events "$a" deny || die 'Denied class allowed expansion'
deny_pressure=$(await_metric "$a" denied bytes 5) || die 'Missing fresh denial metric'
echo "PASS non-expandable StorageClass: fresh pressure=$deny_pressure%, request unchanged"
[[ $(uid "$a" data) == "$uid_a" && $(uid "$b" data) == "$uid_b" && $(uid "$a" denied) == "$uid_d" ]] || die 'Pod identity changed'
[[ $(restart_count "$a" data) == 0 && $(restart_count "$b" data) == 0 && $(restart_count "$a" denied) == 0 ]] || die 'Pod restarted'
[[ $(checksum "$a" data) == "$sum_a" && $(checksum "$b" data) == "$sum_b" && $(checksum "$a" denied) == "$sum_d" ]] || die 'Data integrity mismatch'
echo 'PASS original pods, zero restarts, all sentinel checksums intact'
# The caller can correlate private volume handles with the cloud API.
# Never simulate a provider failure by touching managed CSI or node workloads.
