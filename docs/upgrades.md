# Upgrading Talos and Kubernetes

Merging a pull request deploys everything under `kubernetes/` (Argo CD syncs `main`). It does **not** touch the node:
Talos and Kubernetes change only when you run the recipes below. After merging a bump of `talosVersion`,
`kubernetesVersion` or `talosctl`, the repository and the cluster disagree until you do.

```sh
just drift      # repository against the cluster: Talos and Kubernetes versions; fails when they differ
```

With a single node, every OS upgrade reboots it: all workloads are down for a few minutes, and Longhorn has one replica.

## Rules

- Start from a clean, up to date `main`. `apply`, `upgrade` and `upgrade-k8s apply` refuse to run otherwise (`FORCE=1` overrides).
- Upgrade Talos first, Kubernetes second. The Kubernetes minor must be supported by the Talos version: check the support
  matrix in the Talos release notes, the CI does not check it.
- One step at a time, with `just health` and `just drift` in between.
- The CI checks that the installer image of `talosVersion` exists on the Image Factory (`just installer`), so a Talos pull
  request that cannot be installed does not pass.

## Talos

```sh
git switch main && git pull
just diff neo        # what changes in the machine config, nothing is applied
just upgrade neo     # builds the config, installs the new image, reboots, waits
just health
just drift
```

If `diff` shows changes other than the installer image, `just apply neo` applies them (it reboots only if Talos needs it,
see the `mode` argument).

## Kubernetes

```sh
just upgrade-k8s         # the upgrade plan (mode plan, the default), nothing is applied
just upgrade-k8s apply   # control plane and kubelet to kubernetesVersion
just drift
just diff neo        # then `just apply neo` if the machine config differs
```

`just drift` and `just upgrade-k8s` use the first control plane node of `talos/cluster.yaml`.

## Before the first real upgrade

`drift` and `upgrade-k8s` were written against the `talosctl` flags (`upgrade-k8s --dry-run --to`,
`version`), not run against the cluster. Run `just drift` and `just upgrade-k8s` (plan) first and read the output.
