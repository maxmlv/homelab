# Alerts

What to do when an alert arrives. Alert messages link to the matching section. Commands use the real server. For a VM, use
its address instead: `192.168.0.11` (test) or `10.10.10.11` (laptop).

| Who writes | What it means | Start with |
|---|---|---|
| Homelab Alerts, 🔴 CRITICAL | Something is broken now | The linked section |
| Homelab Alerts, 🟡 WARNING | Something may break. Often a side effect of another problem | The linked section, when you have time |
| Homelab Alerts, from Gatus | An app or a monitoring part doesn't answer | [An app is down](#an-app-is-down) |
| HealthchecksBot | The cluster has gone quiet | [The heartbeat stopped](#the-heartbeat-stopped) |

**When many alerts arrive together, look for one cause.** Check in this order and stop at the first problem: node,
network, Flux, app.

```bash
talosctl -n 192.168.0.10 -e 192.168.0.10 health      # node
cilium status                                      # network
flux get kustomizations                            # Flux
kubectl get pods -A | grep -vE 'Running|Completed' # apps
```

**When to wait:** right after a deploy, an update or a start of the VM, give it 15 minutes. Most alerts clear by
themselves, and restarting more things makes an overloaded node slower.

## An app is down

Gatus couldn't open the app three times in a row. The alert shows the failed check (❌) and the exact error, if there was one.
`[STATUS] (0)` means that no answer came at all.

| Error in Gatus | Likely cause | What to do |
|---|---|---|
| `no such host` | No DNS record, or an old "not found" answer is remembered | `dig +short <name> @1.1.1.1`. An address: wait up to 30 minutes. Nothing: [recover-cluster.md](recover-cluster.md), section 3 |
| Status `503` | The gateway works, but the app's pod doesn't | [Pods are not ready](#pods-are-not-ready) |
| Status `403` | A network policy blocks the request | Check the app's `networkpolicy.yaml` |
| Status `404` | The gateway has no route to the app | `kubectl get httproute -A`, then [A deploy failed](#a-deploy-failed) |
| Status `500` | The app runs, but something in it is broken | `kubectl -n <namespace> logs <pod>` |
| `CERTIFICATE_EXPIRATION` failed | cert-manager couldn't renew | `kubectl -n gateway describe certificate wildcard-home` |
| `AdGuard DNS` failed | AdGuard is down, or it can't reach its upstream servers | `kubectl -n adguard logs deploy/adguard` |
| `AdGuard blocking` failed, `AdGuard DNS` works | The block list isn't loaded | The same log, search for `filter` |
| A timeout on one app | The app is stuck or overloaded | [Pods are not ready](#pods-are-not-ready) |
| Timeouts on **every** app | Gateway, network or an overloaded node | `cilium status`, then [The node is overloaded](#the-node-is-overloaded) |

## Pods are not ready

```bash
kubectl -n <namespace> get pods
kubectl -n <namespace> describe pod <pod>          # read Events at the end
kubectl -n <namespace> logs <pod> --previous       # the log from before the last restart
```

| Status | Likely cause | What to do |
|---|---|---|
| `CrashLoopBackOff` | The app stops at startup, often because of its config | Read the log. If a commit caused it, revert that commit |
| `OOMKilled` in `describe` | The memory limit is too low | Raise the limit in git |
| `ImagePullBackOff` | Wrong tag, or no internet | Check the tag. Otherwise wait, it retries |
| `Pending` | Not enough CPU or memory to schedule, or a volume is missing | Read Events |
| `ContainerCreating` for long | A slow image download, or a missing secret | Read Events |
| Many pods in many namespaces | Not a pod problem | Check node and network first |

If a commit caused it: [recover-cluster.md](recover-cluster.md), section 1.

## A deploy failed

`FluxNotReady`: Flux couldn't apply something from git. Running apps normally keep their old version.

```bash
flux get all -A --status-selector ready=false
flux events
```

Read the message of the **first** broken layer: `infra-controllers`, then `infra-configs`, then `apps`. A layer
that says `dependency … is not ready` is only waiting for the one before it.

| Message | What to do |
|---|---|
| An error in a file | Fix it in git, or revert the commit |
| `timeout` or `context deadline exceeded` | Often a slow download or an overloaded node. Flux retries by itself |
| A HelmRelease has used up its retries | Fix the cause, then `flux reconcile helmrelease <name> -n <namespace> --reset` |
| `failed to checkout` on the GitRepository | No internet, GitHub is down, or the deploy key was removed |

More: [recover-cluster.md](recover-cluster.md), section 1.

## Postgres backups are failing

The database still works, but new data isn't safe. Don't rebuild the cluster until this is fixed.

```bash
kubectl -n database get backup
kubectl -n database describe cluster postgres | grep -A40 'Conditions:'
kubectl -n database logs postgres-1 -c plugin-barman-cloud --tail=50
```

| Cause | What to do |
|---|---|
| `AccessDenied` or `403` | The R2 key expired or was deleted. Create a new one and update `r2-credentials.sops.yaml` |
| Timeouts | No internet. It continues by itself |
| `Expected empty archive` | The archive folder belongs to another cluster: [recover-cluster.md](recover-cluster.md), section 5.4 |
| `PostgresBackupTooOld` after the VM was off for days | Wait an hour. The missed backup runs after the start |

After fixing it, take a backup by hand: [recover-cluster.md](recover-cluster.md), section 5.2, with a new name. If
archiving is broken for long, the change log fills the disk: [A disk is filling up](#a-disk-is-filling-up).

## App backups are failing

The apps still work, but their newest settings aren't safe. Older backups are still in R2.

```bash
kubectl get replicationsource -A                 # LAST SYNC is the last good backup
kubectl -n <namespace> get replicationsource <app> -o jsonpath='{.status.latestMoverStatus.logs}'
kubectl -n <namespace> get pods | grep volsync   # still running, or stuck?
```

| Cause | What to do |
|---|---|
| `Access Denied` or `403` | The R2 key expired or was deleted. Create a new one and update it with `sops edit` in every `*-backup.sops.yaml` |
| `incorrect password` | `RESTIC_PASSWORD` was changed. Bring the old one back from git: without it, the old backups can't be opened |
| `unable to create lock` | A backup was interrupted. Set `restic.unlock` of this ReplicationSource to a new value in git, such as the date. It only removes locks older than 30 minutes |
| Timeouts | No internet, or the network policy of the backup pods is wrong |
| `AppBackupTooOld` after the server was off for days | Wait an hour. The missed backups run after the start |

## The node is overloaded

A shortage of memory looks like a **busy disk**, because Linux drops files from memory and reads them
back. The RAM number can look normal at the same time.

```bash
talosctl -n 192.168.0.10 -e 192.168.0.10 read /proc/pressure/memory
talosctl -n 192.168.0.10 -e 192.168.0.10 read /proc/pressure/io
kubectl get pods -A --sort-by=.metadata.creationTimestamp | tail      # what is new?
```

`avg60` is the share of the last minute that tasks spent waiting. A `some` value for memory that stays above 10 is a
real problem.

1. Stop deploying, and wait 10 minutes. After a deploy it usually recovers.
2. On a VM, close heavy programs on the computer it runs on.
3. If it doesn't recover, revert the last thing you added.
4. Afterwards, check the gateway. Cilium's operator may have started without it:
   [recover-cluster.md](recover-cluster.md), section 3, "New routes are ignored".

`KubeAPIErrorBudgetBurn` means that the Kubernetes API was slow or failed for a while. On this cluster, that is nearly
always overload. If the node itself is `NotReady`, use the table at the top of [recover-cluster.md](recover-cluster.md).

## A disk is filling up

```bash
kubectl get pvc -A
talosctl -n 192.168.0.10 -e 192.168.0.10 mounts | grep -E 'FILESYSTEM|/var'
talosctl -n 192.168.0.10 -e 192.168.0.10 usage /var/mnt/local-path-provisioner -d 2 -H
```

| What is big | What to do |
|---|---|
| VictoriaMetrics or VictoriaLogs | Lower `retentionPeriod` in `monitoring/helmrelease.yaml` |
| Postgres | Often failed backups: Postgres keeps its change log until it is uploaded. Check `kubectl -n database get backup` |
| `/var` itself | Old images. Kubernetes removes them automatically when the disk gets full |

All app volumes share one partition, and their size in git is not a hard limit. One app can fill it for all of them. Never
delete files inside a database's volume.

## Monitoring is broken

While this lasts, other alerts may be missing. Check the apps on the status page yourself.

```bash
kubectl -n monitoring get pods
kubectl -n monitoring logs <pod> --tail=50
```

| Red in Gatus | Effect |
|---|---|
| VictoriaMetrics | No metrics and no alerts from rules. vmalert turns red too, because its check reads from here |
| Only vmalert | Metrics work, but no rule is checked |
| Alertmanager | Alerts exist, but nobody sends them |
| Grafana | Only the dashboards are missing. Alerts still work |

- Gatus shows a problem, but no alert arrived: its `telegram` container sends the messages. Check
  `kubectl -n gatus logs deploy/gatus -c gatus | grep "Failed to send"`, then the same with `-c telegram` and no `grep`.
- VictoriaMetrics is red, but its pod runs: no new metrics arrive. Check the log of the `vmagent` pod.
- `TargetDown`: one app no longer delivers metrics. Check its pod, then its network policy.
- `TooHigh…` and `TooMany…`: a VictoriaMetrics part is busy. If it started with a deploy, treat it as overload.
- Alertmanager doesn't start after a config change: its log names the wrong line. Fix or revert it in git.

## The heartbeat stopped

healthchecks.io received no ping for about 15 minutes. Go down the list:

1. Is the server off on purpose? Pause the check next time.
2. Is the server on? On a VM: `virsh -c qemu:///system list` (laptop) or `Get-VM` in PowerShell as administrator (home PC).
3. Does it have internet?
4. Does the cluster work? Use the table at the top of [recover-cluster.md](recover-cluster.md).
5. Everything works, but there are still no pings: [Monitoring is broken](#monitoring-is-broken).

## Changing alerts

- **Ignored the same alert three times?** Fix its cause or mute it. An ignored alert teaches you to ignore the rest.
- **To mute one**, add it to the `blackhole` route in
  `kubernetes/infrastructure/configs/base/monitoring/helmrelease.yaml`.
- **To add one**, first answer "what would I do when it arrives?" No answer means it belongs on a dashboard.
- **Gatus alerts** link to their section and show its first sentence. After changing its title or that sentence, also change
  `kubernetes/apps/base/gatus/config.yaml`.
- Did a section here not help? Fix it while you still remember.
