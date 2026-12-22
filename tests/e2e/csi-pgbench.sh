#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Real database-growth test; only use an explicitly approved disposable CSI lab.
set -Eeuo pipefail
die() { echo "ERROR: $*" >&2; exit 1; }
[[ ( ${1:-} == --run-disposable-test || ${1:-} == --validate-config ) && $# == 4 ]] ||
  die "Usage: $0 {--run-disposable-test|--validate-config} KUBE_CONTEXT STORAGE_CLASS PROMETHEUS_URL"
mode=$1
context=$2; class=$3; prom=$4
[[ -n "$context" && "$class" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "Invalid context or StorageClass"
[[ "$prom" =~ ^(https?)://([a-z0-9]([a-z0-9-]*[a-z0-9])?)\.([a-z0-9]([a-z0-9-]*[a-z0-9])?)\.svc(\.cluster\.local)?(:([0-9]+))?/?$ ]] || die "Prometheus must be a cluster-local service URL"
scheme=${BASH_REMATCH[1]}; promservice=${BASH_REMATCH[2]}; promns=${BASH_REMATCH[4]}; promport=${BASH_REMATCH[8]:-80}
[[ "$scheme" != https || "${BASH_REMATCH[8]}" != "" ]] || promport=443
recovery=${LIVE_RECOVERY:-0}
[[ $recovery == 0 || $recovery == 1 ]] || die 'Invalid recovery mode'
if [[ $recovery == 1 ]]; then
  for img in "${BASELINE:-}" "${CANDIDATE:-}"; do
    [[ $img =~ ^ghcr[.]io/derhornspieler/storage-autoscaler@sha256:[a-f0-9]{64}$ ]] || die 'Pin both operator images'
  done
  [[ $BASELINE != "$CANDIDATE" && ${INITIAL_GI:-2} == 2 ]] || die 'Expected distinct builds and 2Gi'
  original_class=$class
  source "$(dirname "$0")/live-recovery.sh"
fi
soak=${SOAK_SECONDS:-0}
[[ $soak =~ ^(0|[1-9][0-9]{0,3})$ ]] && ((soak==0 || (soak>=60 && soak<=3600))) || die 'SOAK_SECONDS must be zero or 60..3600'
initial=${INITIAL_GI:-2}; stages=${STAGES:-1}; cooldown=${COOLDOWN_SECONDS:-300}; resize_timeout=${RESIZE_TIMEOUT_SECONDS:-1200}
for n in "$initial" "$stages" "$cooldown" "$resize_timeout"; do [[ "$n" =~ ^[1-9][0-9]*$ ]] || die "Numeric settings must be positive integers"; done
(( initial >= 2 && initial <= 10 && stages <= 2 && cooldown >= 60 && cooldown <= 1800 && resize_timeout >= 120 && resize_timeout <= 1800 )) || die "Settings exceed disposable safety bounds"
backend_ready_check=${BACKEND_READY_CHECK:-}
backend_timeout=${BACKEND_CHECK_TIMEOUT_SECONDS:-60}
[[ $backend_timeout =~ ^[1-9][0-9]{0,3}$ ]] && ((backend_timeout<=1800)) || die 'BACKEND_CHECK_TIMEOUT_SECONDS must be 1..1800'
if ((stages>1)); then
  [[ -n "$backend_ready_check" && -x "$backend_ready_check" ]] || die 'STAGES=2 requires executable BACKEND_READY_CHECK (read-only, asserts previous backend modification complete)'
  command -v timeout >/dev/null || die 'timeout required for backend readiness check'
fi
max=$((initial+stages)); image=${POSTGRES_IMAGE:-postgres:17-bookworm}
[[ "$image" =~ ^[a-zA-Z0-9._/:@-]+$ ]] || die "Invalid PostgreSQL image"
if [[ "$mode" == --validate-config ]]; then
  printf 'Prometheus service proxy: /api/v1/namespaces/%s/services/%s:%s:%s/proxy/api/v1/query\n' "$promns" "$scheme" "$promservice" "$promport"
  printf 'Initial=%sGi Stages=%s Cap=%sGi Threshold=75%% Cooldown=%ss\n' "$initial" "$stages" "$max" "$cooldown"
  exit 0
fi
for cmd in kubectl python3; do command -v "$cmd" >/dev/null || die "$cmd required"; done
k() { kubectl --context "$context" --request-timeout=30s "$@"; }
[[ $(k get storageclass "$class" -o jsonpath='{.allowVolumeExpansion}') == true ]] || die "Expansion disabled"
[[ $(k get storageclass "$class" -o jsonpath='{.reclaimPolicy}') == Delete ]] || die "Use disposable Delete StorageClass"
driver=$(k get storageclass "$class" -o jsonpath='{.provisioner}')
[[ -n "$driver" && "$driver" != kubernetes.io/* ]] || die "CSI driver required"
k get csidriver "$driver" >/dev/null
k get crd volumeautoscalers.autoscaling.volume-autoscaler.io >/dev/null
k -n storage-autoscaler get deployment storage-autoscaler >/dev/null
printf 'CSI=%s initial=%sGi max=%sGi stages=%s threshold=75%% cooldown=%ss\n' "$driver" "$initial" "$max" "$stages" "$cooldown"
k version
k -n storage-autoscaler get pods -l app.kubernetes.io/name=storage-autoscaler -o custom-columns=NAME:.metadata.name,IMAGE:.status.containerStatuses[*].imageID
ns=""; pv=""
cleanup() {
  rc=$?; trap - EXIT
  if [[ -n "$ns" ]]; then
    if ((rc)); then
      kn get pvc,pod,volumeautoscaler -o wide >&2 || true
      kn get volumeautoscaler -o yaml >&2 || true
      kn get events --sort-by=.metadata.creationTimestamp >&2 || true
      kn exec pg -- tail -n 20 /tmp/pgbench.log >&2 || true
    fi
    [[ -n "$pv" ]] || pv=$(kn get pvc data -o jsonpath='{.spec.volumeName}' 2>/dev/null || true)
    if [[ $recovery == 1 && $class == "$ns-fault" ]]; then
      k delete sc "$class" --ignore-not-found || rc=1
    fi
    if ! k delete namespace "$ns" --wait=false; then
      echo "Cleanup failed: remove only disposable namespace $ns" >&2; exit 1
    fi
    for ((i=0;i<60;i++)); do
      nsleft=$(k get ns "$ns" --ignore-not-found -o name) || nsleft=unknown
      pvleft=""; if [[ -n "$pv" ]]; then pvleft=$(k get pv "$pv" --ignore-not-found -o name) || pvleft=unknown; fi
      if [[ -z "$nsleft" && -z "$pvleft" ]]; then echo 'Cleanup: namespace and PV removed; verify backend deletion separately'; exit "$rc"; fi
      sleep 5
    done
    echo "Cleanup incomplete: investigate namespace $ns and PV $pv" >&2; exit 1
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
created=$(printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  generateName: storage-autoscaler-pgbench-\n' | k create -f - -o jsonpath='{.metadata.name}')
[[ "$created" == storage-autoscaler-pgbench-* ]] || die 'Unexpected namespace'
ns=$created
kn() { k -n "$ns" "$@"; }
if [[ $recovery == 1 ]]; then prepare_recovery; fi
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
      storage: ${initial}Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: pg
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 999
    runAsGroup: 999
    fsGroup: 999
    seccompProfile:
      type: RuntimeDefault
  containers:
  - name: pg
    image: "$image"
    args: ["postgres","-c","listen_addresses=127.0.0.1","-c","max_wal_size=64MB","-c","min_wal_size=32MB","-c","checkpoint_timeout=1min"]
    env:
    - name: POSTGRES_HOST_AUTH_METHOD
      value: trust
    - name: PGDATA
      value: /data/pgdata
    securityContext:
      allowPrivilegeEscalation: false
      capabilities:
        drop: ["ALL"]
    resources:
      requests:
        cpu: 200m
        memory: 256Mi
      limits:
        cpu: "1"
        memory: 512Mi
    volumeMounts:
    - name: data
      mountPath: /data
  volumes:
  - name: data
    persistentVolumeClaim:
      claimName: data
YAML
sql() { kn exec pg -- psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -Atqc "$1"; }
for ((i=0;i<120;i++)); do
  if kn exec pg -- pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then break; fi
  sleep 5
done
kn exec pg -- pg_isready -h 127.0.0.1 -U postgres >/dev/null || die 'PostgreSQL not ready'
pv=$(kn get pvc data -o jsonpath='{.spec.volumeName}')
[[ -n "$pv" && $(k get pv "$pv" -o jsonpath='{.spec.csi.driver}') == "$driver" ]] || die 'Unexpected backing CSI'
[[ $(k get pv "$pv" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}') == Delete ]] || die 'Unexpected PV reclaim policy'
handle=$(k get pv "$pv" -o jsonpath='{.spec.csi.volumeHandle}')
echo "Provisioned test PV: $pv; backend handle: $handle (verify deletion independently; redact before public evidence)"
uid=$(kn get pod pg -o jsonpath='{.metadata.uid}')
kn get pod pg -o custom-columns=IMAGE:.status.containerStatuses[0].imageID
request() { kn get pvc data -o jsonpath='{.spec.resources.requests.storage}'; }
capacity() { kn get pvc data -o jsonpath='{.status.capacity.storage}'; }
events() { kn get volumeautoscaler load -o jsonpath='{.status.totalScaleEvents}'; }
fs() { kn exec pg -- df -Pk /data | awk 'END{print $2, $3}'; }
# Exact claim-scoped real metrics via the Kubernetes API's service proxy.
metric() {
  q=$(python3 - "$ns" <<'PY'
import sys,urllib.parse
label='{namespace="'+sys.argv[1]+'",persistentvolumeclaim="data"}'
used='kubelet_volume_stats_used_bytes'+label
cap='kubelet_volume_stats_capacity_bytes'+label
print(urllib.parse.urlencode({'query':f'max(100 * ({used} / {cap}) and (time() - timestamp({used}) < 180) and (time() - timestamp({cap}) < 180))'}))
PY
)
  k get --raw "/api/v1/namespaces/$promns/services/$scheme:$promservice:$promport/proxy/api/v1/query?$q" |
    python3 -c 'import json,sys,math; a=json.load(sys.stdin); x=a["data"]["result"]; assert a["status"]=="success" and len(x)==1; v=float(x[0]["value"][1]); assert math.isfinite(v) and 0<=v<=100; print(f"{v:.3f}")'
}
ge75() { awk -v n="$1" 'BEGIN{exit !(n>=75)}'; }
kn exec pg -- pgbench -i -s 1 -U postgres postgres
sql "CREATE TABLE payload (id bigserial PRIMARY KEY, data bytea NOT NULL); ALTER TABLE payload ALTER COLUMN data SET STORAGE EXTERNAL; INSERT INTO payload(data) VALUES (decode('0011223344556677','hex'));"
sentinel=$(sql "SELECT md5(data) FROM payload WHERE id=1")
# Continue at a bounded rate during fill and resize, without reaching disk exhaustion.
kn exec pg -- env BENCH_SECONDS="$((5400+soak))" sh -c 'pgbench -T "$BENCH_SECONDS"  -P 5 -c 2 -j 2 -R 10 -U postgres postgres >/tmp/pgbench.log 2>&1 </dev/null & echo $! >/tmp/pgbench.pid'
bench_ok() {
  kn exec pg -- sh -c 'kill -0 "$(cat /tmp/pgbench.pid)" && ! grep -E "aborted|ERROR:|FATAL:|PANIC:|failed [1-9]|failed transactions: [1-9]" /tmp/pgbench.log'
}
if [[ $recovery == 1 ]]; then
  [[ $(k get pv "$pv" -o jsonpath='{.spec.csi.controllerExpandSecretRef.name}') == resize-gate ]] || die 'Missing CSI reference'
  roll_under_load "$CANDIDATE" upgrade
  roll_under_load "$BASELINE" rollback
  roll_under_load "$CANDIDATE" redeployment
fi
baseline=""
for ((i=0;i<90;i++)); do
  baseline=$(metric 2>/dev/null || true)
  [[ -n "$baseline" ]] && break
  sleep 5
done
[[ -n "$baseline" ]] && ! ge75 "$baseline" || die 'Missing fresh below-threshold baseline metric'
echo "Baseline fresh Prometheus utilization=$baseline% request=$(request)"
kn create -f - <<YAML
apiVersion: autoscaling.volume-autoscaler.io/v1alpha1
kind: VolumeAutoscaler
metadata:
  name: load
spec:
  target:
    pvcName: data
  thresholdPercent: 75
  maxSize: ${max}Gi
  increasePercent: 1
  increaseMinimum: 1Gi
  pollInterval: 30s
  cooldownPeriod: ${cooldown}s
  prometheusURL: "$prom"
YAML
sleep 65
[[ $(request) == "${initial}Gi" ]] || die 'Expanded before threshold'
[[ $(events) == 0 || -z $(events) ]] || die 'Scale event before threshold'
rows=1
fill() {
  local starting_request batch_rows fill_deadline
  fill_deadline=$((SECONDS+900))
  starting_request=$(request)
  # Actual PostgreSQL tuples/TOAST; no artificial sparse files. Batches are 8-32MiB
  # plus TOAST/WAL overhead; checkpoint bounds extra WAL. Stop at 78%, abort at 90%.
  for ((batch=0;batch<2400;batch++)); do
    ((SECONDS<fill_deadline)) || die "Fill deadline exceeded"
    if [[ $(request) != "$starting_request" ]]; then echo "Autoscaler already requested growth; stop SQL fill"; return; fi
    read -r total used <<<"$(fs)"
    [[ "$total" =~ ^[0-9]+$ && "$used" =~ ^[0-9]+$ && "$total" -gt 0 ]] || die 'Invalid filesystem reading'
    ((used*100 < total*90)) || die 'Filesystem safety ceiling reached'
    if ((used*100 >= total*78)); then echo "Measured filesystem use=$((used*100/total))%"; return; fi
    bench_ok || die 'pgbench stopped or logged an error'
    batch_rows=2048
    if ((used*100 < total*70)); then batch_rows=8192; fi
    sql "INSERT INTO payload(data) SELECT decode(repeat(md5(random()::text),256),'hex') FROM generate_series(1,$batch_rows);"
    sql 'CHECKPOINT;'
    rows=$((rows+batch_rows))
  done
  die 'Fill could not attain threshold within bounded writes'
}
for ((stage=1;stage<=stages;stage++)); do
  old=$((initial+stage-1)); expected=$((old+1))
  read -r before _ <<<"$(fs)"
  txbefore=$(sql 'SELECT count(*) FROM pgbench_history')
  fill
  # Query real kubelet-derived metrics until threshold crosses, or fail rather
  # than treating a direct PVC patch or synthetic metric as autoscaler success.
  crossing=""
  for ((i=0;i<90;i++)); do
    sample=$(metric 2>/dev/null || true)
    if [[ -n "$sample" ]] && ge75 "$sample"; then crossing=$sample; break; fi
    sleep 2
  done
  [[ -n "$crossing" ]] || die 'Did not observe a fresh >=75% Prometheus sample'
  echo "Stage $stage trigger metric=$crossing% expected request=${expected}Gi"
  if [[ $recovery == 1 && $stage == 1 ]]; then fault_and_failover; fi
  deadline=$((SECONDS+resize_timeout)); after=0
  while ((SECONDS<deadline)); do
    req=$(request); cap=$(capacity); read -r after _ <<<"$(fs)"
    [[ "$req" == "${old}Gi" || "$req" == "${expected}Gi" ]] || die "Unexpected request $req"
    bench_ok || die 'pgbench stopped or logged an error'
    if [[ "$req" == "${expected}Gi" && "$cap" == "${expected}Gi" && "$after" -gt "$before" ]]; then break; fi
    sleep 10
  done
  [[ "$req" == "${expected}Gi" && "$cap" == "${expected}Gi" && "$after" -gt "$before" ]] || die 'Resize did not converge; inspect backend limits'
  [[ $(events) == "$stage" ]] || die 'Unexpected autoscaler scale event count'
  [[ $(kn get pod pg -o jsonpath='{.metadata.uid}') == "$uid" && $(kn get pod pg -o jsonpath='{.status.containerStatuses[0].restartCount}') == 0 ]] || die 'Pod replaced or restarted'
  [[ $(sql "SELECT md5(data) FROM payload WHERE id=1") == "$sentinel" && $(sql 'SELECT count(*) FROM payload') == "$rows" ]] || die 'Database payload integrity failed'
  txafter=$(sql 'SELECT count(*) FROM pgbench_history')
  ((txafter>txbefore)) || die 'No benchmark transactions across resize'
  [[ $(sql 'SELECT (SELECT coalesce(sum(abalance::bigint),0) FROM pgbench_accounts)=(SELECT coalesce(sum(delta::bigint),0) FROM pgbench_history)') == t ]] || die 'pgbench balances/history inconsistent'
  echo "PASS stage $stage: PVC $req/$cap, filesystem $before->$after KiB, transactions $txbefore->$txafter, payload rows=$rows, original pod"
  if [[ $recovery == 1 && $stage == 1 ]]; then echo "PASS CSI external-resizer recovery after failed Secret lookup, one expansion"; fi
  kn get volumeautoscaler load -o yaml
  if ((stage<stages)); then
    echo 'Next stage is opt-in; verify prior cloud modification is complete before further growth.'
    # Provider-specific modification windows cannot be proven through the CSI API.
    # Wait at least cooldown; abort boundedly if backend refuses subsequent resize.
    sleep "$cooldown"
    timeout -k 10s "${backend_timeout}s" "$backend_ready_check" "$handle" || die "Previous backend modification not confirmed complete; skipping second resize"
  fi
done
# Challenge the cap with continuing actual database growth and a fresh high sample.
fill
capmetric=""
for ((i=0;i<90;i++)); do
  sample=$(metric 2>/dev/null || true)
  if [[ -n "$sample" ]] && ge75 "$sample"; then capmetric=$sample; break; fi
  sleep 2
done
[[ -n "$capmetric" ]] || die 'Could not observe fresh cap challenge metric'
last_scale=$(kn get volumeautoscaler load -o jsonpath='{.status.pvcs[?(@.name=="data")].lastScaleTime}')
delay=$(python3 - "$last_scale" "$cooldown" <<'PYTIME'
import datetime,sys,math
t=datetime.datetime.fromisoformat(sys.argv[1].replace('Z','+00:00')).timestamp()
print(max(75,math.ceil(t+int(sys.argv[2])-datetime.datetime.now(datetime.timezone.utc).timestamp())+75))
PYTIME
)
((delay<=cooldown+90)) || die 'Unexpected scale timestamp'
sleep "$delay"
post_cap_metric=$(metric 2>/dev/null || true)
[[ -n "$post_cap_metric" ]] && ge75 "$post_cap_metric" || die 'Pressure not sustained after cooldown at cap'
[[ $(request) == "${max}Gi" && $(events) == "$stages" ]] || die 'Cap violated'
bench_ok || die 'pgbench stopped or logged an error'
[[ $(sql 'SELECT count(*) FROM payload') == "$rows" && $(sql "SELECT md5(data) FROM payload WHERE id=1") == "$sentinel" ]] || die 'Integrity failed at cap'
[[ $(kn get pod pg -o jsonpath='{.metadata.uid}') == "$uid" && $(kn get pod pg -o jsonpath='{.status.containerStatuses[0].restartCount}') == 0 ]] || die 'Pod continuity failed at cap'
echo "PASS: cap held at ${max}Gi with $capmetric% measured usage and $post_cap_metric% after cooldown; $stages scale event(s); no pod restart"
if ((soak)); then
  # The benchmark runtime includes the soak interval.
  start_tx=$(sql 'SELECT count(*) FROM pgbench_history')
  previous=$start_tx
  end=$((SECONDS+soak))
  while ((SECONDS<end)); do
    sleep 30
    bench_ok || die 'Benchmark failed during soak'
    current=$(sql 'SELECT count(*) FROM pgbench_history')
    ((current>previous)) || die 'No transaction progress during soak'
    previous=$current
    [[ $(request) == "${max}Gi" && $(capacity) == "${max}Gi" && $(events) == "$stages" ]] || die 'Unexpected expansion during soak'
    [[ $(kn get pod pg -o jsonpath='{.metadata.uid}') == "$uid" && $(kn get pod pg -o jsonpath='{.status.containerStatuses[0].restartCount}') == 0 ]] || die 'Database interrupted during soak'
    [[ $(sql "SELECT md5(data) FROM payload WHERE id=1") == "$sentinel" ]] || die 'Soak checksum mismatch'
    echo "Soak progress: history=$current"
  done
  [[ $(sql 'SELECT count(*) FROM payload') == "$rows" ]] || die 'Payload count changed'
  echo "PASS soak: ${soak}s minimum, history $start_tx->$previous, cap ${max}Gi"
fi
kn exec pg -- tail -n 8 /tmp/pgbench.log
