# Live CSI expansion validation

This repeatable acceptance procedure exercises a real CSI driver without any cloud-specific API. Run only in an explicitly selected disposable test cluster/namespace, with an approved expandable StorageClass, an installed autoscaler and a cluster-scoped Prometheus endpoint scraping kubelet volume statistics. Provisioning and growth may incur infrastructure charges. Do not run on production PVCs. Choose a starting/maximum capacity supported by the driver and within quota.

1. Record Kubernetes version, CSI name/version, StorageClass settings, operator image digest and monitoring endpoint. Verify `allowVolumeExpansion: true`.
2. Create a unique test namespace and a new filesystem ReadWriteOnce PVC (for example 1Gi) in that StorageClass; mount it in a disposable test pod using an approved utility image. Wait for the claim to bind and the pod to become ready.
3. Record PVC request/status capacity and pod UID. Inside the pod, record `df -Pk /data`. Create a small test file (for example 128 MiB on a 1 GiB filesystem) with `dd if=/dev/zero of=/data/test.bin bs=1M count=128` and record its checksum.
4. Query Prometheus for `kubelet_volume_stats_used_bytes` and `kubelet_volume_stats_capacity_bytes` with the exact test namespace and claim labels. Confirm fresh, positive capacity and a measured usage ratio. Choose a byte threshold below the measured percentage, but above zero.
5. Apply a VolumeAutoscaler policy in the test namespace targeting only that PVC, with a cap of 2Gi (or another supported test maximum), a minimum increment equal to the desired growth, and a cooldown of at least 30 minutes. See [generic example](../examples/volumeautoscaler.yaml); explicitly set the Prometheus endpoint to the test cluster's service URL.
6. Watch the policy status and PVC events. Verify the operator requests exactly the capped size, the driver expands the PV, PVC status reports the new capacity, and the mounted filesystem grows. Allow backend-specific completion time. For online expansion, require the original pod UID and checksum to remain unchanged. For offline-only expansion, report the pending condition and follow the driver's documented maintenance workflow; the autoscaler itself must not delete or restart the pod.
7. Confirm there is no additional expansion request after the cap or before cooldown. Repeat with a fresh claim using a non-expandable StorageClass and verify the request stays unchanged. Remove only the unique test namespace and verify any provisioned test storage is reclaimed according to its reclaim policy.

## Evidence record

| Kubernetes | CSI driver/version | Operator image digest | Online or offline | Request | PVC and filesystem growth | Data/UID preserved | Cap & deny checks | Result |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| EKS server v1.37.1-eks-91f89a9; node v1.37.3-eks-609cc31 | AWS EBS CSI v1.70.0-eksbuild.1 | `sha256:aa35344c0611a4ab717f3bdd820e02d811d9fd8aae8a51b2e98375e263f50021` | Online | 1Gi → 2Gi | PVC status 2Gi; 996780 → 2028392 KiB | Yes; no writer restarts | Cap held; deny test pending | Positive smoke PASS, 2026-12-22 |
| Other combinations | Pending | Pending | — | — | — | — | — | Not run |

Record dates, exact versions, relevant sanitized events and metrics. Distinguish a positive smoke pass from complete acceptance; only claim the tests and combinations actually exercised. Repeat for distinct driver implementations and Kubernetes versions; a passing run on one driver does not imply compatibility with all drivers.

## Automated online-expansion smoke test

For an approved disposable environment with an installed autoscaler, kubelet volume statistics in a cluster-local Prometheus endpoint, and an expandable CSI StorageClass with a **Delete** reclaim policy:

```bash
bash tests/e2e/csi-smoke.sh --run-disposable-test TEST_CONTEXT TEST_STORAGE_CLASS http://prometheus.monitoring.svc:9090
```

