# CSI-agnostic Storage Autoscaler

A Kubernetes controller that monitors filesystem-backed PVCs with Prometheus and requests capacity increases through the Kubernetes API. No AWS SDK, cloud credentials, direct storage API calls, pod deletion, or PVC status mutation. CSI owns the actual resize and filesystem expansion.

## Build and deploy

Run `go test ./...` with Go 1.25.7+ and `docker build -t storage-autoscaler:dev .`. GitHub Actions tests and builds linux/amd64 and linux/arm64 images; on main and tags it publishes to GHCR. Make the package public separately if anonymous pulls are desired. Use a tested immutable tag or digest for production. The default deployment expects the latest published image.

```sh
kubectl apply -k .
kubectl get pods -n storage-autoscaler
```

Prometheus must scrape kubelet volume stats and be reachable by the operator. Set spec.prometheusURL per policy if necessary. Only trusted cluster administrators should be allowed to create VolumeAutoscaler resources because the Prometheus URL controls outbound queries and the operator can patch PVCs across namespaces.

## Compatibility

Any CSI-backed filesystem PVC with a StorageClass that permits expansion and usable kubelet metrics is eligible. EBS (gp3/io2), Azure Disk, Longhorn, vSphere and Ceph RBD are candidates, not certified integrations. Raw block, unbound and non-expandable volumes are rejected. CSI implementations that require offline expansion need an operator-approved maintenance workflow; this controller deliberately does not restart pods or clear CSI-owned conditions.

For EKS, install and configure the EBS CSI driver with its own IAM permissions; the autoscaler needs only Kubernetes RBAC. See examples/eks for a gp3 StorageClass and conservative policy; adjust names and namespaces. The standard EKS driver uses ebs.csi.aws.com; EKS Auto Mode has a distinct provisioner. EBS has modification limits and asynchronous operations: the example requests a six-hour cooldown, but no Kubernetes-only controller can guarantee the provider's rolling quota or confirm backend optimization completion. Monitor driver events and ensure adequate headroom.

## Policy and safety

Target exactly one PVC name or a nonempty label selector in the policy namespace. Set maxSize, thresholdPercent and increasePercent; optionally set minimum growth, polling and cooldown. Optional forecastSeconds (0 disables it) uses Prometheus predict_linear over six hours of used-byte history; validate forecasting with representative workloads before enabling. Inode thresholds are independent of byte usage. Missing required metrics prevent expansion. PVC requests ahead of reported capacity, active resize conditions, and active allocated-resource statuses block new requests. A PVC annotation and optimistic locking protect cooldown across restarts and competing policies. Expansion is grow-only.

GitOps: do not manage live PVC requested capacity from a fixed desired-state source. For Argo CD, use a narrowly scoped ignoreDifferences rule for /spec/resources/requests/storage on selected PVCs plus RespectIgnoreDifferences=true. For operator-owned claims, coordinate resizing through the owner; this standalone controller does not automatically patch CNPG or other workload controllers. Test application-specific behavior first.

## License

Controller source retains its original Apache-2.0 notices. See [LICENSE](LICENSE).
