# CI

Merging to `main` is deploying: Argo CD syncs `main` with `prune` and `selfHeal`. The pull request checks are the only
gate, so they render the manifests with Argo CD itself instead of re-implementing it. The same commands run locally.

| Job | Command | Blocks the merge | Time |
| --- | --- | --- | --- |
| `ci` | `just ci` | yes (required check) | ~3 min |
| `preview` | `just preview` | no | ~7-10 min |

Both also run every Monday. The weekly `ci` renders every Application (not only the changed ones) and opens an issue if
it fails, which is how upstream drift (a chart or image that disappeared) shows up without blocking anyone.

## What `just ci` checks

| Recipe | Guarantees |
| --- | --- |
| `check` | `talos/cluster.yaml` follows its schema with unique node names; the versions Renovate bumps separately stay coherent (`talosctl`, installer image tag and `talosVersion`; `kubectl` and the kind image against `kubernetesVersion`; the `argocd` CLI against the Argo CD of the cluster); `.github/renovate.json` follows the Renovate schema |
| `lint` | YAML is well formed (yamllint), GitHub workflows and shell scripts pass actionlint and shellcheck |
| `apps` | every Argo CD `Application` is valid for the cluster's Kubernetes version |
| `talos` | the Talos configs render and validate (with throwaway secrets) |
| `secrets` | no secret in the git history (gitleaks) |
| `render` | every changed Application renders with Argo CD, the same engine as production, and the diff is posted on the pull request; the rendered manifests are valid for the cluster's Kubernetes version and every image comes from `ci/allowed-images.txt`, including those passed as arguments |
| `installer` | the installer image of `talosVersion` exists on the Image Factory (an upgrade would fail halfway) |

`render` only renders what the pull request changes (Argo CD skips Applications identical on both branches).

## What `just preview` adds

A throwaway kind cluster where Argo CD syncs the Applications of the commit and each must become `Synced` and `Healthy`.
It is the only check that catches what static analysis cannot: a missing ConfigMap, Secret or PVC, an image that does not
start, a rejected pod. On failure it prints the Applications, pods, events and `describe` of the pods that are not ready.

Reading a red `preview`: look at the end of the log. A reason such as `configmap "x" not found` is a real problem. A
timeout while an image is still `Pulling`, or a registry error, is noise: re-run it. It stays advisory until it has been
stable for a while; then add it to the required checks.

Stand-ins the cluster needs (the `longhorn` StorageClass, the fake `karakeep-secrets`) are in `ci/preview-prep.yaml`.
Applications that cannot run in kind are listed in `ci/preview.sh` (`SKIP`).

## What the CI does not prove

- It never sees the real cluster: immutable fields, objects created by hand, Longhorn's state.
- Talos extensions, disks and upgrades are not exercised (see the disaster recovery issue).
- the schema check of `render` skips what has no schema (Longhorn's CRDs); the image check reads manifests, not what an operator pulls later.
- Static checks on references between objects (ConfigMap, Secret, PVC) do not exist: `preview` covers them.
- Pull requests from forks do not run the checks (Argo CD can only render branches of this repository).

## Everything pinned

| What | Where |
| --- | --- |
| Tools (`just`, `kubeconform`, `kind`, `argocd-diff-preview`, ...) | `mise.toml` `[tools]` |
| Argo CD chart used to render | not pinned: `just render` picks the chart whose `appVersion` is the Argo CD of `kubernetes/infrastructure/argocd` |
| kind node image, Renovate image | `mise.toml` `[env]` (`KIND_NODE_IMAGE`, `RENOVATE_IMAGE`) (the Kubernetes of the cluster may be newer: kind publishes images later) |
| GitHub Actions and mise | `.github/workflows/ci.yaml`, by commit SHA |
| CRD schemas | `justfile` `crds`, a commit of `datreeio/CRDs-catalog` |

The versions that must move together are checked by `just check`, so an update that breaks the pairing fails the pull request.

## Renovate

`.github/renovate.json` keeps everything above up to date: Actions (pinned by SHA), mise tools, the Argo CD ref, Helm
charts, workload images, and through regexes `talosVersion`, the installer tag, `kubernetesVersion` and the kind image.
It runs on Mondays before 06:00, waits 3 days after a release and opens at most 5 pull requests. Groups: `argo cd` (the cluster's Argo CD and its CLI), `talos`
(`talosVersion`, installer, `talosctl`), `kubernetes` (`kubernetesVersion`, `kubectl`) and `ci tooling`; every chart and every
workload image has its own pull request. Nothing is merged automatically: a merge deploys. The pull requests that need an action after the merge say so in their description (`prBodyNotes`):
Talos and Kubernetes ones point to [`upgrades.md`](upgrades.md), Argo CD, chart and image ones remind that merging deploys. The runner image is excluded.

Renovate runs as the Mend Renovate GitHub App, installed only on this repository: pull requests opened with the workflow's
own token would not trigger the required `ci`. Validate a change to its configuration with `renovate-config-validator --strict` from the same image (the schema check of
`just check` does not catch deprecated options, which the dashboard reports as "Config Migration Needed"). To see what it would do
before pushing a change to its configuration (the
files must be tracked by git, `git add` them first):

```sh
mise exec -- bash -c 'docker run --rm -v "$PWD":/repo -w /repo -e LOG_LEVEL=debug -e RENOVATE_GITHUB_COM_TOKEN="$(gh auth token)" \
  "$RENOVATE_IMAGE" renovate --platform=local --dry-run=lookup' | grep -A200 "packageFiles with updates"
```

## Upgrading the cluster

The CI never touches the cluster. After merging a Talos or Kubernetes bump, follow [`upgrades.md`](upgrades.md).

## Changing things

- A new image source: add its `registry/namespace` to `ci/allowed-images.txt`.
- An Application that cannot run in kind: add it to `SKIP` in `ci/preview.sh`, with the reason.
- Break glass: a repository admin can merge a pull request without waiting for the checks (see below). It still deploys.

## Branch protection

The ruleset of `main` is configured in the repository settings: no deletion, no force push, pull request required, `ci`
required (only from GitHub Actions), and repository admins can bypass it through a pull request. If `ci` is renamed, update
the required check there too, or every merge waits for a check that no longer exists.
