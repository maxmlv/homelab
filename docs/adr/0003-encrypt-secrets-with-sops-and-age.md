# 3. Encrypt secrets with SOPS and age

- Status: proposed
- Date: 2026-10-20 (written up on 2026-12-23)

## Context

This repo is public and should contain everything needed to rebuild a cluster. That includes secrets, such as the
Talos cluster secrets and API tokens. Kubernetes `Secret` objects are only base64-encoded, so they can't be committed
as they are.

The Talos secrets are needed before a cluster exists, so the solution can't depend on a running cluster.

## Decision

Secrets are committed to this repo, encrypted with SOPS and age.

- Encrypted files are named `*.sops.yaml`. `.sops.yaml` decides which keys each path is encrypted to.
- In files under `kubernetes/`, only `data` and `stringData` are encrypted, so names and types stay readable in diffs.
- Flux decrypts them in the cluster with a private key stored in the `sops-age` secret.
- `talhelper` decrypts the Talos secrets on the workstation.
- gitleaks checks for plaintext secrets before each commit and again in CI.

[ADR 0005](0005-one-age-key-per-cluster.md) covers which key belongs to which cluster.

## Alternatives considered

- **Sealed Secrets.** The private key is created inside the cluster, so it can't protect Talos secrets, and a rebuild
  depends on having backed that key up.
- **External Secrets with a hosted store.** Keeps secrets out of git and makes rotation easier, but adds an outside
  dependency, and still needs a first credential in the cluster.
- **Vault in the cluster.** Powerful, but it needs its own storage, unsealing and backups, and isn't available during
  bootstrap.
- **SOPS with PGP.** Works the same way, but PGP keys are harder to manage than age's single-line keys.

## Consequences

- The repo and an age key are enough to restore every secret. Without a copy of the key, they are lost.
- Changes to secrets are versioned and reviewed like any other change.
- Encrypted files are public forever. If a key leaks, every secret it could open must be rotated, including those in
  git history.
- Encrypting a file is a manual step. gitleaks recognises many secret formats, but not all of them.
- Flux creates ordinary Kubernetes secrets, so anyone with admin access to the cluster can read them.
