# Recover a cluster

What to do when a cluster is broken. For a build from nothing, see [bootstrap-cluster.md](bootstrap-cluster.md).
Sections 1 to 4 use the real server, section 5 a VM on the laptop. For another cluster, replace the names, IPs and paths.

- Status: section 3 was used in the Cilium problems of 2026-12-25. The restore in section 5 was used on 2026-12-27, when
  `homelab-test` was rebuilt with the laptop's Postgres backup. The other sections are not yet rehearsed.

## Before you touch anything

```bash
kubectl config current-context      # must be the broken cluster
git log --oneline -5                # what changed last?
```

Find the first broken layer. Each one needs the layer above it in this table.

| Check | If it fails |
|---|---|
| Laptop: `virsh -c qemu:///system list` | Start the VM: `virsh -c qemu:///system start talos-laptop` |
| Test cluster: `Get-VM` in PowerShell as administrator | Start the VM: `Start-VM talos-test` |
| `talosctl -n 192.168.0.10 -e 192.168.0.10 health` | Section 4 or 5 |
| `kubectl get nodes` | `NotReady` usually means Cilium: section 3 |
| `cilium status` | Section 3 |
| `flux get kustomizations` | Controllers running: section 1. Flux missing: section 2 |
| `dig +short <app address> @1.1.1.1` | No answer: section 3, "New routes are ignored" |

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
   ls kubernetes/clusters/home/        # no kustomization.yaml here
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
CILIUM_VERSION=$(awk '$1 == "version:" {print $2}' kubernetes/infrastructure/controllers/cilium/helmrelease.yaml)
echo "$CILIUM_VERSION"      # must print one version
helm upgrade --install cilium cilium --repo https://helm.cilium.io/ \
  --version "$CILIUM_VERSION" --namespace kube-system \
  -f kubernetes/infrastructure/controllers/cilium/values.yaml
cilium status --wait
kubectl get nodes
flux reconcile helmrelease cilium -n kube-system --reset
```

`--reset` clears earlier failures, so that Flux tries again.

### New routes are ignored

Old apps work, but a new app has no DNS record and its pod is `Running`. This happened on 2026-12-25. The API server was
overloaded when Cilium's operator started, so the operator didn't find the Gateway API and left its gateway part off.

```bash
kubectl -n kube-system logs deploy/cilium-operator | grep 'Required GatewayAPI resources are not found'
```

If that prints a line, restart the operator. It carries no traffic, so running apps are not affected:

```bash
kubectl -n kube-system delete pod -l io.cilium/app=operator
kubectl -n gateway get gateway shared \
  -o jsonpath='{range .status.listeners[*]}{.name}{" routes="}{.attachedRoutes}{"\n"}{end}'
```

After about 30 seconds, every listener is listed. If a name was opened before its record existed, DNS servers can
remember "not found" for up to 30 minutes. `dig +short <name> @1.1.1.1` shows the real state.

## 4. etcd is damaged, but the node still boots

This needs an earlier snapshot. Nothing takes them automatically yet. To take one:

```bash
umask 077
talosctl -n 192.168.0.10 -e 192.168.0.10 etcd snapshot ~/etcd-homelab-$(date +%F).db
```

A snapshot contains every Kubernetes secret in readable form. Never put it in this repo.

To restore, wipe only etcd's partition, then bootstrap from the snapshot. **This deletes the current cluster state:**

```bash
talosctl -n 192.168.0.10 -e 192.168.0.10 reset \
  --graceful=false --reboot --system-labels-to-wipe=EPHEMERAL
