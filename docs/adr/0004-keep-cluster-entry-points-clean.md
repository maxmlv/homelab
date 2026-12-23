# 4. Keep cluster entry points free of kustomization.yaml

- Status: proposed
- Date: 2026-10-21 (written up on 2026-12-23)

## Context

Flux's root Kustomization points at `kubernetes/clusters/<cluster>/`. If that folder has no `kustomization.yaml`, Flux
generates one that includes every manifest it finds there. If the file exists, Flux uses it as it is.

On 2026-10-21, commit `91de264` added the layered setup to the test cluster. It included this file, meant for
`kubernetes/apps/test/` but saved in `kubernetes/clusters/test/`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: []
```

It was valid, so nothing rejected it. For Flux, it meant that the cluster should contain nothing. The root
Kustomization has `prune: true`, so Flux deleted everything it managed, including itself. Commit `923ea5f` moved the
file to the right folder, but by then Flux was no longer there to apply the fix.

## Decision

`kubernetes/clusters/<cluster>/` never contains a `kustomization.yaml`. It holds only:

- `flux-system/`, which `flux bootstrap` generates and which has its own `kustomization.yaml`
- the Flux Kustomizations that define the layers

Everything else belongs under `kubernetes/infrastructure/` or `kubernetes/apps/`. `scripts/validate.sh` fails if the
file exists, both locally and in CI.

## Alternatives considered

- **A `kustomization.yaml` that lists every file.** Explicit, but a forgotten entry removes that layer from the
  cluster, which is the same failure on a smaller scale.
- **`prune: false` on the root Kustomization.** Would have prevented the deletion, but objects removed from git would
  then stay in the cluster unnoticed.

## Consequences

- Any manifest added to the folder is applied without being listed, so only layer definitions may go there.
- CI reports the mistake but doesn't stop Flux from applying it (see [ADR 0002](0002-deploy-with-flux.md)). Running
  `scripts/validate.sh` before pushing is what prevents it.
- The check covers only this mistake. Other changes can still prune too much, so a commit's file list is reviewed
  before committing.
- Recovery is described in [recover-cluster.md](../runbooks/recover-cluster.md), section 2.
