# Alpha release and operator lifecycle

This project uses a v1alpha1 API. Treat pre-1.0 releases as early evaluation builds; compatibility may change. Do not deploy to production without a reviewed driver-specific acceptance result and workload recovery plan.

## Release candidate gate

A maintainer should select a single source commit and record:

- Go dependency audit, unit tests, vet, and multi-architecture image build results for that commit.
- Immutable image manifest digest, architecture-specific image information, SBOM, provenance, image vulnerability scan and upstream image license/notice review.
- Live acceptance evidence for each CSI driver and Kubernetes version claimed to be supported. Follow [live CSI validation](live-csi-validation.md); passing one driver does not validate another.
- CRD and policy compatibility review, including existing policy bounds, cooldown timestamps, and backup/restore behavior.
- Reviewed release notes with known limitations, install and rollback directions, and security reporting instructions.
- A version tag from the approved release commit (for example `v0.x.y-alpha.z`), with its published versioned image and digest verified. The repository workflow handles version tags; a successful main-branch build is not by itself a versioned release.

Publish only after the selected candidate passes these gates and maintainers approve. Do not use CNCF approval or certification wording unless actually granted.

## Evaluate a pinned candidate

Choose an isolated cluster and an approved, expandable CSI StorageClass. Use explicit context on every command.

```bash
git checkout RELEASE_COMMIT_OR_TAG
# Run in a disposable checkout; requires standalone kustomize.
kustomize edit set image ghcr.io/derhornspieler/storage-autoscaler=ghcr.io/derhornspieler/storage-autoscaler@sha256:RELEASE_DIGEST
kubectl --context TEST_CONTEXT apply -k .
kubectl --context TEST_CONTEXT -n storage-autoscaler rollout status deployment/storage-autoscaler --timeout=5m
kubectl --context TEST_CONTEXT -n storage-autoscaler get pod -l app.kubernetes.io/name=storage-autoscaler -o custom-columns=NAME:.metadata.name,IMAGE:.status.containerStatuses[*].imageID
```

Replace all placeholders with approved values. The source manifest references `latest`; the preceding Kustomize edit pins the rendered image before the first apply. Alternatively, place the same image override in a Kustomize overlay. In GitOps, record the matching commit and digest in desired state so the reconciler does not restore the mutable tag. Inspect the actual pod image ID; a platform-specific child digest can differ from a multi-architecture manifest digest.

## Upgrade

1. Back up policy objects, the CRD schema and installed manifests (including RBAC and deployment configuration), and record the active image digest. Take workload backups using your approved storage procedure. Protect the exports as operational data; avoid publishing cluster-specific details.
2. Review release notes and CRD differences, check driver limits and expansion events, and test the exact upgrade in a disposable environment.
3. Coordinate with GitOps or other controllers managing the autoscaler's Deployment. Suspend autoscaler reconciliation at the planned maintenance point (scale the Deployment to zero). This pauses **new** autoscaler requests; already-requested CSI expansions may continue.
4. Apply the reviewed candidate manifests with the new immutable digest. Confirm the CRD stays established, and existing policy objects remain readable.
5. Resume the Deployment, verify readiness, controller logs, policy status and relevant PVC events. Compare requested and observed capacity, cooldown annotations and expected metrics. Test an isolated policy before using the new release broadly.

## Rollback and incident recovery

- If a new release misbehaves, pause autoscaling by scaling the controller Deployment to zero (coordinate with GitOps). Review policy bounds, controller logs, PVC events, and CSI driver health.
- Restore the previous verified image digest and compatible manifests, then resume only after validating the CRD/schema compatibility for the older controller. Do not blindly replace or delete the CRD; deletion can remove all VolumeAutoscaler objects. Keep policy objects and cooldown annotations intact unless you have explicitly reviewed each required change.
- Rolling back software does **not** shrink a PVC, filesystem or underlying volume. Never request smaller PVC capacity as a rollback mechanism. Expansion already requested remains for Kubernetes and the CSI driver to complete. If a volume needs a smaller size, use a separate vendor-supported data migration and validated backup/recovery procedure.
- Do not change CSI-owned status, remove finalizers or restart workloads just to force an expansion to complete. Review the backend's documented recovery procedure. Offline expansion may require separately authorized downtime.

To pause or resume the controller explicitly:

```bash
kubectl --context APPROVED_CONTEXT -n storage-autoscaler scale deployment/storage-autoscaler --replicas=0
# After review and restoration of the intended image and manifests:
kubectl --context APPROVED_CONTEXT -n storage-autoscaler scale deployment/storage-autoscaler --replicas=1
kubectl --context APPROVED_CONTEXT -n storage-autoscaler rollout status deployment/storage-autoscaler --timeout=5m
```

## Removal

First pause reconciliation and confirm the effect on storage monitoring/alerting. Remove only operator-specific deployment, service, and RBAC resources after checking ownership. Leave PVCs, PVs and workload objects alone. Do not delete the CRD or namespace as a shortcut: remove policy definitions or the CRD only after explicit review, backups and approval.
