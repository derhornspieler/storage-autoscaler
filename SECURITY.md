# Security policy

This project is early-stage. Security fixes are developed on the main branch; no release support SLA is offered yet.

## Reporting
Please use GitHub's private vulnerability reporting option on the [Security page](https://github.com/derhornspieler/storage-autoscaler/security) when enabled. If unavailable, contact a maintainer via a confidential contact method on their public profile; a dedicated project security mailbox is pending. Do not post exploit details, credentials, tenant identifiers or sensitive logs publicly. Provide affected version, impact, minimal reproduction and mitigations.

Maintainers will acknowledge reports as availability permits, assess severity, coordinate a fix and disclosure with the reporter, and publish an advisory where appropriate.

## Deployment trust boundary
Only trusted administrators should manage VolumeAutoscaler policies. The current implementation permits a policy-defined Prometheus endpoint and cluster-wide PVC patch access. Restrict CR creation and modification with RBAC/admission policy; restrict egress to approved metrics and API endpoints, use a metrics endpoint scoped to the local cluster, and use an immutable image digest. Review quotas and storage budgets independently.

See [ROADMAP.md](ROADMAP.md) for planned security work. No security certification or external audit is claimed.
