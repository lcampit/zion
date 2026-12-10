# Decisions

Short records of the choices that shape this repository. Newest last.

## 1. `talosctl` and `just` instead of a wrapper tool (2026-11)

- **Context:** community tools can generate talos configs for serveral nodes,
but they are third-party projects. One of the most used (`talhelper`) was archived
while this repository was being built.
- **Decision:** use only `talosctl` and `just`, with a patch layout (`all/`, role,
`nodes/<names>/`) that other tools can also consume.
- **Consequences:** a small amount of shell in the `justfile`; no
dependency that can disappear.

## 2. Declarative node list validated by a schema (2026-11)

- **Context:** a hand-parsed text file fails silently on typos.
- **Decision:** `talos/cluster.yaml` validated with JSON schema, read through `yq`.
- **Consequences:** errors surfaces at `just check` and in the pre-commit hook.

## 3. ArgoCD for GitOps (2026-11)

- **Context:** Flux and ArgoCD are both CNCF graduated projects.
- **Decision:** ArgoCD for its web UI, RBAC and multi-source features. Secrets are
populated inside the cluster (never stored in the repository).
- **Consequences:** heavier footprint than flux and a single, well known UI.

## 4. No secrets in the repository (2026-11)

- **Context:** the repository is public.
- **Decision:** the Talos secrets bundle is SOPS-encrypted and kept out of git; Kubernetes Secrets
are created out of band or by a secret store; a pre-commit hook and GitHub secret scanning guard against
accidents.
- **Consequences:** rebuilding the cluster needs the age key and the bundle from a separate backup (see [disaster recovery](disaster-recovery.md)).

## 5. Replicated block storage on the system disk (2026-11)

- **Context:** workloads should follow the cluster, not a node; one disk per node.
- **Decision:** Longhorn on a Talos `directory` user volume, one replica while there is one node.
- **Consequences:** data shares the disk with the system, so free-space reserve matter; replication is not a backup.

## 6. System extensions through an Image Factory schematic (2026-11)

- **Context:** since Talos 1.14, extensions belong to the install image.
- **Decision:** keep the recipe in `talos/schematic.yaml` and derive the installer image with `just schematic`.
- **Consequences:** depends on the Image Factory service; the schematic file allows rebuilding the image elsewhere.

## 7. CI renders with Argo CD instead of re-implementing it (2026-12)

- **Context:** `main` is deployed as soon as it is merged. A home-made render of Helm and Kustomize drifts from what Argo CD
does, and a check that is green when production would fail is worse than none.
- **Decision:** `argocd-diff-preview` renders the changed Applications with Argo CD in a throwaway kind cluster; the same
output feeds schema validation and the image allowlist. A second, advisory job syncs the Applications for real. Everything
is a `just` recipe, so the workflow only calls `just ci`; tools are pinned in `mise.toml`.
- **Consequences:** the required check depends on Docker and on a pre-1.0 tool (pinned, one retry). Static cross-reference
checks were not written: the preview covers them. The preview becomes required only once it has proven stable.

## 8. Renovate, with the pairings checked by the CI (2026-12)

- **Context:** Argo CD, Talos and Kubernetes versions appear in several files that Renovate updates in separate pull
requests; a half-applied update (a `talosctl` that is not the cluster's Talos) is wrong while looking fine.
- **Decision:** Renovate as the hosted GitHub App, no automerge, groups for Talos, Kubernetes and CI tooling. `just versions`
fails when a pairing breaks, and the Argo CD chart used by the preview is derived from the installed Argo CD instead of pinned.
- **Consequences:** an update that needs two files is fixed by hand in the same pull request, with the CI saying what is
wrong. Renovate itself runs from a pinned container image, not from npm: mise refused the npm install on a supply-chain trust check.

