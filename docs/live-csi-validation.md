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
| AKS server v1.37.2; node v1.37.2 | Azure Disk CSI v1.36.3-3 | `sha256:5495da37efb10fc00c5b6b839dfbbe9d17978873f50cb9bdeb62238b3b66c23f` | Online | 2Gi → 3Gi | PVC status 3Gi; 1992552 → 3024680 KiB | Yes; original database pod; zero restarts | Cap held past cooldown; deny test pending | PostgreSQL workload PASS, 2026-12-22 |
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

A nonfatal leader-election log warning was observed: creation of core/v1 Events was forbidden in the operator's own namespace. It did not prevent leader election or successful autoscaling in the run. The manifest correction adds a namespace-scoped Role and RoleBinding for core Event creation/patch/update in the operator namespace only, preserving the existing cluster-wide permissions without granting cluster-wide core Event writes. The tested digest above predates this manifest correction; the [subsequent live tests](live-recovery.md) verified leader-election Events on EKS and AKS.

This smoke run covered only positive expansion and the cap. See the [subsequent workload and resilience results](#cross-provider-results) for separate tests. The leader-election Event permission fix still needs explicit verification.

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

A second automatic expansion (`STAGES=2`) increases the maximum to `INITIAL_GI + 2` GiB. It is explicitly opt-in and requires `BACKEND_READY_CHECK`, an executable, locally reviewed read-only check that receives the test volume handle as its sole argument and returns zero only once the previous backend modification is complete and another is allowed. It runs with a default 60-second timeout (`BACKEND_CHECK_TIMEOUT_SECONDS`, 1–1800 seconds) after the controller cooldown and before the next SQL fill. A failure aborts the test rather than forcing another resize. Driver rate limits and completion states cannot be inferred solely from PVC/filesystem size. Do not perform repeated expansions where backend limits make them unsafe.

Independent pre-cap cooldown enforcement, non-expandable StorageClass rejection, metrics outages/staleness, parallel claims and controller restart recovery must be evaluated as separate bounded cases; this harness does not claim to certify those paths. For a standalone cooldown probe, use a fresh disposable claim with a cap above the first expansion, a sufficiently long cooldown, and sustained utilization above 75% after that first resize; observe a stable request and unchanged scale-event count across at least two polls before cooldown expiry, then remove the test policy without causing an unapproved second backend modification.

**Evidence status:** this harness is an opt-in acceptance tool; syntax/guard checks in regular CI are not live results. The AKS workload evidence below is tied to its exact tested script revision and operator image. The prior 1Gi → 2Gi EBS smoke evidence remains separate.

## Live Azure Disk PostgreSQL workload — 2026-12-22

In an isolated, temporary Azure Kubernetes Service cluster, a real PostgreSQL workload triggered a live, online Azure Disk CSI expansion. The harness ran until completion with a sustained bounded-rate `pgbench` load, and the generated namespace, PV and managed disk were reclaimed.

| Check | Observed result |
| --- | --- |
| Kubernetes control plane and node | `v1.37.2` |
| CSI driver | Azure Disk CSI `v1.36.3-3` |
| Storage configuration | StandardSSD_LRS, ReadWriteOnce filesystem; expandable StorageClass; Delete reclaim policy |
| Operator image digest | `sha256:5495da37efb10fc00c5b6b839dfbbe9d17978873f50cb9bdeb62238b3b66c23f` |
| Exact tested harness script revision | [`f2f9ec011967beac6d55a0d3fdf46d16e8087875`](https://github.com/derhornspieler/storage-autoscaler/blob/f2f9ec011967beac6d55a0d3fdf46d16e8087875/tests/e2e/csi-pgbench.sh) |
| PostgreSQL image digest | `sha256:b05ed042e6779f57c6a9b67eb475035c254a7ac8b6dfb1280491aa5bd83da3b8` |
| Prometheus image digest | `sha256:63805ebb8d2b3920190daf1cb14a60871b16fd38bed42b857a3182bc621f4996` |
| Policy threshold / cooldown | 75% / 120 seconds |
| Fresh baseline utilization | 3.622% |
| Fresh trigger utilization | 78.535% |
| PVC request and reported capacity | 2Gi → 3Gi |
| Mounted filesystem capacity | 1992552 → 3024680 KiB |
| Independent Azure disk capacity after resize | Not captured; PVC status and mounted filesystem growth were verified |
| Database progress across the resize | Transaction counter 1043 → 5887; 266241 payload rows at the stage check |
| Workload continuity | Original database pod; zero container restarts |
| Maximum size and cooldown | 75.128% actual utilization both before and after cooldown; still capped at 3Gi; exactly one scale event |
| Harness result | Exit status 0 (pass), including the harness data/integrity assertions |
| Kubernetes cleanup | Generated test namespace and PV removed |
| Azure cleanup | Independent managed-disk lookup returned `ResourceNotFound`; both temporary resource groups subsequently verified absent |

The harness revision above predates subsequent changes to the harness and CI guards. This evidence does not certify a later script revision, other images or versions, additional failure-mode and multi-stage cases, or every storage driver. The maximum-size check is distinct from a standalone cooldown check with growth headroom.

An earlier EKS workload attempt was inconclusive. The separate EKS run below verified the first expansion.

This record contains only sanitized test measurements, public code references and public image digests. It is implementation evidence, not certification or a comprehensive production-readiness guarantee.


## Cross-provider results

### Recovery and upgrade coverage

The [controller tests](https://github.com/derhornspieler/storage-autoscaler/actions/runs/51122652549) and [isolated Kubernetes checks](https://github.com/derhornspieler/storage-autoscaler/actions/runs/51122652657) passed on [dbde0bd](https://github.com/derhornspieler/storage-autoscaler/tree/dbde0bde3041d2e55e38130ff08871985554f38a). The initial cloud runs used earlier builds. [Live recovery results](live-recovery.md#live-recovery-results-on-2026-12-22) cover the three scenarios below on both providers.

| Scenario | Verified evidence | Live acceptance criteria |
| --- | --- | --- |
| CSI failure and recovery | The simulated PVC reported `ControllerResizeFailed`. The controller held the request at 2 GiB until the error cleared, then requested 3 GiB exactly once. | In an isolated test, induce a reversible failure limited to one disposable claim. Record CSI events, requested and actual capacity and eligible retries. Verify convergence after recovery with no excess growth. |
| Leader failover during expansion | Both cloud runs restarted the controller during a pending resize. In kind, a second replica took over the Lease and recorded a leader election Event. | With two replicas and a pending resize, remove the elected operator pod. Verify a new holder, one scale event, filesystem growth and continued writes. |
| Upgrade and rollback under load | In kind, two replicas rolled forward to the candidate and back to the baseline with readiness and leadership checks. | During PostgreSQL writes, record both image digests, transaction progress, pod identity, checksums and capacity before and after each rollout. Verify no duplicate expansion. |

Additional CI checks covered service account permissions, missing and malformed metrics, a 120-second freshness boundary in Prometheus, and startup with preloaded images after removing the kind node's default routes. Full offline installation and disconnected CSI expansion remain unverified.

**Soak excluded.** The extended PostgreSQL soak is optional and excluded from this acceptance record. No sustained-duration pass is claimed. The workload measurements below cover the observed resize windows.

### PostgreSQL under load · 2026-12-22

[Download the stage measurements as CSV](validation/2026-12-22-pgbench.csv). Each row represents one observed expansion in a disposable lab. The controller evaluated Prometheus filesystem usage against a 75% threshold while PostgreSQL accepted writes. Both original database pods stayed up with zero container restarts.

| Observation | EKS / EBS CSI | AKS / Azure Disk CSI |
| --- | ---: | ---: |
| Baseline → trigger | 0.001% → 78.251% | 3.622% → 78.535% |
| PVC request and reported capacity | 2 → 3 GiB | 2 → 3 GiB |
| Mounted filesystem (KiB) | 1,992,552 → 3,024,680 | 1,992,552 → 3,024,680 |
| pgbench history rows before → after | 757 → 3,977 | 1,043 → 5,887 |
| Payload rows at stage check | 268,289 | 266,241 |
| Independent backend observation | Same attached EBS volume grew from 2 to 3 GiB | Disk size not captured |

History counts are cumulative samples of `pgbench_history`. Their increase shows transaction progress across each resize. The sampling windows differed, so these counts cannot rank providers by throughput or establish a latency or availability guarantee.

**Scope.** EKS passed stage one. After the 120-second cooldown the first EBS modification was still optimizing, so the harness skipped the second expansion. A separate retry completed both stages as described below. The [AKS record](#live-azure-disk-postgresql-workload--2026-12-22) covers one stage and a 3 GiB cap. The extended AKS run lost its ephemeral logs. Azure activity records confirmed deletion of four disks and both lab groups were absent. Cleanup alone cannot establish the test outcomes.

### EKS consecutive growth retry · 2026-12-22

The two-stage pgbench retry exited 0. It retained a 120-second controller cooldown and extended the harness backend check timeout from 60 to 1,250 seconds. The check confirmed the 3 GiB EBS modification had completed before allowing more writes. The initial usage was 3.596%. The CSV leaves the second baseline blank because it was not sampled separately.

| Growth | Trigger | Filesystem (KiB) | History rows | Payload rows |
| --- | ---: | ---: | ---: | ---: |
| 2 → 3 GiB | 78.512% | 1,992,552 → 3,024,680 | 1,132 → 4,066 | 266,241 |
| 3 → 4 GiB | 78.284% | 3,024,680 → 4,054,752 | 6,264 → 8,511 | 415,745 |

The original pod had zero restarts. Exactly two scale events were recorded. Usage was 75.841% before and after the final cooldown and the 4 GiB cap held. The namespace and PV were removed. CloudFormation reported DELETE_COMPLETE for the disposable stack.

### AKS consecutive growth retry · 2026-12-22

**Partial result.** The [workload harness](https://github.com/derhornspieler/storage-autoscaler/blob/dbde0bde3041d2e55e38130ff08871985554f38a/tests/e2e/csi-pgbench.sh) recorded a 3.626% baseline and a 78.281% trigger against a 75% threshold. The mounted filesystem showed 78% utilization. The original pod stayed up as the PVC grew from 2 to 3 GiB and the filesystem from 1,992,552 to 3,024,680 KiB. History rows increased from 1,843 to 7,072 with 268,289 payload rows at verification.

The PostgreSQL harness and combined suite both exited 1. The retained summary contains no second-stage pass or error detail. The cause is undetermined. The CSV records only the confirmed first stage. The earlier single-stage cap result and the separate resilience run (exit 0) remain valid. The AKS cluster and node resource groups were absent at cleanup verification. See the [later two-stage run](live-recovery.md) for separate evidence.

### EKS resilience · 2026-12-22

The live resilience harness exited 0. These results apply to the EKS run only. The separate AKS rerun is recorded below.

| Scenario | Observed result |
| --- | --- |
| Metrics outage and recovery | No resize during the outage. Scaling resumed after recovery. |
| Concurrent policies in two namespaces | Two eligible claims grew from 1 to 2 GiB each. Each mounted filesystem grew from 996,780 to 2,028,392 KiB. |
| Inode pressure | 2.002% inode usage triggered growth with only 0.005% byte usage. |
| Controller restart during pending resize | Both claims converged without a duplicate expansion. |
| Cooldown and maximum size | Cooldown held with room to grow. The separate 2 GiB cap held under pressure. |
| Non-expandable StorageClass | The control claim stayed at 1 GiB. |
| Workload integrity | Original workload pods, zero restarts and matching sentinel checksums. |

### AKS resilience · 2026-12-22

The independent rerun exited 0 after removing the test namespaces and PVs. It used Azure Disk CSI (`disk.csi.azure.com`), the `managed-csi` class, [resilience harness 0cfc640](https://github.com/derhornspieler/storage-autoscaler/blob/0cfc640a0308e63dfb8b7ed48fd5c749094aace5/tests/e2e/csi-resilience.sh) and operator digest `sha256:5495da37efb10fc00c5b6b839dfbbe9d17978873f50cb9bdeb62238b3b66c23f`.

| Scenario | Observed result |
| --- | --- |
| Metrics outage | At 13.178% byte usage the controller reported PollError and left claims unchanged. |
| Recovery and namespace isolation | Two independent policies each expanded only their selected 1 GiB claim to 2 GiB. Both filesystems grew from 996,780 to 2,028,392 KiB. |
| Inode pressure | 2.002% inode usage crossed the 1% trigger with 0.031% byte usage below the 99% byte threshold. |
| Pending resize and restart | A resize was pending when the operator restart was submitted. Both claims converged with one scale event each. |
| Cooldown | Pressure held at 6.476% above the 5% threshold while there was headroom to 3 GiB. No second patch occurred. |
| Cap | A 2 GiB maximum held at 6.476% after reducing the cooldown to one second. |
| Non-expandable class | At 13.178% usage the control claim stayed at 1 GiB. Azure independently reported three attached disks of 2, 2 and 1 GiB in Succeeded state. |
| Integrity | All original workload pods remained in place with zero restarts and matching sentinel checksums. |

These are sanitized observations from the test runs. The EKS workload and resilience summary lacks independently verified revision and image metadata. Do not infer those versions from the earlier smoke test. See [the PostgreSQL harness](../tests/e2e/csi-pgbench.sh) and [the resilience harness in PR #24](https://github.com/derhornspieler/storage-autoscaler/blob/0cfc640a0308e63dfb8b7ed48fd5c749094aace5/tests/e2e/csi-resilience.sh) for the procedures.

### Recording subsequent runs

1. Record UTC date, Kubernetes and CSI versions, StorageClass expansion and reclaim settings, image digests, exact harness commit, policy thresholds, cooldown and cap.
2. Before starting a run, choose private storage that survives shell termination and lab deletion. Capture stdout, stderr and the harness exit code there. Keep raw logs private because they can contain cloud identifiers.
3. Publish one sanitized CSV row per observed stage using the header above. Report failures, skips and missing observations separately with reasons. Preserve earlier attempts. Verify the volume identity and size independently where possible.
4. Check workload identity, restarts, data integrity and backend deletion. Review the sanitized record before committing. Exclude accounts, volume handles, endpoints, credentials and tenant identifiers.

These lab results support the project description and portability discussion in a [CNCF Sandbox application](https://github.com/cncf/sandbox/blob/main/.github/ISSUE_TEMPLATE/application.yml). They do not establish external adoption, CNCF acceptance or certification.
