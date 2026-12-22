# Storage Autoscaler

A vendor-neutral Kubernetes controller for policy-driven and predictive growth of persistent volume capacity, licensed under Apache-2.0. It queries filesystem usage from a Prometheus-compatible endpoint and requests storage expansion via the Kubernetes PVC API. CSI drivers remain responsible for volume and filesystem expansion.

**Status:** early-stage independent open-source project; alpha API. Not a CNCF member project or certified integration.

[Live CSI results and measurements](docs/live-csi-validation.md#cross-provider-results) · [Driver compatibility](docs/compatibility.md)

## Features

- Capacity and inode utilization thresholds; optional time-series forecasting
- Per-claim or label-selector policies, minimum growth, maximum capacity and cooldowns
- Resize-in-progress protection, persistent cooldown annotation and optimistic locking
- Grow-only expansion; no cloud credentials, cloud SDK, workload restart, or mutation of CSI-owned status
- Multi-architecture container builds (linux/amd64 and linux/arm64)

## Getting started

Prerequisites: a Kubernetes cluster, a CSI driver with volume expansion and usable kubelet volume statistics, an expandable StorageClass, and a reachable Prometheus-compatible endpoint. Ensure the metrics endpoint is scoped to the local cluster.

```sh
git clone https://github.com/derhornspieler/storage-autoscaler.git
cd storage-autoscaler
kubectl apply -k .
kubectl get pods -n storage-autoscaler
```

The default deployment references `ghcr.io/derhornspieler/storage-autoscaler:latest`. Verify the image is published and accessible before deployment; use an immutable tested digest for production.

Create an expansion policy in the same namespace as an existing filesystem PVC. See [example policy](examples/volumeautoscaler.yaml); edit the target, capacity cap, and metrics endpoint before applying it. Only trusted cluster administrators should create policies: the operator can patch PVCs across namespaces and a policy's metrics endpoint controls outbound requests.

## Metric freshness

Use a Prometheus scrape interval well below 120 seconds. The controller filters older samples before aggregating usage, capacity, inode and forecast data. Missing current usage or capacity blocks expansion. The lab uses a 15-second interval. Review scrape and ingestion delays before upgrading. See [resilience checks](docs/resilience-validation.md).

## Portability

The core controller does not depend on a specific distribution, storage vendor, public cloud, or workload operator. Compatibility depends on CSI capabilities, metrics availability, backend limits and filesystem support. Provider-specific examples are optional and do not change the controller implementation. See [compatibility](docs/compatibility.md).

For GitOps, do not continuously reconcile a live PVC's requested capacity to a fixed value; configure narrowly scoped drift exclusions. Coordinate operator-owned PVC sizing with the owning workload operator. Offline expansion requires approved maintenance; this controller does not restart workloads or override CSI conditions.

## Development and community

```sh
go mod verify
go test ./...
docker build -t storage-autoscaler:dev .
```

- [Contributing](CONTRIBUTING.md)
- [Maintainers](MAINTAINERS.md)
- [Governance](GOVERNANCE.md)
- [Code of conduct](CODE_OF_CONDUCT.md)
- [Security policy](SECURITY.md)
- [Roadmap](ROADMAP.md)
- [Adopters](ADOPTERS.md)
- [CNCF Sandbox application draft](docs/cncf-sandbox.md)
- [Architecture](docs/architecture.md)
- [Alpha release and operator lifecycle](docs/release-lifecycle.md)

## License

Licensed under [Apache-2.0](LICENSE); original copyright notices are preserved.
