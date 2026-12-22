# Live recovery with PostgreSQL

Use a dedicated disposable cluster only. This mode rolls the operator between two pinned images and deletes its elected pod. It creates a temporary StorageClass with a per-claim controller expansion Secret reference. The referenced Secret is absent until the test observes a real external-resizer failure and leadership change. This exercises the CSI control path before the driver RPC. It does not simulate a storage service outage.

Install the operator with two replicas and the baseline image. Label its namespace `disposable=recovery`. Set BASELINE and CANDIDATE to distinct project images pinned by digest. Ensure the CSI external resizer can get only the test Secret in the test namespace if it lacks access. No credentials are stored in the empty test Secret. Follow the [PostgreSQL lab instructions](live-csi-validation.md) and set `LIVE_RECOVERY=1` and `SOAK_SECONDS=0`. Use a dedicated shell with an isolated kubeconfig.

Require progress during both rollouts, a changed Lease holder and associated Event during a pending resize, one expansion after recovery, a larger filesystem, matching payload and no database restarts. The script leaves the candidate installed on success. Check backend reclamation separately before deleting the lab.

## Running the test

Use an expandable CSI StorageClass with a Delete reclaim policy and a working cluster-local Prometheus service. Choose test images before the run. The following example pins the baseline and candidate used on 2026-12-22.

```bash
export BASELINE=ghcr.io/derhornspieler/storage-autoscaler@sha256:e374be2e5fd3cdd2d12d34b232dde2410ff94786cd5c8f73954f249d7a513237
export CANDIDATE=ghcr.io/derhornspieler/storage-autoscaler@sha256:7d9daca9c16d75cdc69fc6bfe8bfde4c3fe9b2fd3397f68902e11e7458819fae
export POSTGRES_IMAGE=docker.io/library/postgres@sha256:b05ed042e6779f57c6a9b67eb475035c254a7ac8b6dfb1280491aa5bd83da3b8
export LIVE_RECOVERY=1 SOAK_SECONDS=0 COOLDOWN_SECONDS=120
bash tests/e2e/csi-pgbench.sh --run-disposable-test \
  "$TEST_CONTEXT" "$TEST_CLASS" http://prometheus.monitoring.svc:9090
```

For a second expansion, set `STAGES=2` and `BACKEND_READY_CHECK` to the path of an executable that receives the volume handle. It must verify the test disk's identity, 3 GiB size and completed first modification before returning success. The controller never receives cloud credentials.

If the external resizer lacks Secret read access, use a second shell with the same isolated test context. Verify the generated namespace and the actual controller ServiceAccount before running these commands. The test namespace is deleted on exit, which also removes this role and binding.

```bash
kubectl --context "$TEST_CONTEXT" -n "$TEST_NAMESPACE" create role read-empty-gate \
  --verb=get --resource=secrets --resource-name=resize-gate
kubectl --context "$TEST_CONTEXT" -n "$TEST_NAMESPACE" create rolebinding read-empty-gate \
  --role=read-empty-gate --serviceaccount="kube-system:$CSI_CONTROLLER_SA"
```

Keep raw logs private. Record the failure event, leader change, continued transaction counts, scale event count, filesystem sizes and final result. A successful image rollout by itself proves no resize behavior.

## Live recovery results on 2026-12-22

Both labs ran PostgreSQL on an attached filesystem with pgbench writing throughout. The [harness revision](https://github.com/derhornspieler/storage-autoscaler/tree/1b34586f5feab712461e936eca77e2272180d230/tests/e2e) used the image digests above. The candidate was built from [b1decb9](https://github.com/derhornspieler/storage-autoscaler/commit/b1decb9eaec53f109d0d9bdb89aa6108beef4ed7). See the [stage measurements](validation/2026-12-22-pgbench.csv) for utilization, transaction history and filesystem size.

| Check | EKS 1.37.1, EBS CSI 1.70.0 | AKS 1.37.2, Azure Disk CSI 1.36.3-3 |
| --- | --- | --- |
| Upgrade, history rows | 10 → 499 | 14 → 454 |
| Rollback, history rows | 551 → 1,165 | 487 → 903 |
| Redeploy candidate, history rows | 1,210 → 1,512 | 932 → 1,341 |
| Leader replacement, history rows | 4,060 → 4,635 | 3,777 → 4,268 |
| PVC during election | 3 GiB requested, 2 GiB available | 3 GiB requested, 2 GiB available |
| Trigger at 75% threshold | 75.134% | 78.279% |

Each rollout retained the original database pod, sentinel checksum and 2 GiB capacity. In both labs the resizer reported a missing expansion Secret. On EKS the resizer received a namespace-local permission to get only the empty test Secret. Each new Lease holder had a matching LeaderElection Event and the scale count stayed at one during failover. After the Secret was created, the resizer retried and both filesystems grew from 1,992,552 to 3,024,680 KiB. The original pods had zero restarts. Payload counts, sentinel checksums and pgbench balances matched. These are observed transaction counts across intervals, not throughput or availability guarantees.

The first AKS recovery run passed all three recovery scenarios. It exited 1 when the separate backend check could not confirm readiness for a second resize. It made no second request. The retry used a fresh managed-csi claim on the same cluster, with recovery injection disabled and the local backend check timeout extended to 900 seconds. The repository now supports this through `BACKEND_CHECK_TIMEOUT_SECONDS=900`.

The Azure check matched the PV handle to a 3 GiB attached disk in Succeeded state before the second fill. At 76.980% utilization the operator requested 4 GiB. Azure reported 4 GiB attached and Succeeded. The filesystem grew to 4,054,752 KiB and transaction history increased from 4,477 to 8,975 rows during the second stage. The original pod retained all 415,745 payload rows and passed the sentinel and balance checks.

| Completed run | Cap | Pressure at cap | After cooldown | Scale events | Pod restarts | Exit |
| --- | --- | --- | --- | --- | --- | --- |
| EKS recovery | 3 GiB | 77.167% | 78.282% | 1 | 0 | 0 |
| AKS consecutive | 4 GiB | 78.069% | 78.069% | 2 | 0 | 0 |

Both completed runs used a 75% threshold and a 120-second cooldown. Both removed their test namespaces and PVs. Before cluster teardown, no matching test EBS volumes or Azure data disks remained. The extended soak was excluded. The results cover the named configurations only.
