# CNCF Sandbox application draft

Working notes for the [Sandbox form](https://github.com/cncf/sandbox/blob/main/.github/ISSUE_TEMPLATE/application.yml) and [review process](https://github.com/cncf/sandbox#readme), reviewed on 2026-12-22. The project is independent. This draft records no submission, acceptance, legal agreement or transfer.

## Project summary

Storage Autoscaler grows Kubernetes PersistentVolumeClaims when filesystem metrics meet a policy's expansion criteria.

## Project description

Stateful workloads can run out of disk space even when their CPU and memory usage appear healthy. Adding application replicas does little to help a database whose existing volume is nearly full. Storage Autoscaler lets an administrator define capacity and inode thresholds, a growth increment, a maximum size and a cooldown for a claim or group of claims.

The controller reads kubelet filesystem metrics through a Prometheus-compatible API. It checks the StorageClass, policy limits and resize state before requesting more storage through the Kubernetes API. The CSI driver and kubelet perform the expansion. Administrators can also enable forecasting. The controller never shrinks a volume. Its status and events help operators distinguish a requested expansion from one that has reached the mounted filesystem.

## Scope and community

This is reusable controller software with an alpha API. The application would cover one repository. No other repositories or personal accounts are proposed for transfer.

- [Repository and website](https://github.com/derhornspieler/storage-autoscaler)
- [Roadmap](https://github.com/derhornspieler/storage-autoscaler/blob/main/ROADMAP.md)
- [Contributing guide](https://github.com/derhornspieler/storage-autoscaler/blob/main/CONTRIBUTING.md)
- [Code of conduct](https://github.com/derhornspieler/storage-autoscaler/blob/main/CODE_OF_CONDUCT.md)
- [Maintainer roster](https://github.com/derhornspieler/storage-autoscaler/blob/main/MAINTAINERS.md)
- [Security policy](https://github.com/derhornspieler/storage-autoscaler/blob/main/SECURITY.md)
- [Governance](https://github.com/derhornspieler/storage-autoscaler/blob/main/GOVERNANCE.md)
- [Adopter reporting](https://github.com/derhornspieler/storage-autoscaler/blob/main/ADOPTERS.md)

The project implements a controller and defines no external standard. One maintainer currently participates in a personal capacity. No employer endorsement or independent production adoption is claimed. Confirm the employer affiliation requested by CNCF separately from project sponsorship.

**Roadmap context.** The next priorities are safer metrics endpoint configuration, tests across Kubernetes minor versions and independent reports from more CSI drivers. Community review of policy conflicts and recovery behavior would help define a stable API.

**Product and service dependencies.** This is an independent project. No commercial product, hosted control plane or paid subscription is required to run the controller. A Kubernetes cluster, an expandable CSI StorageClass and a Prometheus-compatible metrics endpoint are required. Optional managed-cluster validation incurs usage charges. No recurring managed lab is required. Confirm service costs and product separation before filing.

## Why CNCF

A storage policy crosses boundaries between cluster administrators, CSI maintainers, application operators and monitoring teams. CNCF could help bring those groups together to review what happens when a resize stalls, two policies select the same claim, or a driver needs an offline operation. We would seek feedback on the API and invite additional maintainers to reproduce driver tests and publish limitations.

## Landscape benefit and overlap

Storage Autoscaler fits in cloud native storage. A namespaced policy selects claims, a reconciliation loop evaluates observed state, and Kubernetes records desired capacity. The project combines policy selection, optional prediction, a persistent cooldown and bounded expansion. A shared [validation procedure](live-csi-validation.md) lets contributors compare the same workload across drivers.

Kubernetes already handles PVC expansion, and Prometheus supplies the metrics. This controller decides when to ask for growth. Kubernetes workload autoscalers address replica counts or compute resources. Coordination is needed if another controller owns claim sizing.

Two projects directly overlap with this work. [TopoLVM pvc-autoresizer](https://github.com/topolvm/pvc-autoresizer) also uses filesystem metrics to resize claims. [Kubernetes Volume Autoscaler](https://github.com/DevOps-Nirvana/Kubernetes-Volume-Autoscaler) also addresses space and inode pressure. Potential collaboration includes shared tests for stale metrics, failure recovery and rate limits. Avoid running multiple resizers against the same claim.

## Technical evidence

- [Architecture](architecture.md) and [release gates](release-lifecycle.md) describe the controller boundary and operating assumptions.
- [Live recovery](live-recovery.md) covers upgrade, rollback, leader replacement and a failed CSI expansion Secret lookup on EKS and AKS. The fault occurred before a driver RPC.
- [PostgreSQL measurements](validation/2026-12-22-pgbench.csv) record growth from 2 to 3 to 4 GiB on both providers across separate runs. The labs were disposable. Neither a long soak nor disconnected end-to-end expansion was demonstrated.
- [Dependency audit](dependency-audit.md) and the [successful audit on 63bbccc](https://github.com/derhornspieler/storage-autoscaler/actions/runs/51167445410) provide preliminary license and vulnerability evidence.

## Before submitting

- [ ] Confirm ownership and rights to contribute all source, including prior work, and identify any employer approvals. Confirm the maintainer roster reflects the affiliation requested by the form.
- [ ] Check the project name against the [Linux Foundation trademark policy](https://www.linuxfoundation.org/legal/trademark-usage). The name uses neither the kube nor k8s prefix. Name clearance remains open.
- [ ] Review the [Apache-2.0 license](../LICENSE), dependency inventory, Go runtime, base image, notices and any exceptions under the [CNCF policy](https://github.com/cncf/foundation/blob/main/policies-guidance/allowed-third-party-license-policy.md). Answer both license questions after review.
- [ ] Verify any [Landscape](https://landscape.cncf.io/) or [LFX Insights](https://insights.linuxfoundation.org/) listing against the repository URL. Neither listing was confirmed in this review.
- [ ] Check that a confidential reporting channel works. Include public domain review records or CNCF contacts only if independently confirmed.
- [ ] Obtain express maintainer approval for the IP policy, donation of project trademarks and accounts, and submission. Supply approved public contact and signatory details directly in the form. Keep private contact details out of this file.
