# Compatibility

The core is provider-neutral. A backend must support CSI volume expansion and kubelet filesystem statistics; its StorageClass must allow expansion. Raw block and unbound volumes are not eligible. Drivers can additionally require offline expansion, impose maximum sizes, modification rate limits or asynchronous completion; users must coordinate these constraints.

Automated unit tests use simulated driver names. A live online-expansion smoke test passed for one AWS EBS CSI / EKS combination on December 22, 2026; this is evidence for that exact tested configuration, not certified or universal support. Other driver families and configurations require their own validation.

| CSI driver family | Live evidence |
| --- | --- |
| AWS EBS CSI (`ebs.csi.aws.com`) | Positive online-expansion smoke passed (encrypted gp3; EKS v1.37.1, EBS CSI v1.70.0-eksbuild.1). [Detailed test record](live-csi-validation.md#live-ebs-smoke-test--2026-12-22) |
| Azure Disk CSI | Pending |
| Google Persistent Disk CSI | Pending |
| vSphere CSI | Pending |
| Longhorn | Pending |
| Ceph RBD CSI | Pending |
| Other conforming drivers | Pending |

[Generic policy](../examples/volumeautoscaler.yaml) works without choosing a provider in controller code. [Optional EBS example](../examples/eks/) demonstrates provider-dependent StorageClass configuration and a conservative cooldown; it is not required by the core. [Optional AKS / Azure Disk CSI validation example](../examples/aks/) uses the same generic test harness with a disposable Azure Disk StorageClass; live validation is pending. Actual cloud quotas must be monitored separately.


Use the [live CSI acceptance procedure](live-csi-validation.md) to establish reproducible driver-specific evidence. Remaining acceptance checks include non-expandable StorageClass rejection, cooldown behavior below the capacity cap, other driver/cluster combinations, and a live retest of a namespace-scoped RBAC fix for leader-election Event recording.
