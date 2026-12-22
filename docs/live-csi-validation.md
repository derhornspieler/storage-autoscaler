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