talosctl -n 192.168.0.10 -e 192.168.0.10 service etcd      # wait for Preparing
talosctl -n 192.168.0.10 -e 192.168.0.10 bootstrap --recover-from=<snapshot>.db
```

`EPHEMERAL` also holds pod data and logs, so anything stored on the node's `/var` is lost.

Without a snapshot, rebuild instead (section 5).

## 5. The node is lost: rebuild

This wipes the VM and brings everything back from git and the Postgres backup. Write down the time at each part.

| Comes back | From |
|---|---|
| Everything Flux deploys, including encrypted secrets | Git and the age key |
| Postgres: Pocket ID users, passkeys and OIDC clients | The backup in Cloudflare R2 |
| Certificate, DNS records, Tailscale connection | Created again automatically |
| **Lost:** metrics, logs, and anything changed by hand in Grafana | Not backed up, on purpose |

### On the real server

Not rehearsed yet. The rebuild works like on a VM, with these differences:

- **App settings** aren't in Postgres. They are on the NVMe drive, which gets wiped, and come back from the VolSync backups in
  Cloudflare R2. Check first that every app has a recent one: `kubectl get replicationsource -A`.
- **The media disk** keeps its files. Talos only installs to an NVMe drive, and the media disk is SATA. Check it anyway with
  `talosctl get disks --insecure` before you apply the config.
- **There is no old disk to go back to**, so sections 5.3 and 5.7 don't apply. Take the last backups while it still runs.
- **Postgres** reads from `postgres-home` and writes to `postgres-home-2`, in
  `kubernetes/infrastructure/configs/home/kustomization.yaml`.
- **The USB stick and Secure Boot** are described in [bootstrap-cluster.md](bootstrap-cluster.md), step 3.

### 5.1 Check that you can rebuild

Do this **before** touching the VM:

```bash
(cd talos/laptop && talhelper genconfig)      # the age key opens the Talos secrets
git status -sb                                # clean, and not ahead of origin
grep 'lbipam.cilium.io/ips' kubernetes/infrastructure/configs/laptop/kustomization.yaml
df -h /var/lib/libvirt/images                 # room for a second set of disks
```

- The `grep` must print the gateway address. Tailscale's route points to it, so it must not change.
- Check that the age key is also in the password manager, not only on this laptop.
- Create the GitHub token from step 8 of [bootstrap-cluster.md](bootstrap-cluster.md) now.
- Pause the check at healthchecks.io. The next ping starts it again.

### 5.2 Take a last backup

Skip this if the node is already dead. The backup then ends at the last archived change, usually a few minutes earlier.

```bash
kubectl create -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: postgres-before-rebuild
  namespace: database
spec:
  cluster:
    name: postgres
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
EOF
kubectl -n database get backup postgres-before-rebuild -w      # wait for completed, then Ctrl+C
kubectl -n database exec postgres-1 -c postgres -- \
  psql -d pocket_id -Atc 'select count(*) from users'          # write this number down
```

### 5.3 Shut the VM down and keep its disks

Moving the disks instead of deleting them means you can go back (5.7).

```bash
virsh -c qemu:///system dumpxml talos-laptop > ~/talos-laptop-old.xml
virsh -c qemu:///system shutdown talos-laptop
virsh -c qemu:///system domstate talos-laptop      # repeat until it says "shut off"
```

Only when it is shut off:

```bash
virsh -c qemu:///system undefine talos-laptop
sudo mv /var/lib/libvirt/images/talos-laptop.qcow2{,.old}
sudo mv /var/lib/libvirt/images/talos-laptop-data.qcow2{,.old}
```

Never add `--remove-all-storage`. It deletes the disks, and maybe the Talos ISO too.

### 5.4 Tell Postgres to restore

**Only push this while the old VM is off.** A running cluster would start writing to the new archive, and the restored
one refuses to start if its archive isn't empty.

In `kubernetes/infrastructure/configs/laptop/kustomization.yaml`, change the patch for the `postgres` Cluster to:

```yaml
    patch: |
      - op: add
        path: /spec/plugins
        value:
          - name: barman-cloud.cloudnative-pg.io
            isWALArchiver: true
            parameters:
              barmanObjectName: r2
              serverName: postgres-2
      - op: add
        path: /spec/bootstrap
        value:
          recovery:
            source: before-rebuild
      - op: add
        path: /spec/externalClusters
        value:
          - name: before-rebuild
            plugin:
              name: barman-cloud.cloudnative-pg.io
              parameters:
                barmanObjectName: r2
                serverName: postgres
