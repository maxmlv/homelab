# Bootstrap a cluster

Builds a single-node Talos cluster from nothing to managed by Flux. Written from the `homelab-laptop` bootstrap on
2026-12-22 and used again for `homelab-test` on 2026-12-27. The commands show the laptop cluster. For another cluster,
replace the names, IPs and paths.

| Value | Laptop cluster | Test cluster |
|---|---|---|
| Cluster / context | `homelab-laptop` / `admin@homelab-laptop` | `homelab-test` / `admin@homelab-test` |
| Node | `talos-laptop`, `10.10.10.11` | `talos-test`, `192.168.0.11` |
| Network | libvirt `homelab`, gateway `10.10.10.1`, DHCP `.100–.199` | Home network, gateway `192.168.0.1`, DHCP `.100–.199` |
| Fixed IPs | Gateway `10.10.10.231` | Gateway `192.168.0.231`, AdGuard `192.168.0.232` |
| VM | libvirt | Hyper-V, disks on `D:` |

## Order

```text
age key → Talos secrets → VM → Talos config → etcd → Gateway API types + Cilium (by hand) → sops-age → Flux
```

Cilium is installed by hand once. Flux normally manages it, but Flux's own pods can't start without a pod network.

Run all commands from the repo root unless a step says otherwise.

## 1. Tools and age key

```bash
mise install
type sops talhelper      # "not found" means mise isn't activated in this shell
```

To activate mise, add `eval "$(mise activate bash)"` to `~/.bashrc` and open a new terminal.

**Rebuilding an existing cluster:** restore its age key from the password manager to `~/.config/sops/age/keys.txt`.

**New cluster:** create a key. If `keys.txt` already exists, write to a different file and append its contents to
`keys.txt`.

```bash
mkdir -p ~/.config/sops/age && chmod 700 ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
chmod 600 ~/.config/sops/age/keys.txt
```

Back the key up in the password manager **before** encrypting anything with it. Then add a rule for
`talos/<cluster>/` to `.sops.yaml`, above any more general rule.

Check the key either way. This prints only public keys, and one must match the cluster's rule in `.sops.yaml`:

```bash
age-keygen -y ~/.config/sops/age/keys.txt
```

## 2. Talos secrets and config

**New cluster only.** On a rebuild, keep the existing `talsecret.sops.yaml`. Write `talconfig.yaml` first, then:

```bash
cd talos/laptop
talhelper gensecret > talsecret.sops.yaml      # plaintext until the next command
sops -e -i talsecret.sops.yaml
grep recipient talsecret.sops.yaml             # must be this cluster's public key
cd ../..
```

**Always:**

```bash
(cd talos/laptop && talhelper genconfig)
git check-ignore -v talos/laptop/clusterconfig/talosconfig      # must print a .gitignore rule
```

Commit `.sops.yaml`, `talconfig.yaml` and `talsecret.sops.yaml` before going on.

## 3. VM

### On the laptop (libvirt)

If the `homelab` network doesn't exist yet:

```bash
virsh net-define talos/laptop/libvirt-network.xml
virsh net-start homelab
virsh net-autostart homelab
```

```bash
sudo curl -Lo /var/lib/libvirt/images/talos-v1.14.4.iso \
  https://github.com/siderolabs/talos/releases/download/v1.14.4/metal-amd64.iso

virt-install --name talos-laptop \
  --memory 7168 --vcpus 4 --cpu host-passthrough \
  --osinfo linux2024 \
  --disk path=/var/lib/libvirt/images/talos-laptop.qcow2,size=40,format=qcow2,bus=virtio \
  --disk path=/var/lib/libvirt/images/talos-laptop-data.qcow2,size=20,format=qcow2,bus=virtio \
  --disk path=/var/lib/libvirt/images/talos-v1.14.4.iso,device=cdrom \
  --network network=homelab,model=virtio \
  --import --boot hd,cdrom --noautoconsole
```

Both disks must be virtio. The first is the system disk (`installDisk` is `/dev/vda`). The second holds app data: the
`userVolumes` entry in `talconfig.yaml` formats it and mounts it at `/var/mnt/local-path-provisioner`.

The node boots into maintenance mode with a DHCP address:

```bash
virsh net-dhcp-leases homelab
```

### On the home PC (Hyper-V)

In PowerShell as administrator. Put the disks on an SSD: etcd waits for every write to reach the disk, so a hard disk
slows the whole cluster down.

```powershell
New-VM -Name talos-test -Generation 2 -MemoryStartupBytes 8GB -SwitchName LAN `
  -NewVHDPath D:\VMs\talos-test-os.vhdx -NewVHDSizeBytes 40GB
New-VHD -Path D:\VMs\talos-test-data.vhdx -SizeBytes 50GB -Dynamic
Add-VMHardDiskDrive -VMName talos-test -Path D:\VMs\talos-test-data.vhdx
Set-VM talos-test -ProcessorCount 4 -StaticMemory -AutomaticCheckpointsEnabled $false
Add-VMDvdDrive -VMName talos-test -Path F:\VMs\metal-amd64.iso
Set-VMFirmware talos-test -EnableSecureBoot Off `
  -BootOrder (Get-VMHardDiskDrive talos-test)[0],(Get-VMDvdDrive talos-test)
Start-VM talos-test
```

- Memory is static, because Kubernetes plans with a fixed amount.
- Secure Boot is off, because the normal Talos ISO isn't signed for it.
- The system disk is `/dev/sda` here, and the data disk is found with `!system_disk` instead of `virtio`.

