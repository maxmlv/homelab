# 2. Deploy with Flux

- Status: proposed
- Date: 2026-10-13 (written up on 2026-12-23)

## Context

Cluster state should come from git, so that every change has a history, can be reverted and can be repeated on another
cluster. Something has to apply what is in git and notice when a cluster differs from it.

The clusters are on private networks. A deployment system outside them would need network access and admin credentials
for each one.

## Decision

Each cluster runs Flux and pulls its own state from this repo.

- `kubernetes/clusters/<cluster>/` is a cluster's entry point. Shared definitions live in
  `kubernetes/infrastructure/` and `kubernetes/apps/base/`.
- State is applied in layers: `infra-controllers`, `infra-configs`, then `apps`. Each waits until the one before it is
  healthy, because custom resources can't be applied before the operator that defines them is installed.
- Flux reads the repo with a read-only deploy key.
- Flux manages Cilium too, after a first manual install during bootstrap.

## Alternatives considered

- **Push from CI** (`kubectl apply` or `helm upgrade` in GitHub Actions). Easy to start with, but GitHub would need
  cluster credentials and a route into the home network, and nothing corrects drift between runs.
- **Argo CD.** Also pull-based, with a strong web UI, but it is heavier for a single node, and decrypting SOPS files
  needs a plugin. Flux does that natively (see [ADR 0003](0003-encrypt-secrets-with-sops-and-age.md)).

## Consequences

- No inbound access is needed, and no cluster credentials are stored in GitHub.
- Manual changes to managed fields are overwritten. Fixes go through git.
- **Flux doesn't wait for CI.** A push to `main` is applied even if its checks fail. Preventing that needs pull
  requests with required checks.
- Pruning deletes from the cluster what disappears from git, so a mistake in the repo can remove running workloads
  (see [ADR 0004](0004-keep-cluster-entry-points-clean.md)).
- A change to a shared definition reaches every cluster at about the same time.
- Flux has no built-in web UI. Status comes from the `flux` CLI.
