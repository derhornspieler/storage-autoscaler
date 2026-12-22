#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

runtime=sigs.k8s.io/controller-runtime
modules=(k8s.io/api k8s.io/apimachinery k8s.io/client-go k8s.io/apiextensions-apiserver)
runtime_mod=$(go mod download -json "$runtime" | jq -er '.GoMod')
expected=$(awk '$1=="k8s.io/client-go" {split($2,v,"[.]"); print v[1] "." v[2]}' "$runtime_mod")
[[ $expected =~ ^v[0-9]+[.][0-9]+$ ]] || { echo "Missing controller-runtime client-go version" >&2; exit 1; }
selected=$(go list -mod=readonly -m -f '{{.Path}} {{.Version}}' "${modules[@]}")
failed=0
while read -r module version; do
  if [[ $version != "$expected".* ]]; then
    echo "$module $version conflicts with controller-runtime's $expected.x Kubernetes dependency line" >&2
    failed=1
  fi
done <<< "$selected"
exit "$failed"
