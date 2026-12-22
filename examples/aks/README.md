# Optional AKS / Azure Disk CSI validation

This example exercises the same vendor-neutral controller and [online-expansion smoke test](../../tests/e2e/csi-smoke.sh). It is **not** a validated compatibility or Azure certification result. No Azure credentials or APIs are required by the autoscaler; the Azure Disk CSI driver provisions and expands the backing managed disk.

## Prerequisites

- An explicitly approved, disposable AKS environment with a Linux worker node, working Azure Disk CSI driver and sufficient managed-disk quota. Confirm the AKS version and driver image/version, and choose a compatible region/SKU.
- The autoscaler installed from a specific source commit and immutable image digest, as described in [release and operator lifecycle](../../docs/release-lifecycle.md).
- An in-cluster Prometheus-compatible service that scrapes the kubelet `kubelet_volume_stats_used_bytes` and `kubelet_volume_stats_capacity_bytes` series. The configured URL must resolve from the controller namespace.
- An approved budget for AKS, disks, compute, networking and transaction charges. The harness targets a filesystem PVC sized 1Gi initially and 2Gi after expansion; Azure Disk billing can round the provisioned size to an available pricing tier. Confirm the driver permits both requested sizes.

Use an existing authenticated kubeconfig context for **only** the disposable cluster. This procedure does not provision an AKS cluster or configure Azure identity. Do not use a production context or existing workload PVC.

## Prepare the test StorageClass

The optional [StorageClass](storageclass-smoke.yaml) uses the Azure Disk CSI provisioner (`disk.csi.azure.com`), Standard SSD locally redundant storage, ext4, deferred volume binding, and a Delete reclaim policy for test cleanup. Microsoft documents this provisioner, SKU and online filesystem expansion in [Azure Disk CSI storage provisioning](https://learn.microsoft.com/en-us/azure/aks/azure-csi-disk-storage-provision) and [Azure Disk volume expansion](https://learn.microsoft.com/en-us/azure/aks/azure-disk-volume).

```bash
kubectl --context TEST_CONTEXT get csidriver disk.csi.azure.com
# Create, rather than apply, to avoid replacing an existing StorageClass.
kubectl --context TEST_CONTEXT create -f examples/aks/storageclass-smoke.yaml
```

If creation fails because the name already exists, stop. Do not delete or modify that class. Choose a separate reviewed test class name and matching smoke-test argument. An existing authorized class may also be used after verifying its provisioner, `allowVolumeExpansion: true` and `reclaimPolicy: Delete`.

## Run and verify

From the repository root, use the exact kubeconfig context, class and Prometheus URL for your test environment:

```bash
bash tests/e2e/csi-smoke.sh --run-disposable-test TEST_CONTEXT azure-disk-smoke http://prometheus.monitoring.svc:9090
```

The test creates a unique namespace, mounts a temporary claim in a Linux pod, writes 128 MiB, then applies one expansion policy. It verifies the native PVC request and observed capacity, actual filesystem growth, unchanged pod UID, no restarts, data checksum and one scale event. It checks that the recorded PV and namespace disappear during cleanup.

For backend reclamation evidence, while the test is running, identify **only** its generated test namespace/claim and record the corresponding PV's `spec.csi.volumeHandle` (Azure managed-disk resource ID). After the test removes the PV, use approved Azure API/CLI access to check that exact disk was deleted. For a recorded Azure disk ID, `az disk show --ids "$DISK_ID"` can check for its existence. Confirm a resource-not-found result, not just an authentication/authorization or other error. Do not delete unrelated disks.

After verifying removal of test resources, delete the class only if **you** created it in the preceding procedure; skip this step when an existing class was used:

```bash
kubectl --context TEST_CONTEXT delete storageclass azure-disk-smoke
```

Document AKS version, CSI driver and version, exact test image digest, PVC/filesystem capacities before/after, terminal result, and verified cleanup in the [acceptance evidence table](../../docs/live-csi-validation.md). Sanitize Azure subscription, resource-group, disk and cluster identifiers before public posting. Stop on any failure and investigate; do not claim Azure support until live evidence has actually passed. The larger-capacity and cooldown/deny checks in the generic acceptance procedure remain separate.

## Status

Manifest YAML syntax/field checks only; live AKS test pending. No Azure infrastructure is created by this repository example until an authorized operator runs it.
