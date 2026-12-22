# CNCF Sandbox application preparation — draft, not submitted

## Project summary
A vendor-neutral Kubernetes operator for policy-driven, predictive persistent volume capacity expansion.

## Project description
Storage Autoscaler is a reusable Apache-2.0 Kubernetes controller for reducing capacity exhaustion in stateful applications. It observes filesystem-based persistent volume usage from Prometheus-compatible metrics and requests PVC growth through native Kubernetes APIs. The CSI implementation owns the physical volume and filesystem expansion. Namespaced policies specify byte and inode thresholds, bounded growth, minimum increments and cooldowns. Optional forecasting estimates whether recorded growth may exceed a threshold. The controller avoids direct provider APIs, does not require cloud credentials, and does not delete pods or override CSI-owned status. It is intended for any environment satisfying CSI expansion and metric prerequisites. Unit tests cover simulated PVC safety and sizing logic; a positive AWS EBS CSI online-expansion smoke test passed on December 22, 2026. Additional acceptance scenarios, a live retest of a scoped RBAC fix and validation of other CSI drivers remain pending. See [live CSI evidence](live-csi-validation.md). The project is early-stage and seeks vendor-neutral technical and community feedback.

## Application links
- Repository and website: https://github.com/derhornspieler/storage-autoscaler
- Organization: N/A (personal repository; scope limited to this project)
- Roadmap: https://github.com/derhornspieler/storage-autoscaler/blob/main/ROADMAP.md
- Contributing: https://github.com/derhornspieler/storage-autoscaler/blob/main/CONTRIBUTING.md
- Conduct: https://github.com/derhornspieler/storage-autoscaler/blob/main/CODE_OF_CONDUCT.md
- Maintainers: https://github.com/derhornspieler/storage-autoscaler/blob/main/MAINTAINERS.md
- Security: https://github.com/derhornspieler/storage-autoscaler/blob/main/SECURITY.md
- No publicly verified adopters at this time.
- Standard/specification: N/A; uses existing Kubernetes and CSI interfaces.
- Paid services: none required to run the controller; users may choose their own infrastructure/registry and metrics service.

## CNCF fit and related work
The software extends Kubernetes storage operations with Prometheus-compatible observability and declarative policy. It requires no provider-specific integration. Related projects include [TopoLVM pvc-autoresizer](https://github.com/topolvm/pvc-autoresizer) and [Gardener pvc-autoscaler](https://github.com/gardener/pvc-autoscaler). They already implement automatic PVC expansion; do not claim uniqueness based on threshold or inode monitoring. Evaluate whether predictive, policy-per-resource workflows and coordination safeguards merit standalone work or are better contributed upstream. Seek feedback from Kubernetes SIG Storage and the relevant CNCF technical advisory group.

## Before submitting
- Confirm ownership, independent contribution rights, maintainer affiliation and signatory details.
- Confirm public contact email(s), Landscape and LFX Insights listing status, dependency license compliance and any license exceptions. See [dependency audit](dependency-audit.md) for preliminary automated evidence.
- Repository created February 2026; verify sustained development activity and the current application eligibility criteria. Review name and trademark policies, governance and required contribution agreement commitments. Individual signatory must approve agreements; no agreement has been accepted.
- Complete security contact, application form and technical review preparation, and obtain explicit approval before posting an application.
- Do not claim CNCF membership or use CNCF project branding unless admitted and onboarding is complete.

Official process: https://github.com/cncf/sandbox and https://github.com/cncf/sandbox/blob/main/.github/ISSUE_TEMPLATE/application.yml.
