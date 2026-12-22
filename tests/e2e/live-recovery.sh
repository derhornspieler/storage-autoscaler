# SPDX-License-Identifier: Apache-2.0
# Sourced only in disposable recovery mode by csi-pgbench.sh.
op() { k -n storage-autoscaler "$@"; }
holder() { op get lease volume-autoscaler.io -o jsonpath='{.spec.holderIdentity}'; }
history() { sql 'SELECT count(*) FROM pgbench_history'; }
continuity() {
  bench_ok && [[ $(kn get pod pg -o jsonpath='{.metadata.uid}') == "$uid" &&
    $(kn get pod pg -o jsonpath='{.status.containerStatuses[0].restartCount}') == 0 &&
    $(sql 'SELECT md5(data) FROM payload WHERE id=1') == "$sentinel" ]] || die 'Workload continuity failed'
}
prepare_recovery() {
  [[ $(op get deployment storage-autoscaler -o jsonpath='{.spec.replicas}') == 2 ]] || die 'Expected two lab replicas'
  [[ $(op get deployment storage-autoscaler -o jsonpath='{.spec.template.spec.containers[0].image}') == "$BASELINE" ]] || die 'Unexpected operator image'
  [[ $(k get ns storage-autoscaler -o jsonpath='{.metadata.labels.disposable}') == recovery ]] || die 'Expected tagged test installation'
  class="$ns-fault"
  k get sc "$original_class" -o json | jq --arg n "$class" --arg ns "$ns" '
    .metadata={name:$n} | del(.status) |
    .parameters["csi.storage.k8s.io/controller-expand-secret-name"]="resize-gate" |
    .parameters["csi.storage.k8s.io/controller-expand-secret-namespace"]=$ns' | k create -f -
}
roll_under_load() {
  local target=$1 step=$2 before after
  before=$(history)
  op set image deployment/storage-autoscaler manager="$target"
  kubectl --context "$context" -n storage-autoscaler rollout status deployment/storage-autoscaler --timeout=180s
  op get pods -l app.kubernetes.io/name=storage-autoscaler -o json | jq -e --arg t "$target" '
    [.items[] | select(.metadata.deletionTimestamp==null)] |
    length==2 and all(.[]; .status.containerStatuses[0].ready and .spec.containers[0].image==$t)' >/dev/null
  for i in {1..40}; do
    h=$(holder)
    if [[ -n "$h" ]] && [[ $(op get pod "${h%%_*}" -o jsonpath='{.spec.containers[0].image}' 2>/dev/null || true) == "$target" ]]; then break; fi
    sleep 2
  done
  [[ -n "$h" && $(op get pod "${h%%_*}" -o jsonpath='{.spec.containers[0].image}') == "$target" ]]
  after=$(history)
  continuity
  [[ $after -gt $before && $(request) == 2Gi && $(capacity) == 2Gi ]] || die "Unexpected state during $step"
  echo "PASS $step history=$before->$after original pod, checksum intact, 2Gi image=$target"
}
fault_and_failover() {
  local old new before after i observed=false
  for i in {1..80}; do
    if kn get events -o json | jq -e 'any(.items[]; .involvedObject.kind=="PersistentVolumeClaim" and .involvedObject.name=="data" and .type=="Warning" and (.message|contains("resize-gate")))' >/dev/null; then observed=true; break; fi
    sleep 3
  done
  [[ $observed == true ]] || die 'No external resizer fault event'
  echo 'OBSERVED external resizer failed to read resize-gate'
  before=$(history)
  old=$(holder)
  [[ -n "$old" && $(request) == 3Gi && $(capacity) == 2Gi ]] || die 'Not pending at failover'
  op delete pod "${old%%_*}" --wait=false
  for i in {1..60}; do
    new=$(holder)
    if [[ -n "$new" && "$new" != "$old" ]]; then break; fi
    sleep 2
  done
  [[ -n "$new" && "$new" != "$old" ]] || die 'No replacement leader'
  sleep 32
  after=$(history)
  continuity
  [[ $after -gt $before && $(request) == 3Gi && $(capacity) == 2Gi && $(events) == 1 ]] || die 'Pending resize changed during election'
  op get events -o json | jq -e --arg p "${new%%_*}" 'any(.items[]; .reason=="LeaderElection" and (.message|contains($p)))' >/dev/null
  echo "PASS leader changed while pending history=$before->$after events=1"
  kn create secret generic resize-gate
  echo 'RESTORED empty test Secret, awaiting external resizer retry'
}