```

`serverName` is a folder in the bucket. The cluster reads from the old one and writes to a new one:

| Rebuild | Read from (`externalClusters`) | Write to (`plugins`) |
|---|---|---|
| First | `postgres` | `postgres-2` |
| Second | `postgres-2` | `postgres-3` |

The test cluster has its own folders in the same bucket. It was restored from `postgres` and writes to `postgres-test`, so
its next rebuild reads from `postgres-test` and writes to `postgres-test-2`.

Raise **both** on every rebuild, including after a failed attempt that already wrote to the new folder. In that case
keep reading from the last good one. An old "read from" value restores old data without any warning.

```bash
git add kubernetes/infrastructure/configs/laptop/kustomization.yaml
git commit -m "chore: restore postgres from backup on rebuild"
git push
```

### 5.5 Build the cluster

1. Delete the old `homelab-laptop` and `tailscale-operator` devices in the Tailscale admin console. Otherwise the new
   ones get a `-1` at the end of their names.
2. Follow [bootstrap-cluster.md](bootstrap-cluster.md) from step 1, using the "rebuilding" path. Don't run
   `talhelper gensecret`.
3. Watch the restore. A pod with `full-recovery` in its name runs first, then `postgres-1` starts:

   ```bash
   flux get kustomizations
   kubectl -n database get pods,cluster
   ```

Don't rebuild many times in a row. Every rebuild asks Let's Encrypt for a new certificate, and it allows five identical
ones per week.

### 5.6 Check the result

```bash
flux get kustomizations                              # all Ready
kubectl -n gateway get svc cilium-gateway-shared     # EXTERNAL-IP is 10.10.10.231
kubectl -n gateway get certificate                   # Ready
kubectl -n database exec postgres-1 -c postgres -- \
  psql -d pocket_id -Atc 'select count(*) from users'      # same number as before
kubectl -n database get backup                       # a new backup, completed
```

- Log in to Grafana with your passkey. This proves that the restored data works, not only that it exists.
- Open an app on the phone through Tailscale.
- The status page is green, and healthchecks.io received a ping.

After a few good days, delete the old disks and the saved definition. **This can't be undone:**

```bash
sudo rm /var/lib/libvirt/images/talos-laptop.qcow2.old /var/lib/libvirt/images/talos-laptop-data.qcow2.old
rm ~/talos-laptop-old.xml
```

The old folder in R2 is no longer cleaned up automatically. Delete it by hand after 30 days.

### 5.7 Go back to the old VM

Both VMs use the same IP address, so never run them together. Shut the new one down, then:

```bash
git revert <commit from 5.4>
git push
virsh -c qemu:///system undefine talos-laptop
sudo mv /var/lib/libvirt/images/talos-laptop.qcow2{.old,}
sudo mv /var/lib/libvirt/images/talos-laptop-data.qcow2{.old,}
virsh -c qemu:///system define ~/talos-laptop-old.xml
virsh -c qemu:///system start talos-laptop
```

This overwrites the new VM's disks. If Flux was already bootstrapped on the new VM, the old one has an outdated deploy
key, so repeat step 8 of [bootstrap-cluster.md](bootstrap-cluster.md).

### If the restore fails

| Symptom | Cause | Fix |
|---|---|---|
| `Expected empty archive` in the Postgres pod's log | The "write to" folder already has data | Use the next number, push, then delete the Cluster once so that Flux creates it again |
| Pocket ID works but has no users | Postgres started empty, without the restore config | Check that 5.4 is on `main`, then the same fix |
| The restore pod can't find a backup | Wrong "read from" name | Compare it with the folders in the R2 bucket |

"Delete the Cluster" means `kubectl -n database delete cluster postgres`. It also deletes the database's volume, so only
do it on a new cluster whose data is still in the backup.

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

- `flux get kustomizations` shows every layer Ready on the latest commit.
- Nothing is still suspended.
- Write down what happened and fix this runbook where it was wrong.