This opt-in command creates one uniquely named test namespace, a 1Gi filesystem PVC and a non-root writer pod. It writes 128 MiB of test data, applies a single-claim policy capped at 2Gi, checks the native PVC request and reported capacity, verifies mounted filesystem growth, original pod identity, no restarts, checksum and scale-event count, then deletes only its generated namespace. It checks that the recorded Kubernetes PV disappears; independently verify actual backend deletion. It never creates a cluster or modifies a StorageClass. Use only a disposable test class and approve storage costs first. `SMOKE_IMAGE` can be set to an approved, preferably digest-pinned BusyBox-compatible image. The cluster must support both sizes and online expansion. An offline-only driver should be evaluated using the manual procedure above.

This is a positive online-expansion smoke test, not the complete acceptance suite. Separately exercise non-expandable classes, cooldown before reaching the cap, actual backend reclamation, and other driver-specific constraints. See the live test record below for the first completed smoke run.

## Live EBS smoke test — 2026-12-22

An isolated, temporary Amazon EKS cluster was used for a positive, online filesystem-expansion smoke test. The controller image was pinned to the previously published `sha-4c362c5` build:

`ghcr.io/derhornspieler/storage-autoscaler@sha256:aa35344c0611a4ab717f3bdd820e02d811d9fd8aae8a51b2e98375e263f50021`

This evidence applies to that tested image and the following environment. It does not certify the current build, a different driver or a larger disk.

| Check | Observed result |
| --- | --- |
| Kubernetes control plane | `v1.37.1-eks-91f89a9` |
| Kubernetes node | `v1.37.3-eks-609cc31` |
| EBS CSI driver | `v1.70.0-eksbuild.1` |
| Volume and reclaim configuration | Encrypted gp3; ReadWriteOnce filesystem; expandable StorageClass; Delete reclaim policy |
| Test data | 128 MiB file |
| PVC requested capacity | 1Gi → 2Gi |
| PVC reported capacity | 1Gi → 2Gi |
| AWS backend capacity | DescribeVolumes confirmed encrypted gp3, 2GiB |
| Mounted filesystem capacity | `df -Pk /data`: 996780 → 2028392 KiB |
| Workload continuity and integrity | Original pod UID and file checksum unchanged; zero writer restarts |
| Policy result | Exactly one scale event; capacity cap held across two additional polls |
| Kubernetes cleanup | Generated test namespace and PV removed |
| AWS storage cleanup | DescribeVolumes for the recorded test volume returned `InvalidVolume.NotFound` |
| Smoke script | Exit status 0 (pass) |

A nonfatal leader-election log warning was observed: creation of core/v1 Events was forbidden in the operator's own namespace. It did not prevent leader election or successful autoscaling in the run. The manifest correction adds a namespace-scoped Role and RoleBinding for core Event creation/patch/update in the operator namespace only, preserving the existing cluster-wide permissions without granting cluster-wide core Event writes. The tested digest above predates this manifest correction; a live RBAC retest is pending.

Additional validation remains pending: non-expandable StorageClass rejection, cooldown while below the maximum cap, additional CSI drivers (including Azure Disk CSI) and Kubernetes versions, and a live retest with the updated RBAC. This positive smoke pass is not the complete acceptance suite, a production-readiness guarantee, or a CNCF certification.

## PostgreSQL workload validation (opt-in)

The additional `tests/e2e/csi-pgbench.sh` harness exercises a real database on a freshly provisioned writable CSI filesystem. It uses a 75% utilization threshold rather than a deliberately low trigger and grows actual PostgreSQL table/TOAST data while `pgbench` runs at a bounded transaction rate. It does not patch PVCs directly or inject metrics.

Run only in an approved disposable cluster on a StorageClass supporting online filesystem expansion and a Delete reclaim policy. Install the autoscaler first, record its image digest and apply the appropriate driver configuration. Use an existing kubelet-volume-metrics Prometheus service if possible; it must be queryable through the Kubernetes API service proxy as well as from the operator. On a brand-new isolated test cluster only, the optional minimal fixture `tests/e2e/lab-prometheus.yaml` can be created (check that its monitoring namespace, cluster role and binding do not already exist):

```bash
kubectl --context TEST_CONTEXT create -f tests/e2e/lab-prometheus.yaml
kubectl --context TEST_CONTEXT -n monitoring rollout status deployment/prometheus --timeout=180s
bash tests/e2e/csi-pgbench.sh --run-disposable-test TEST_CONTEXT TEST_STORAGE_CLASS http://prometheus.monitoring.svc:9090
```

