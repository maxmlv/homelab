# Homelab: Talos + Flux GitOps

GitOps-managed Kubernetes homelab on Talos Linux, deployed with Flux. Public repo (portfolio piece). Everything the clusters run is declared here; secrets are SOPS-encrypted.

## Clusters

| Cluster | Where | Node IP | Talos config | Flux entry point |
|---|---|---|---|---|
| `homelab` | The real server, a bare-metal PC with an NVIDIA graphics card | 192.168.0.10, API VIP 192.168.0.20 | `talos/home/` | `kubernetes/clusters/home/` |
| `homelab-test` (switched off since 2026-12-28) | Hyper-V VM on the home PC | 192.168.0.11 | `talos/test/` | `kubernetes/clusters/test/` |
| `homelab-laptop` (switched off since 2026-12-27) | libvirt/KVM VM on the laptop (network `homelab`, 10.10.10.0/24) | 10.10.10.11 | `talos/laptop/` | `kubernetes/clusters/laptop/` |

Each cluster has its own `talconfig.yaml` and its own `talsecret.sops.yaml`. Clusters never share Talos secrets. Each cluster has its own age key (see `docs/adr/0005-one-age-key-per-cluster.md`); in `.sops.yaml`, specific rules go before general ones because the first match wins. All clusters share the platform definitions under `kubernetes/infrastructure/`, so a change there reaches every cluster.

Never run two clusters at the same time: they use the same DNS names.

The home network blocks DNS servers other than the router and public resolvers, so use public resolvers such as 1.1.1.1.

## Stack and versions

- Talos v1.14.4, Kubernetes 1.37.1, single node, control plane schedulable
- Cilium 1.20.6 as CNI with kube-proxy replacement (Talos KubePrism at `localhost:7445`), Hubble on. Managed by a Flux HelmRelease; values in `kubernetes/infrastructure/controllers/cilium/values.yaml` via a configMapGenerator with label `reconcile.fluxcd.io/watch: Enabled`
- Flux 2.9.6, bootstrapped with a read-only deploy key (`--token-auth=false`)
- App settings are on `local-path` volumes and backed up to R2 with VolSync, Postgres with barman. The media disk is mounted at
  `/var/mnt/data` and isn't backed up
- CLI versions are pinned in `mise.toml`. Use those versions; don't install tools another way.

## Repo layout

```
talos/<cluster>/                     talconfig.yaml + talsecret.sops.yaml (clusterconfig/ is generated and gitignored)
kubernetes/clusters/<cluster>/       Flux entry point: flux-system/ + layer Kustomizations ONLY
kubernetes/infrastructure/controllers/  operators and CRDs (Cilium, …)
kubernetes/infrastructure/configs/      objects that use those CRDs (IP pools, issuers, gateways, secrets)
kubernetes/apps/base/<app>/          shared app definitions
kubernetes/apps/<cluster>/           which apps a cluster runs
docs/adr/                            architecture decision records
docs/runbooks/                       bootstrap / recovery procedures
```

Flux layers per cluster: `infra-controllers` → `infra-configs` → `apps`, chained with `dependsOn` and `wait: true`. The test and home
clusters have a fourth layer, `media`, from the private `homelab-media` repo. Its apps are documented there, not here.
`infra-configs`, `apps` and `media` have SOPS `decryption` (secret `sops-age` in `flux-system`).

## Hard rules

- **Never put a `kustomization.yaml` in `kubernetes/clusters/<cluster>/`.** It overrides Flux's auto-discovery; an empty one made Flux prune everything, including itself (see `docs/adr/0004-keep-cluster-entry-points-clean.md`).
- **Never read, print or decrypt secrets.** Don't run `sops -d`, `talhelper gensecret`, or read `talos/*/clusterconfig/`, kubeconfig, talosconfig or the age key. Encrypted `*.sops.yaml` files are fine to read.
- New secret files go in a path matched by `.sops.yaml` and are encrypted with `sops -e -i` before they are staged.
- Generated files (`clusterconfig/`, Flux's `flux-system/gotk-*.yaml`) are never edited by hand.
- Changes to the live clusters go through git. Imperative commands (`kubectl apply/delete/patch`, `helm install`) are for bootstrap and recovery only.
- Check a commit's file list before committing. A file in the wrong folder caused the 2026-10-21 incident.

## Conventions

- YAML: `.yaml` extension, starts with `---`, 2-space indentation, LF line endings (enforced by `.gitattributes`), lines ≤ 120 chars (`.yamllint`)
- Conventional Commits: `feat:`, `fix:`, `docs:`, `chore:`, `ci:`, `refactor:`. Message completes "If applied, this commit will…"
- Pin versions everywhere (charts, images, tools, actions). Renovate will bump them.
- Every workload gets resource requests/limits.

## Commands

```bash
mise install                                   # pinned CLI tools
pre-commit install && pre-commit run --all-files   # gitleaks, yamllint, whitespace
cd talos/<cluster> && talhelper genconfig      # regenerate Talos machine configs
flux get kustomizations                        # layer status
flux get helmreleases -A
flux reconcile kustomization flux-system --with-source
cilium status
bash scripts/validate.sh                       # builds and checks all manifests, the same as CI
```

Debugging Flux: walk the chain Kustomization → HelmRelease → HelmChart → HelmRepository until the first object with a real error.

## CI

`.github/workflows/lint.yaml`: pre-commit (minus gitleaks), `scripts/validate.sh`, and a full-history gitleaks scan that runs even if
the other steps fail.
