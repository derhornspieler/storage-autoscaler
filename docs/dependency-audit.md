# Dependency and supply-chain evidence

The [Dependency audit workflow](../.github/workflows/audit.yml) runs on pull requests, updates to main, and weekly. It inventories Go source and test dependencies and checks their detected SPDX license identifiers against the [CNCF dependency allowlist](https://github.com/cncf/foundation/blob/main/policies-guidance/allowed-third-party-license-policy.md), and checks known reachable Go vulnerabilities using govulncheck. The report is available in the workflow's artifacts. A failed scan requires review and remediation; do not suppress findings merely to obtain a green result.

The license identifier check is preliminary evidence, not legal approval. Review upstream usage and modification conditions, ambiguous or multi-license dependencies, Go runtime, the image SBOM and base image, license notices and redistribution obligations, and any formal CNCF exceptions separately. Go source vulnerability analysis does not replace scanning the shipped container or monitoring advisories.

| Evidence | Status |
| --- | --- |
| Primary source license | Apache-2.0 |
| Go dependency inventory / allowlist check | Automated; inspect latest workflow |
| Go vulnerability scan | Automated; inspect latest workflow |
| Image SBOM and provenance | Requested by Buildx on image publication |
| Base image, attribution and exceptions review | Pending |
| Release signing and immutable image digest validation | Pending |

For current results see [GitHub Actions](https://github.com/derhornspieler/storage-autoscaler/actions).
