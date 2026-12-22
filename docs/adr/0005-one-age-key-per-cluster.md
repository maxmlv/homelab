# 5. Use one age key per cluster

- Status: proposed
- Date: 2026-12-22

## Context

Secrets in this public repo are encrypted with SOPS and age. Until now, one age key was meant to serve every cluster.
Its private half has to be on each workstation that runs `talhelper genconfig`, and in each cluster as the
`sops-age` secret that Flux decrypts with.

This showed two problems when the laptop cluster was built:

- **Blast radius.** Anyone who gets the shared key, from any workstation or cluster, can decrypt the secrets of all
  clusters. Separate Talos secrets per cluster don't help, because the same key opens all of them.
- **Late failure.** The shared private key was not on the laptop. Encrypting only needs the public key, so it
  succeeded, and the problem only appeared when `talhelper genconfig` tried to decrypt.

## Decision

Each cluster gets its own age key.

- `.sops.yaml` has one rule per cluster under `talos/<cluster>/`. Specific rules come before general ones, because
  SOPS uses the first rule that matches.
- The `sops-age` secret in a cluster holds only that cluster's private key.
- Secrets under `kubernetes/` that several clusters read are encrypted to the key of each of those clusters. Secrets
  for a single cluster are encrypted to that cluster's key only.
- Every private key is backed up before anything is encrypted with it.

The test cluster keeps the original key. The laptop has a new one.

## Alternatives considered

- **One shared key.** Only one key to back up and rotate, but a leak anywhere exposes every cluster.
- **One key per cluster, plus an admin key on every file.** Gives a second way to recover, but the admin key opens
  everything, so it has the same blast radius as a shared key. Worth revisiting if managing the keys becomes a burden.

## Consequences

- A leaked cluster key exposes only what that cluster can read.
- There are more keys to back up. Losing one makes that cluster's encrypted files unreadable.
- A workstation needs the private key of each cluster it manages. `keys.txt` can hold several.
- After a recipient changes in `.sops.yaml`, existing files must be updated with `sops updatekeys <file>`, which needs
  a private key that can already open them.
- Removing a recipient does not protect old versions in git history. If a key leaks, the secrets themselves must be
  rotated.

## Follow-ups

- The `kubernetes/` rule in `.sops.yaml` still lists only the original key. Add the laptop's key before committing the
  first secret that the laptop cluster must read.
- `talos/.*` is still a general rule using the original key. Narrow it to `talos/test/`, so that a new cluster without
  its own rule fails to encrypt instead of silently using the test key.