Use the same command with `--validate-config` in place of `--run-disposable-test` to check URL parsing and numerical bounds without touching Kubernetes.

The fixture scrapes nodes through the Kubernetes API's `nodes/proxy`; permission to GET that subresource can expose **more than metrics** from the kubelet and is unsuitable for routine production use. It is deliberately restricted to an isolated disposable cluster, and it uses ephemeral storage and keeps only volume-statistic metrics; do not reuse it as a production monitoring stack. The image is pinned to a known runtime digest; use an independently verified platform-compatible digest if running on another architecture. Remove the fixture and its RBAC after testing (or destroy the disposable cluster); the workload script deletes only its generated namespace and associated PV.

Defaults: 2Gi initial, one 1Gi automatic expansion, 3Gi cap, 75% threshold, 30-second polls, 300-second cooldown; `INITIAL_GI` may be 2–10 and `COOLDOWN_SECONDS` 60–1800. Resize convergence defaults to 1200 seconds (`RESIZE_TIMEOUT_SECONDS` may be 120–1800). An explicitly approved PostgreSQL image (default `postgres:17-bookworm`) can be set with `POSTGRES_IMAGE`; prefer a verified digest. The database is reachable only over local loopback/unix socket and contains generated test data, not application credentials or production records. Bounded increments, filesystem pressure ceiling, read/write limits on the pod, command timeouts and generated namespace cleanup keep the exercise scoped; quota and external deletion still require operator verification.

Acceptance criteria:
- Observe a fresh claim-scoped Prometheus utilization sample below 75%, then verify that policy does not expand during initial polls.
- Insert real SQL data in bounded batches with checkpoints; observe a fresh sample of at least 75%. No direct resize API call from the harness.
- Verify exactly one autoscaler expansion event, expected PVC requested and reported capacities, and actual mounted filesystem growth. Preserve the original pod UID and require zero container restarts.
- Verify concurrent transaction progress during the expansion interval, stable test-row checksum, expected total test-row count and consistency of benchmark account balances and history deltas. Inspect the benchmark log for observed SQL/transaction errors. This is a bounded load and integrity check, not a comprehensive database durability or performance benchmark.
- Continue SQL growth at the cap, observe utilization at or above the threshold, wait past the last resize cooldown plus additional polls, and verify pressure and exact cap still hold.
- Reclaim the generated namespace and recorded PV; verify the exact cloud/other backend volume is gone independently. Logs contain ephemeral backend handles; redact handles, account IDs, endpoints and credentials before sharing evidence publicly.

A second automatic expansion (`STAGES=2`) increases the maximum to `INITIAL_GI + 2` GiB. It is explicitly opt-in and requires `BACKEND_READY_CHECK`, an executable, locally reviewed read-only check that receives the test volume handle as its sole argument and returns zero only once the previous backend modification is complete and another is allowed. It runs with a 60-second timeout after the controller cooldown and before the next SQL fill. A failure aborts the test rather than forcing another resize. Driver rate limits and completion states cannot be inferred solely from PVC/filesystem size. Do not perform repeated expansions where backend limits make them unsafe.

Independent pre-cap cooldown enforcement, non-expandable StorageClass rejection, metrics outages/staleness, parallel claims and controller restart recovery must be evaluated as separate bounded cases; this harness does not claim to certify those paths. For a standalone cooldown probe, use a fresh disposable claim with a cap above the first expansion, a sufficiently long cooldown, and sustained utilization above 75% after that first resize; observe a stable request and unchanged scale-event count across at least two polls before cooldown expiry, then remove the test policy without causing an unapproved second backend modification.

**Evidence status:** this harness is an opt-in acceptance tool; syntax/guard checks in regular CI are not live results. Record the exact tested commit, runtime image digests, Kubernetes and driver versions, threshold samples, data and transaction checks, cooldown/cap observations and backend cleanup only after executing it. The prior 1Gi → 2Gi EBS smoke evidence remains separate.
