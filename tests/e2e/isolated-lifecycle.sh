#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Creates only a new local kind cluster. No cloud context or registry push.
set -euo pipefail
[[ $# == 1 && ${1:-} == --run-local-kind ]] || { echo 'Usage: isolated-lifecycle.sh --run-local-kind' >&2; exit 2; }
for c in docker kind kubectl jq; do command -v "$c" >/dev/null; done
work=$(mktemp -d)
name="sa-validation-${work##*.}"
name=${name,,}
export KUBECONFIG="$work/config"
export KIND_EXPERIMENTAL_DOCKER_NETWORK="$name"
baseline=ghcr.io/derhornspieler/storage-autoscaler@sha256:5495da37efb10fc00c5b6b839dfbbe9d17978873f50cb9bdeb62238b3b66c23f
cleanup() {
  rc=$?
  trap - EXIT
  kind delete cluster --name "$name" || rc=1
  docker network rm "$name" || rc=1
  docker image rm "$name:baseline" "$name:candidate" >/dev/null || true
  rm -rf "$work"
  exit "$rc"
}
docker network create "$name"
trap cleanup EXIT
docker pull "$baseline"
docker tag "$baseline" "$name:baseline"
docker build -t "$name:candidate" .
[[ $(docker image inspect -f '{{.Id}}' "$name:baseline") != $(docker image inspect -f '{{.Id}}' "$name:candidate") ]]
kind create cluster --name "$name" --wait 150s
# Import just the native platform. The index also references unpulled architectures.
platform=$(docker version --format "{{.Server.Os}}/{{.Server.Arch}}")
for tag in baseline candidate; do
  docker image save --platform "$platform" "$name:$tag" | docker exec -i "$name-control-plane" ctr -n k8s.io images import --platform "$platform" -
  docker exec "$name-control-plane" crictl inspecti "$name:$tag" >/dev/null
done
k() { kubectl --context "kind-$name" --request-timeout=90s "$@"; }
ns=storage-autoscaler
op() { k -n "$ns" "$@"; }
# kind requires a default route during bootstrap. Disconnect only our
# disposable node after staging, before deploying the operator.
node() { docker exec "$name-control-plane" "$@"; }
node ip -4 route del default
if [[ -n $(node ip -6 route show default) ]]; then node ip -6 route del default; fi
isolated() {
  [[ -z $(node ip -4 route show default) && -z $(node ip -6 route show default) ]]
  if node ip route get 192.0.2.1 >/dev/null 2>&1; then return 1; fi
  docker inspect "$name-control-plane" | jq -e --arg n "$name" '.[0].NetworkSettings.Networks | keys == [$n]' >/dev/null
}
isolated
k apply -f namespace.yaml -f crd.yaml -f rbac.yaml -f service.yaml
k create namespace other
sa=system:serviceaccount:storage-autoscaler:storage-autoscaler
can() {
  local want=$1 got
  shift
  got=$(k auth can-i --as="$sa" "$@" 2>/dev/null) || [[ $got == no ]]
  [[ $got == "$want" ]] || { echo "Unexpected permission: $* ($got)"; exit 1; }
}
can yes patch pvc -n other
can yes create events -n "$ns"
can no create events -n other
can no get secrets -n other
can no delete pvc -n other
can no patch persistentvolumes
can no patch storageclasses
echo 'PASS service account permissions'
k create --dry-run=client -f deployment.yaml -o json | jq --arg i "$name:baseline" '.spec.replicas=2 | .spec.template.spec.containers[0] += {image:$i,imagePullPolicy:"Never"}' | k apply -f -
ready() {
  op rollout status deployment/storage-autoscaler --timeout=80s
  op get pods -l app.kubernetes.io/name=storage-autoscaler -o json | jq -e --arg img "$name:$1" '
    [.items[]|select(.metadata.deletionTimestamp == null)] | length==2 and all(.[];
      .spec.containers[0].image==$img and .spec.containers[0].imagePullPolicy=="Never" and
      .status.containerStatuses[0].ready==true and .status.containerStatuses[0].restartCount==0)' >/dev/null
}
leader() {
  local h
  for i in {1..40}; do
    h=$(op get lease volume-autoscaler.io -o jsonpath='{.spec.holderIdentity}' 2>/dev/null || true)
    if [[ -n "$h" && "$h" != "${1:-}" ]] && op get pod "${h%%_*}" -o json | jq -e '.metadata.deletionTimestamp==null and .status.containerStatuses[0].ready' >/dev/null; then
      echo "$h"; return 0
    fi
    sleep 2
  done
  return 1
}
ready baseline
old=$(leader)
echo 'PASS isolated baseline deployment from preloaded image'
op set image deployment/storage-autoscaler manager="$name:candidate"
ready candidate
current=$(leader "$old")
echo 'PASS upgrade to candidate'
op delete pod "${current%%_*}" --wait=false
next=$(leader "$current")
ready candidate
[[ $next != "$current" ]]
op get events -o json | jq -e --arg p "${next%%_*}" 'any(.items[]; .reason=="LeaderElection" and (.message|contains($p)))' >/dev/null
echo 'PASS two replicas, leader replacement and event recording'
op rollout undo deployment/storage-autoscaler
ready baseline
leader "$next" >/dev/null
isolated
echo 'PASS rollback and disconnected operator startup'
