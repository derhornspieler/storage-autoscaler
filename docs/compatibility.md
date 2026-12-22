# Compatibility

The core is provider-neutral. A backend must support CSI volume expansion and kubelet filesystem statistics; its StorageClass must allow expansion. Raw block and unbound volumes are not eligible. Drivers can additionally require offline expansion, impose maximum sizes, modification rate limits or asynchronous completion; users must coordinate these constraints.

The following driver families are candidates for validation, not certified support: EBS, Azure Disk, Google Persistent Disk, vSphere, Longhorn, Ceph RBD and other conforming drivers. Current automated tests use simulated driver names; they do not exercise real cloud resources or CSI backends.

[Generic policy](../examples/volumeautoscaler.yaml) works without choosing a provider in controller code. [Optional EBS example](../examples/eks/) demonstrates provider-dependent StorageClass configuration and a conservative cooldown; it is not required by the core. [Optional AKS / Azure Disk CSI validation example](../examples/aks/) uses the same generic test harness with a disposable Azure Disk StorageClass; live validation is pending. Actual cloud quotas must be monitored separately.


Use the [live CSI acceptance procedure](live-csi-validation.md) to establish reproducible driver-specific evidence. No live driver results are claimed yet.
