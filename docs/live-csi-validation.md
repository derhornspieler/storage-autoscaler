# Live CSI expansion validation

This repeatable acceptance procedure exercises a real CSI driver without any cloud-specific API. Run only in an explicitly selected disposable test cluster/namespace, with an approved expandable StorageClass, an installed autoscaler and a cluster-scoped Prometheus endpoint scraping kubelet volume statistics. Provisioning and growth may incur infrastructure charges. Do not run on production PVCs. Choose a starting/maximum capacity supported by the driver and within quota.

1. Record Kubernetes version, CSI name/version, StorageClass settings, operator image digest and monitoring endpoint. Verify `allowVolumeExpansion: true`.
2. Create a unique test namespace and a new filesystem ReadWriteOnce PVC (for example 1Gi) in that StorageClass; mount it in a disposable test pod using an approved utility image. Wait for the claim to bind and the pod to become ready.
3. Record PVC request/status capacity and pod UID. Inside the pod, record `df -k /data`. Create a small test file (for example 128 MiB on a 1 GiB filesystem) with `dd if=/dev/zero of=/data/test.bin bs=1M count=128` and record its checksum.
4. Query Prometheus for `kubelet_volume_stats_used_bytes` and `kubelet_volume_stats_capacity_bytes` with the exact test namespace and claim labels. Confirm fresh, positive capacity and a measured usage ratio. Choose a byte threshold below the measured percentage, but above zero.
5. Apply a VolumeAutoscaler policy in the test namespace targeting only that PVC, with a cap of 2Gi (or another supported test maximum), a minimum increment equal to the desired growth, and a cooldown of at least 30 minutes. See [generic example](../examples/volumeautoscaler.yaml); explicitly set the Prometheus endpoint to the test cluster's service URL.
6. Watch the policy status and PVC events. Verify the operator requests exactly the capped size, the driver expands the PV, PVC status reports the new capacity, and the mounted filesystem grows. Allow backend-specific completion time. For online expansion, require the original pod UID and checksum to remain unchanged. For offline-only expansion, report the pending condition and follow the driver's documented maintenance workflow; the autoscaler itself must not delete or restart the pod.
7. Confirm there is no additional expansion request after the cap or before cooldown. Repeat with a fresh claim using a non-expandable StorageClass and verify the request stays unchanged. Remove only the unique test namespace and verify any provisioned test storage is reclaimed according to its reclaim policy.

## Evidence record

| Kubernetes | CSI driver/version | Operator image digest | Online or offline | Request | PVC and filesystem growth | Data/UID preserved | Cap & deny checks | Result |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Pending | Pending | Pending | — | — | — | — | — | Not run |

Record dates, exact versions, relevant sanitized events and metrics. Do not claim a driver is validated until this procedure has actually passed against it. Repeat for distinct driver implementations and Kubernetes versions; a passing run on one driver does not imply compatibility with all drivers.

## Automated online-expansion smoke test

For an approved disposable environment with an installed autoscaler, kubelet volume statistics in a cluster-local Prometheus endpoint, and an expandable CSI StorageClass with a **Delete** reclaim policy:

```bash
bash tests/e2e/csi-smoke.sh --run-disposable-test TEST_CONTEXT TEST_STORAGE_CLASS http://prometheus.monitoring.svc:9090
```

This opt-in command creates one uniquely named test namespace, a 1Gi filesystem PVC and a non-root writer pod. It writes 128 MiB of test data, applies a single-claim policy capped at 2Gi, checks the native PVC request and reported capacity, verifies mounted filesystem growth, original pod identity, no restarts, checksum and scale-event count, then deletes only its generated namespace. It checks that the recorded Kubernetes PV disappears; independently verify actual backend deletion. It never creates a cluster or modifies a StorageClass. Use only a disposable test class and approve storage costs first. `SMOKE_IMAGE` can be set to an approved, preferably digest-pinned BusyBox-compatible image. The cluster must support both sizes and online expansion. An offline-only driver should be evaluated using the manual procedure above.

This is a positive online-expansion smoke test, not the complete acceptance suite. Separately exercise non-expandable classes, cooldown before reaching the cap, actual backend reclamation, and other driver-specific constraints. The script has been syntax-checked; live results are pending.
