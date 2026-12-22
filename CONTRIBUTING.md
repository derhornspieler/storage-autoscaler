# Contributing

Welcome! Contributions from any organization, platform or background are encouraged.

1. Discuss a nontrivial change in a GitHub issue before implementing it.
2. Fork the repository and create a focused branch.
3. Follow Go conventions, preserve the vendor-neutral CSI boundary, add tests, and update examples and documentation.
4. Run `gofmt`, `go mod verify`, `go vet ./...`, and `go test ./...`. Verify changed manifests in a disposable test cluster when appropriate.
5. Commit with a clear message and your own Developer Certificate of Origin sign-off (`git commit -s`), affirming your right to submit the contribution under Apache-2.0. See https://developercertificate.org.
6. Open a pull request with motivation, tests and known limitations. Do not include secrets, internal configurations or proprietary code.

Changes should be reviewable, backward-compatible where reasonable and documented. Prefer a general capability over a vendor-specific implementation. Security reports must not be filed as public bugs; use [SECURITY.md](SECURITY.md). All participation is subject to [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
