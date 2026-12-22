# Compatibility

The core is provider-neutral. A backend must support CSI volume expansion and kubelet filesystem statistics; its StorageClass must allow expansion. Raw block and unbound volumes are not eligible. Drivers can additionally require offline expansion, impose maximum sizes, modification rate limits or asynchronous completion; users must coordinate these constraints.

Unit tests use simulated drivers. [Live results](live-csi-validation.md#cross-provider-results) apply only to the tested configurations.

| CSI driver family | Live evidence |
| --- | --- |
| AWS EBS CSI (`ebs.csi.aws.com`) | PostgreSQL 2 → 3 → 4 GiB, cap and resilience passed. Earlier online-expansion smoke passed (encrypted gp3; EKS v1.37.1, EBS CSI v1.70.0-eksbuild.1). [Detailed test record](live-csi-validation.md#live-ebs-smoke-test--2026-12-22) |
| Azure Disk CSI (`disk.csi.azure.com`) | PostgreSQL 2 → 3 → 4 GiB and cap passed on a fresh claim following an earlier incomplete run. The independent resilience rerun passed all eight functional checks. [Test record](live-csi-validation.md#live-azure-disk-postgresql-workload--2026-12-22) |
| Google Persistent Disk CSI | Pending |
| vSphere CSI | Pending |
| Longhorn | Pending |
| Ceph RBD CSI | Pending |
| Other conforming drivers | Pending |

[Generic policy](../examples/volumeautoscaler.yaml) works without choosing a provider in controller code. [Optional EBS example](../examples/eks/) demonstrates provider-dependent StorageClass configuration and a conservative cooldown; it is not required by the core. [Optional AKS / Azure Disk CSI validation example](../examples/aks/) illustrates a disposable Azure Disk StorageClass. Actual cloud quotas must be monitored separately.


Use the [live CSI acceptance procedure](live-csi-validation.md) to establish reproducible driver-specific evidence. See [live recovery](live-recovery.md) for upgrade, rollback, leader-election Events and recovery from a CSI resizer Secret lookup failure on both providers. Other driver and cluster combinations remain unverified.
