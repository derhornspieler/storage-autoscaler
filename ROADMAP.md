# Project roadmap

This is a proposed, open roadmap; dates and priorities may change following community review.

## Alpha stabilization
- [x] Standalone CSI-agnostic reconciler with grow-only PVC patches
- [x] Capacity and inode thresholds, opt-in predictive policies and persistent cooldown
- [x] Unit tests, multi-architecture container workflow and generic quickstart
- [x] Publish [driver results](docs/compatibility.md) and [live recovery evidence](docs/live-recovery.md) for EKS and AKS on Kubernetes 1.37
- [ ] Extend the test matrix to other Kubernetes minor versions and drivers
- [x] Reject stale usage and capacity samples
- [ ] Duplicate-series and cluster identity safeguards; test forecast accuracy
- [ ] Harden metrics endpoint configuration, network policy and namespace-level authorization
- [ ] Validate policy bounds, quota and repeated failures; test restart and competing-policy recovery
- [ ] Release versioning, documented upgrades, rollback and failure recovery

## Community and supply chain
- [ ] Obtain additional independent maintainers, users and public feedback
- [ ] Review [dependency audit results](docs/dependency-audit.md), base image licenses, attribution and exceptions against CNCF IP policy
- [ ] Generate SBOM/provenance, verify vulnerability scanning, pin CI dependencies and sign releases
- [ ] Publish contributor and adopter evidence with consent
- [ ] Discuss overlap and potential collaboration with related PVC autoscalers and Kubernetes SIG Storage

## Foundation readiness
- [ ] Review name, ownership, contribution rights and applicable trademark policies
- [x] Prepare a [Sandbox application draft](docs/cncf-sandbox.md)
- [ ] Complete CNCF Sandbox application and review required commitments
- [ ] Submit only with maintainer authorization; acceptance and contribution agreement are separate steps
