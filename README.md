# Homelab

My home server, run like a small production platform: Kubernetes on Talos Linux, deployed with Flux from this repo.
A change goes live by pushing it here. Secrets are in the repo too, encrypted with SOPS.

## What runs here

| Part | Tool |
|---|---|
| Operating system | Talos Linux, with Secure Boot and disk encryption |
| Deployment | Flux |
| Network | Cilium: gateway, load balancing and network policies for every app |
| Certificates and DNS | cert-manager with Let's Encrypt, external-dns with Cloudflare |
| Sign-in | Pocket ID with passkeys |
| Remote access | Tailscale. Nothing is open to the internet |
| Database | PostgreSQL with CloudNativePG |
| Backups | Database and app settings every day to Cloudflare R2, encrypted app settings with VolSync |
| Monitoring | VictoriaMetrics, VictoriaLogs, Grafana and Gatus, with alerts to Telegram |
| Apps | Jellyfin with video conversion on an NVIDIA graphics card, AdGuard Home, Homepage |

## Where to look

| Folder | What is in it |
|---|---|
| [`talos/`](talos/) | Settings of each machine |
| [`kubernetes/clusters/`](kubernetes/clusters/) | Where Flux starts on each cluster |
| [`kubernetes/infrastructure/`](kubernetes/infrastructure/) | The platform: network, certificates, database, monitoring |
| [`kubernetes/apps/`](kubernetes/apps/) | The apps |
| [`docs/adr/`](docs/adr/) | Why things are built this way |
| [`docs/runbooks/`](docs/runbooks/) | How to build a cluster, handle alerts and recover |

Every push is checked by GitHub Actions: YAML style, Kubernetes schemas and a scan for leaked secrets. Renovate keeps
the versions up to date.
