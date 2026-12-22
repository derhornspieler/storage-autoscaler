# Resilience acceptance and fault-injection tests

The controller's decisions use the Kubernetes API, PVC/PV/StorageClass state and Prometheus. There are two complementary test levels:

* **Deterministic reconciler tests**: `go test ./internal/controller -run 'TestReconcile'` runs the actual reconciler against an in-process Prometheus-compatible HTTP server and a fake Kubernetes client. It covers real query parsing and error handling, without making a cloud API call or provisioning infrastructure. These are not live CSI compatibility claims.
* **Live resilience acceptance**: tests real mounted CSI volumes, metrics and claim expansions on an explicitly selected disposable cluster. No cloud API is required by the script itself. Verify backing disk changes/reclamation independently with provider tooling.

## Run live acceptance

Use an otherwise empty disposable EKS, AKS or other Kubernetes test cluster with a ready single-replica autoscaler at `storage-autoscaler/storage-autoscaler`, a working Prometheus endpoint scraping kubelet volume stats, and a compatible expandable CSI StorageClass with a Delete reclaim policy. The Kubernetes identity must be able to create/delete uniquely generated namespaces, a uniquely generated StorageClass, namespaced test workloads/policies, read PVC/PV/metrics, and roll out a restart of the dedicated operator. Do not use a production cluster. The only controller restart is the test operator itself; managed storage controllers, CSI nodes, kubelets and live application pods are never disrupted.

```bash
# Optional UTILITY_IMAGE must offer sh, sleep, dd, df, awk, sha256sum and sync.
# Supply an approved digest-pinned image for reproducibility.
timeout 40m bash tests/e2e/csi-resilience.sh --run-disposable-test \
  TEST_CONTEXT EXPANDABLE_DELETE_CLASS http://prometheus.monitoring.svc:9090
```

The harness creates two generated namespaces and three 1Gi claims. It plans two independent expansions to 2Gi, allows a temporary 3Gi cap on one claim to isolate the cooldown condition, and clones a unique non-expandable class from the nominated test class (preserving its provisioner, parameters, mount options and topology). It does not alter an existing StorageClass. The third PVC is the non-expandable negative control. Its byte writes and inode writes are bounded. It checks real, fresh claim-scoped metrics via the Kubernetes service proxy.

A separate `--validate-config` option prints parsed settings and performs no Kubernetes operations. GitHub Actions exercises that guard and syntax, in addition to the regular Go tests.

| Scenario | Live script assertion | Deterministic controller coverage |
| --- | --- | --- |
| Metrics outage/recovery | Point only the test policy at a nonexistent local service, verify PollError + no resize, restore real service, observe expansion | HTTP 503, missing vector, invalid/zero values; recovery |
| Non-expandable class | Real byte pressure on newly cloned deny class, request unchanged and no scale events | Explicit false and missing allowVolumeExpansion |
| CSI resize pending/failure | Observe real pending capacity when visible, one scale event; no forced managed-driver failure | Pending requests, filesystem resize condition, allocated resize failure, abnormal health |
| Restart | Restart only the dedicated test operator; convergence, one scale event, original application pods | Recreate reconciler during pending and after losing CR status; persistent PVC annotation |
| Concurrent namespaced policies | Same claim name and selector label in two namespaces, independent growth/status; deny claim not selected | Concurrent reconcile calls, selector isolation |
| Cooldown | Sustain real pressure at 2Gi with maxSize 3Gi after initial resize and restart; verify no new event | Persistent last-expansion timestamp and status; advance simulated clock |
| Maximum size | Change cap to actual 2Gi, with 1s cooldown and still-high real pressure, verify no new event | Existing cap and clamping, second simulated resize |
| Inode trigger | Create bounded real empty files, require fresh inode utilization >=1% and byte utilization below 99%; fall back to byte pressure with explicit SKIP if inode stats unavailable or file count too large | Inode-only trigger and disabled inode policy |
| Integrity / continuity | Original application pod UIDs, no restarts, unchanged sentinel checksums, mounted filesystem growth | Not a fake-client assertion |
| Cleanup | Generated namespaces, deny class and recorded PVs removed | Backend reclaim requires independent cloud API evidence |

The test deliberately uses a lower byte threshold (5%) and inode threshold (1%) to keep storage, execution time and failure risk small; it does not represent literally exhausting a filesystem. The high-utilization PostgreSQL/pgbench test validates actual application storage growth at 75%.