The VM's console shows its DHCP address.

To stop the VM, use `talosctl -n 192.168.0.11 -e 192.168.0.11 shutdown`, not "Turn Off" in Hyper-V.

## 4. Apply the Talos config

```bash
export TMP_IP=10.10.10.1xx      # from the DHCP lease
talosctl get disks --insecure -n $TMP_IP
talosctl apply-config --insecure -n $TMP_IP \
  -f talos/laptop/clusterconfig/homelab-laptop-talos-laptop.yaml
```

The node installs, reboots and comes back on its static IP.

## 5. Bootstrap etcd

**New cluster only.** On a rebuild with the existing Talos secrets, the current `talosconfig` still works. Merging it
again only adds a second, renamed context.

```bash
talosctl config merge talos/laptop/clusterconfig/talosconfig
```

**Always:**

```bash
talosctl config context homelab-laptop
talosctl -n 10.10.10.11 -e 10.10.10.11 dmesg | grep 'talosctl bootstrap'
```

`connection refused` means that the node is still rebooting. Wait and try again. Once the log says etcd is waiting and
asks for `talosctl bootstrap`, run it **once**, then go on one command at a time:

```bash
talosctl -n 10.10.10.11 -e 10.10.10.11 bootstrap
talosctl -n 10.10.10.11 -e 10.10.10.11 service etcd      # repeat until Running, OK
talosctl -n 10.10.10.11 -e 10.10.10.11 kubeconfig --force      # replaces this cluster's old entry
kubectl config use-context admin@homelab-laptop
kubectl get nodes
```

The API refuses connections until the control plane is up. The node is then `NotReady` and CoreDNS is `Pending`. Both
are expected, because there is no CNI yet.

## 6. Cilium

The release name, namespace, version and values must match the HelmRelease in
`kubernetes/infrastructure/controllers/cilium/`, so that Flux can take the release over.

The Gateway API types come first. Cilium's operator looks for them only once, when it starts. If they are missing, the
gateway stays off without any visible error.

```bash
kubectl apply --server-side -k kubernetes/infrastructure/controllers/gateway-api
CILIUM_VERSION=$(awk '$1 == "version:" {print $2}' kubernetes/infrastructure/controllers/cilium/helmrelease.yaml)
echo "$CILIUM_VERSION"      # must print one version
helm install cilium cilium --repo https://helm.cilium.io/ \
  --version "$CILIUM_VERSION" --namespace kube-system \
  -f kubernetes/infrastructure/controllers/cilium/values.yaml
cilium status --wait
kubectl get nodes      # Ready
```

## 7. Age key for Flux

```bash
kubectl config current-context      # must be this cluster
kubectl create namespace flux-system
kubectl -n flux-system create secret generic sops-age \
  --from-file=age.agekey=$HOME/.config/sops/age/keys.txt
kubectl -n flux-system get secret sops-age      # DATA is 1
```

The entry name must end in `.agekey`. If `keys.txt` holds several keys, use a file with only this cluster's key.

## 8. Flux

These must be on `main` first:

- `kubernetes/clusters/laptop/infrastructure.yaml` and `apps.yaml`
- `kubernetes/apps/laptop/kustomization.yaml`

Never add a `kustomization.yaml` directly in `kubernetes/clusters/laptop/`.

Use a GitHub token limited to this repo, with Contents and Administration set to read and write.

```bash
read -rs GITHUB_TOKEN && export GITHUB_TOKEN
flux bootstrap github --token-auth=false \
  --owner=maxmlv --repository=homelab --personal --private=false \
  --branch=main --path=kubernetes/clusters/laptop
unset GITHUB_TOKEN
git pull
```

## 9. Verify

```bash
flux get kustomizations                 # all four Ready, same revision
flux get helmreleases -A                # cilium Ready
helm history cilium -n kube-system      # 1 = manual install, 2 = Flux upgrade
kubectl -n gateway get gateway shared   # PROGRAMMED is True and it has an address
git status --short                      # no uncommitted secrets or config
```

The first run downloads every image, so it is slow. A layer may time out and retry every 2 minutes. That is normal as
long as pods keep becoming ready.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `sops: command not found` after `mise install` | mise isn't activated in the shell | Step 1 |
| `Error getting data key: 0 successful groups required, got 0` | No private key matches the file's recipient | Compare `age-keygen -y` with `grep recipient`. Restore the matching key |
| New secrets are encrypted to another cluster's key | A more general `.sops.yaml` rule matches first | Move the specific rule up, then encrypt again |
| `homelab-laptop-talos-laptop.yaml: no such file` | `genconfig` failed or never ran, or wrong folder | Run `genconfig` and read its output |
| `bootstrap is not available yet` | The node is still booting | Wait for the log message in step 5, then retry |
| etcd stays in `Preparing` | It is waiting for `bootstrap`, not stuck | Run `bootstrap` |
| Node `NotReady`, CoreDNS `Pending` | No CNI yet | Step 6 |
| The certificate stays `Ready: False`, and the challenge says `i/o timeout` on port 53 | The network blocks the domain's own DNS servers, as at home | `dns01RecursiveNameservers` in `cert-manager/values.yaml` must list public DNS servers |
| Gateway has no address, or new routes are ignored | Cilium's operator started without the Gateway API | [recover-cluster.md](recover-cluster.md), section 3 |

Regenerating Talos secrets is only safe while no node uses them. On a running cluster, restore the key instead.
