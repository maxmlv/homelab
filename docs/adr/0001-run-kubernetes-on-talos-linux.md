# 1. Run Kubernetes on Talos Linux

- Status: accepted
- Date: 2026-10-13 (written up on 2026-12-23)

## Context

The home server runs Ubuntu with Docker Compose. It was set up by hand, so its real state exists only on the machine,
and rebuilding it means remembering what was done. The replacement should be rebuildable from this repo, and small
enough for one person to maintain.

Kubernetes needs an operating system underneath. On a general-purpose distribution, that is a second system to patch,
harden and keep from drifting.

## Decision

Every cluster runs Talos Linux.

- Talos contains only what Kubernetes needs. There is no SSH, shell or package manager.
- A node is described by one machine config and managed through an API with `talosctl`.
- `talhelper` generates the machine configs from `talos/<cluster>/talconfig.yaml` and an encrypted secrets file.
- Clusters are single-node for now, so the control plane also runs workloads.

## Alternatives considered

- **Keep Docker Compose.** Simplest to run, but it offers no reconciliation from git, and learning Kubernetes is a goal
  of this project.
- **k3s on Ubuntu or Debian.** Light and well documented, but the host still has to be managed separately, for example
  with Ansible.
- **kubeadm on Ubuntu or Debian.** Shows the most about how Kubernetes is assembled, but has the same host problem and
  more manual upgrades.

## Consequences

- The operating system is declared in git like everything else, and a node can be rebuilt instead of repaired.
- The attack surface is small, because there is no shell to log in to.
- Debugging is different: `talosctl` replaces SSH, and familiar tools aren't on the node.
- Extra drivers, such as NVIDIA for the home server, must come as Talos system extensions in the image.
- With one node, there is no high availability. Talos upgrades and reboots mean downtime.
- `talosconfig` and the Talos secrets give full control of a node, so protecting them matters more.
