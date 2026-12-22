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

## Kubernetes dependency updates

Run `bash hack/check-kubernetes-modules.sh` with Go and jq installed. It compares the selected Kubernetes modules with the client-go minor version declared by the selected controller-runtime. Patch updates on that line are allowed. Always run the full tests and audit as well.

[PR #21](https://github.com/derhornspieler/storage-autoscaler/pull/21) mixed controller-runtime 0.25.3 with Kubernetes libraries 0.38.0. The [test build](https://github.com/derhornspieler/storage-autoscaler/actions/runs/51155292628) failed in the fake client's type converter because structured-merge-diff v6 and v7 are different Go types. Updating Go alone cannot resolve that mismatch.

For 0.38, select a released runtime from the [upstream compatibility table](https://github.com/kubernetes-sigs/controller-runtime#compatibility), align the Go version in go.mod, image builder and workflows, then update the Kubernetes modules together. Run go mod tidy, inspect the resulting module graph, run tests and verify the container build before merging. Do not remove the fake-client tests to get a passing build.
