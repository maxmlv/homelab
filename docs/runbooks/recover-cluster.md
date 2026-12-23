# Recover a cluster

What to do when a cluster is broken. For a build from nothing, see [bootstrap-cluster.md](bootstrap-cluster.md).
Examples use the laptop cluster. For another cluster, replace the names, IPs and paths.

- Status: draft, procedures not yet rehearsed. The rebuild drill in Phase 1 will test section 5.

## Before you touch anything

```bash
kubectl config current-context      # must be the broken cluster
git log --oneline -5                # what changed last?
```

Find the first broken layer. Each one needs the layer above it in this table.

| Check | If it fails |
|---|---|
| `virsh -c qemu:///system list` | Start the VM: `virsh -c qemu:///system start talos-laptop` |
| `talosctl -n 10.10.10.11 -e 10.10.10.11 health` | Section 4 or 5 |
| `kubectl get nodes` | `NotReady` usually means Cilium: section 3 |
| `cilium status` | Section 3 |
| `flux get kustomizations` | Controllers running: section 1. Flux missing: section 2 |

## 1. A bad change reached the cluster

Fix it in git. A manual `kubectl` fix to a managed object is overwritten at the next reconcile.

```bash
git revert <commit>
git push
flux reconcile kustomization flux-system --with-source
flux get kustomizations
```

If Flux is doing damage right now, stop it first:

```bash
flux suspend kustomization --all
```

After the fix is pushed, resume the root before the layers, so that they get their corrected definitions first:

```bash
flux resume kustomization flux-system
flux resume kustomization --all
```

To find the real error, follow the chain Kustomization → HelmRelease → HelmChart → HelmRepository:

```bash
flux get all -A --status-selector ready=false
flux events
```

## 2. Flux removed itself

This happened on 2026-10-21. An empty `kustomization.yaml` in the cluster's entry point replaced Flux's
auto-discovery, so Flux saw no objects in git and pruned everything it managed.

1. Fix the cause in git and push. Otherwise Flux prunes itself again.

   ```bash
   ls kubernetes/clusters/laptop/      # no kustomization.yaml here
   bash scripts/validate.sh
   ```

2. See what is left:

   ```bash
   kubectl get namespace flux-system
   kubectl get pods -A
   cilium status
   ```

3. If Cilium is gone, reinstall it first (section 3). Flux's pods can't start without a pod network.
4. If `flux-system` is stuck in `Terminating`, its objects are waiting for controllers that no longer exist. This
   clears the finalizers and removes what is left of Flux. It does not delete the workloads Flux deployed:

   ```bash
   flux uninstall
   ```

5. Repeat steps 7 to 9 of [bootstrap-cluster.md](bootstrap-cluster.md). The `sops-age` secret was in `flux-system`,
   so it must be created again.
6. Bootstrap commits to the repo. Pull, and check that it kept any patches in `flux-system/kustomization.yaml`:

   ```bash
   git pull
   git log -3 --stat
   ```

## 3. Cilium is missing or broken

Flux can't repair Cilium when its own pods have no network, so this is one of the few manual fixes.

If a git change caused it, revert and push that first. The local files are then the good version:

```bash
helm history cilium -n kube-system
helm upgrade --install cilium cilium --repo https://helm.cilium.io/ \
  --version 1.20.3 --namespace kube-system \
  -f kubernetes/infrastructure/controllers/cilium/values.yaml
cilium status --wait
kubectl get nodes
flux reconcile helmrelease cilium -n kube-system
```

The version must match the HelmRelease in `kubernetes/infrastructure/controllers/cilium/helmrelease.yaml`.

## 4. etcd is damaged, but the node still boots

This needs an earlier snapshot. Nothing takes them automatically yet. To take one:

```bash
umask 077
talosctl -n 10.10.10.11 -e 10.10.10.11 etcd snapshot ~/etcd-laptop-$(date +%F).db
```

A snapshot contains every Kubernetes secret in readable form. Never put it in this repo.

To restore, wipe only etcd's partition, then bootstrap from the snapshot. **This deletes the current cluster state:**

```bash
talosctl -n 10.10.10.11 -e 10.10.10.11 reset \
  --graceful=false --reboot --system-labels-to-wipe=EPHEMERAL
talosctl -n 10.10.10.11 -e 10.10.10.11 service etcd      # wait for Preparing
talosctl -n 10.10.10.11 -e 10.10.10.11 bootstrap --recover-from=<snapshot>.db
```

`EPHEMERAL` also holds pod data and logs, so anything stored on the node's `/var` is lost.

Without a snapshot, rebuild instead. Git has everything except application data.

## 5. The node is lost: rebuild

You need this repo and the cluster's age key. Data in persistent volumes is **not** in git and needs its own backup.

1. Check that the key can open the Talos secrets **before** deleting anything. This must finish without errors:

   ```bash
   (cd talos/laptop && talhelper genconfig)
   ```

2. Delete the old VM and both its disks, including all app data. **This can't be undone:**

   ```bash
   virsh -c qemu:///system shutdown talos-laptop      # wait until it is shut off
   virsh -c qemu:///system undefine talos-laptop --storage vda,vdb
   ```

   Don't use `--remove-all-storage`. It may delete the Talos ISO too.

3. Follow [bootstrap-cluster.md](bootstrap-cluster.md) from step 1, using the "rebuilding" path. Don't run
   `talhelper gensecret`: with the existing secrets, the current `talosconfig` stays valid.

## 6. An age key is lost

Try these in order:

1. The password manager, then the offline copy.
2. The running cluster. Its `sops-age` secret holds the same private key. Write it to a file, not to the terminal:

   ```bash
   umask 077
   kubectl -n flux-system get secret sops-age \
     -o jsonpath='{.data.age\.agekey}' | base64 -d > ~/recovered.agekey
   age-keygen -y ~/recovered.agekey      # must match the recipient in .sops.yaml
   ```

   Add it to `~/.config/sops/age/keys.txt`, back it up, then delete the file.

3. If no copy exists, the files encrypted only to that key can't be read. Create a new key, replace the recipient in
   `.sops.yaml`, issue every affected secret again, and rebuild the cluster with new Talos secrets.

If a key **leaked**, replacing it is not enough, because old versions in git history can still be decrypted. Rotate the
secrets themselves (see [ADR 0005](../adr/0005-one-age-key-per-cluster.md)).

## Afterwards

- `flux get kustomizations` shows all four Ready on the latest commit.
- Nothing is still suspended.
- Write down what happened and fix this runbook where it was wrong.