A pending CSI state may be too brief to observe. Only claim a restart-during-pending test if a real pending request was observed at restart submission, and distinguish that from verifying state after a completed resize. The deterministic suite covers a blocked/failed resize without breaking a real managed CSI deployment.

## Additional acceptance work

* **Repeated growth under sustained workload:** use the separate PostgreSQL workload test, with two stages only when the chosen backend permits a second resize within the test window. A read-only backend readiness check is required; for drivers with a long modification/cooldown window, report the live second stage as pending, not failed, and keep fake-client tests for controller re-expansion. No additional provider change is needed to exercise the controller cooldown guard.
* **Air-gapped deployment:** validate a mirrored, digest-pinned operator and fixture images plus a cluster-local Prometheus endpoint on an isolated cluster where egress to the internet is demonstrably denied. Document the runtime network boundary and approved registry mirror. Do not assume that creating a Kubernetes NetworkPolicy proves enforcement on every CNI or that these live tests prove full disconnected installation.
* **Concurrency/load scaling:** the suite creates two parallel pressure sources, not a high-scale benchmark. Increase the count only in a separately sized and approved test environment, watching API/CSI quotas and cost.
* **Storage drivers:** validate each backend's own behavior including online vs offline expansion; no single passing backend validates other CSI drivers.

Record exact immutable controller and harness references, Kubernetes and CSI versions, StorageClass settings, sanitized observed output, explicit PASS/FAIL/SKIP, requested/reported filesystem size and backend cleanup. Do not publish resource IDs/volume handles, account/subscription details, credentials, private endpoints or unexecuted results. A live pass is scoped evidence, not a general certification.

## Extended validation

| Area | How to exercise it | What a pass establishes |
| --- | --- | --- |
| RBAC and namespace isolation | Local lifecycle job plus live concurrent claims | Service account can patch PVCs but cannot read Secrets, delete PVCs or edit PVs or classes. Only its namespace permits core Event creation. Cross-namespace PVC access is intentional. Policy isolation is a separate selector test. |
| Stale, missing and malformed samples | TestReconcileFaultRecovery | Simulated empty vector after timestamp filtering, absent samples and broken JSON suppress requests. Valid data restores one request. |
| CSI failure and recovery | TestReconcileFaultRecovery | Injected ControllerResizeFailed suppresses requests across two polls. When cleared, the controller scales once. This does not interrupt a managed driver. |
| Two controllers | Local lifecycle job | Two ready replicas, loss of elected pod, new holder and leader Event. |
| Upgrade and rollback | Local lifecycle job | Deploy pinned baseline, roll forward to a locally built candidate and return to baseline. This checks readiness and leadership, not CRD migration. |
| Sustained writes | PostgreSQL soak below | Continued transaction growth, stable capacity and event count, unchanged pod and payload sentinel. |
| Disconnected deployment | Local lifecycle job | Controller starts with preloaded images, pull policy Never and no default route from the staged kind node. Full offline cluster installation and disconnected CSI growth require a separately isolated environment. |

The candidate filters source samples older than 120 seconds before aggregation. This assumes scrapes comfortably inside that window. A slower deployment may report missing data. The HTTP fixture models filtering and does not execute PromQL. The promtool job evaluates the boundary, stale-only, mixed and forecast cases independently. Verify scrape intervals before rollout. Do not apply candidate behavior retroactively to earlier image results.

Run the local job on an ephemeral Docker host with kind, kubectl and jq. It downloads inputs while staging, creates its own kubeconfig and cluster, then removes the cluster and network on exit.

```sh
bash tests/e2e/isolated-lifecycle.sh --run-local-kind
go test ./internal/controller -run TestReconcileFaultRecovery -count=1
```

For a 30-minute soak at the cap, follow the [PostgreSQL lab prerequisites](live-csi-validation.md). Use a separate approved lab, record the tested digest and retain the exit status and selected results outside the lab. Budget for setup, growth and cleanup in addition to the requested soak duration.

```sh
SOAK_SECONDS=1800 bash tests/e2e/csi-pgbench.sh --run-disposable-test \
  TEST_CONTEXT TEST_STORAGE_CLASS http://prometheus.monitoring.svc:9090
```

The soak defaults to off. Enabled durations are 60–3600 seconds. Each sample checks transaction progress after a 30-second sleep. An interrupted run is inconclusive. The presence of these tests in the repository alone does not indicate a pass.
