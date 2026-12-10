set shell := ["bash", "-euo", "pipefail", "-c"]

cfg := "talos/cluster.yaml"
out := env("TALOS_OUT", "talos/_out")
cp_ip := `yq '[.nodes[] | select(.role == "controlplane")] | .[0].ip' talos/cluster.yaml`

default:
  @just --list

# repository configuration: cluster.yaml (schema, duplicate node names), version pairings, Renovate schema
check: _versions
  check-jsonschema --schemafile talos/cluster.schema.json {{cfg}}
  @test "$(yq '.nodes | length' {{cfg}})" = "$(yq '[.nodes[].name] | unique | length' {{cfg}})" \
    || { echo "duplicate node names"; exit 1;}
  check-jsonschema --builtin-schema vendor.renovate .github/renovate.json

# generate per node config
build: check 
  #!/usr/bin/env bash 
  set -euo pipefail 
  shopt -s nullglob
  cluster=$(yq .name {{cfg}})
  endpoint=$(yq .endpoint {{cfg}})
  talos_ver=$(yq .talosVersion {{cfg}})
  k8s_ver=$(yq .kubernetesVersion {{cfg}})
  mkdir -p {{out}} && rm -f {{out}}/*.yaml {{out}}/talosconfig
  secrets=$(mktemp) && trap 'shred -u "$secrets"' EXIT 
  if [ -n "${THROWAWAY_SECRETS:-}" ]; then
    talosctl gen secrets --force -o "$secrets"
  else
    sops decrypt talos/secrets.sops.yaml > "$secrets"
  fi
  args=()
  for f in talos/all/*.yaml; do args+=(--config-patch "@$f"); done 
  for f in talos/local/*.yaml; do args+=(--config-patch "@$f"); done 
  for f in talos/controlplane/*.yaml; do args+=(--config-patch-control-plane "@$f"); done 
  for f in talos/worker/*.yaml; do args+=(--config-patch-worker "@$f"); done 
  talosctl gen config "$cluster" "$endpoint" \
    --with-secrets "$secrets" \
    --talos-version "$talos_ver" --kubernetes-version "$k8s_ver" \
    --output-types controlplane,worker,talosconfig \
    --output {{out}} --force "${args[@]}"
  talosctl --talosconfig {{out}}/talosconfig config endpoints \
    $(yq '.nodes[] | select(.role == "controlplane") .ip' {{cfg}})
  yq '.nodes[] | .name + " " + .ip + " " + .role' {{cfg}} | while read -r name ip role; do 
    node_args=()
    for f in talos/nodes/$name/*.yaml; do node_args+=(--patch "@$f"); done 
    if (( ${#node_args[@]} )); then
      talosctl machineconfig patch {{out}}/$role.yaml "${node_args[@]}" -o {{out}}/$name.yaml
    else
      cp {{out}}/$role.yaml {{out}}/$name.yaml
    fi
    talosctl validate --mode metal -c {{out}}/$name.yaml
  done

# download cluster kubeconfig in talos/_out/kubeconfig
kubeconfig node:
  @ip=$(yq '.nodes[] | select(.name == "{{node}}") | .ip ' {{cfg}}); \
    test -n "$ip" -a "$ip" != null || { echo "unknown node encountered: {{node}}"; exit 1; }; \
    talosctl kubeconfig {{out}}/kubeconfig -n "$ip" -e "$ip" --force 

# show config diffs without applying 
diff node: build 
  @ip=$(yq '.nodes[] | select(.name == "{{node}}") | .ip ' {{cfg}}); \
    test -n "$ip" -a "$ip" != null || { echo "unknown node encountered: {{node}}"; exit 1; }; \
    talosctl apply-config --dry-run -n "$ip" -e "$ip" -f {{out}}/{{node}}.yaml

# apply to nodes, one node at a time 
apply node mode="no-reboot": _guard build
  @ip=$(yq '.nodes[] | select(.name == "{{node}}") | .ip ' {{cfg}}); \
    test -n "$ip" -a "$ip" != null || { echo "unknown node encountered: {{node}}"; exit 1; }; \
    talosctl apply-config --mode {{mode}} -n "$ip" -e "$ip" -f {{out}}/{{node}}.yaml

# query cluster health
health:
  @ip=$(yq '[.nodes[] | select(.role=="controlplane")] | .[0].ip' {{cfg}}); \
    talosctl health -n $ip

# load talos/schematic.yaml on image factory and saves the schematic ID in cluster.yaml
schematic:
  @id=$(curl -sS -X POST --data-binary @talos/schematic.yaml https://factory.talos.dev/schematics | yq -p json '.id'); \
      test -n "$id" -a "$id" != null || { echo "unexpected response from Image Factory"; exit 1; }; \
      image="factory.talos.dev/metal-installer/$id:$(yq .talosVersion {{cfg}})"; \
      yq -i ".installer.image = \"$image\"" talos/all/installer.yaml; \
      echo "$image"

# upgrade a single node to the schematicID + talos version image 
upgrade node: _guard build
  ip=$(yq '.nodes[] | select(.name == "{{node}}") | .ip' {{cfg}}); \
    test -n "$ip" -a "$ip" != null || { echo "unknwon node: {{node}}"; exit 1; }; \
    image=$(yq 'select(.kind == "UnattendedInstallConfig") | .installer.image' {{out}}/{{node}}.yaml); \
    test -n "$image" -a "$image" != null || { echo "no installer.image in {{node}}.yaml"; exit 1; }; \
    talosctl upgrade --image "$image" -n "$ip" -e "$ip" --wait 

# install argo CD and hand control to it. Run once on a new cluster; safe to re-run
bootstrap:
  kubectl apply --server-side --force-conflicts -k kubernetes/infrastructure/argocd
  kubectl -n argocd rollout status deploy/argocd-server --timeout=300s 
  kubectl apply -f kubernetes/root.yaml

# enable the repository git hooks; run once per clone
setup:
  git config core.hooksPath .githooks

# --- validation: the same checks run locally and in CI ---

k8s_ver := `yq .kubernetesVersion talos/cluster.yaml`
# datreeio/CRDs-catalog pinned by commit: the catalog has no usable tags
crds := "https://raw.githubusercontent.com/datreeio/CRDs-catalog/b47880ea17febcd167ee477066b2dee882a5c37a/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

kc := 'kubeconform -strict -summary -kubernetes-version ' + k8s_ver + ' -schema-location default -schema-location "' + crds + '"'

# yamllint, actionlint (workflows) and shellcheck (scripts and hooks)
lint:
  yamllint -c .yamllint.yaml .
  actionlint
  shellcheck ci/*.sh .githooks/pre-commit

# schema of the Argo CD Applications against the cluster's Kubernetes version
apps:
  {{kc}} kubernetes/root.yaml kubernetes/applications/

# talos configs must render and validate, with throwaway secrets (written outside talos/_out: your talosconfig stays)
talos:
  TALOS_OUT=.render/talos THROWAWAY_SECRETS=1 just build

# no secrets anywhere in the git history
secrets:
  gitleaks git --redact --no-banner

# versions that Renovate bumps separately must stay coherent
_versions:
  #!/usr/bin/env bash
  set -euo pipefail
  talos=$(yq .talosVersion {{cfg}}); k8s=$(yq .kubernetesVersion {{cfg}})
  fail=0; bad() { echo "$1"; fail=1; }
  [[ "v$(yq -p toml -oy .tools.talosctl mise.toml)" == "$talos" ]] || bad "talosctl in mise.toml is not talosVersion $talos"
  [[ "$(grep -oE 'metal-installer/[0-9a-f]+:v[0-9.]+' talos/all/installer.yaml | sed 's/.*://')" == "$talos" ]] \
    || bad "the installer image in talos/all/installer.yaml is not talosVersion $talos (run just schematic)"
  minor() { cut -d. -f2 <<< "${1#v}"; }
  kubectl=$(yq -p toml -oy .tools.kubectl mise.toml)
  d=$(( $(minor "$kubectl") - $(minor "$k8s") )); (( d >= -1 && d <= 1 )) || bad "kubectl $kubectl is more than one minor away from Kubernetes $k8s"
  [[ "$(minor "${KIND_NODE_IMAGE#*:}")" == "$(minor "$k8s")" ]] || bad "KIND_NODE_IMAGE is not on the minor of Kubernetes $k8s"
  argo=$(yq '.resources[] | select(test("argo-cd//")) | sub(".*ref=", "")' kubernetes/infrastructure/argocd/kustomization.yaml)
  [[ "$(minor "$(yq -p toml -oy .tools.argocd mise.toml)")" == "$(minor "$argo")" ]] || bad "the argocd CLI in mise.toml is not on the minor of Argo CD $argo"
  exit $fail

# fast checks, no cluster and no Docker
validate: check lint apps talos secrets

# --- render: Argo CD renders every changed Application in a throwaway kind cluster ---

# render the changed Applications with Argo CD, then validate the output (schema, image sources); needs Docker and the branch pushed. Output in .render/output
render base="origin/main":
  #!/usr/bin/env bash
  set -euo pipefail
  branch="${TARGET_BRANCH:-$(git branch --show-current)}"
  test -n "$branch" || { echo "detached HEAD: set TARGET_BRANCH"; exit 1; }
  test "$(git ls-remote origin "refs/heads/$branch" | cut -f1)" = "$(git rev-parse HEAD)" \
    || { echo "push $branch first: Argo CD renders what is on GitHub"; exit 1; }
  rm -rf .render && mkdir -p .render/base-branch .render/target-branch
  git archive {{base}} | tar -x -C .render/base-branch
  git archive HEAD | tar -x -C .render/target-branch
  # Argo CD renders with the chart whose appVersion is the Argo CD installed in the cluster
  argo=$(yq '.resources[] | select(test("argo-cd//")) | sub(".*ref=", "")' kubernetes/infrastructure/argocd/kustomization.yaml)
  ARGOCD_CHART_VERSION=$(curl -fsS https://argoproj.github.io/argo-helm/index.yaml | argo=$argo yq '[.entries.argo-cd[] | select(.appVersion == strenv(argo))][0].version')
  test -n "$ARGOCD_CHART_VERSION" -a "$ARGOCD_CHART_VERSION" != null || { echo "no argo-cd chart for Argo CD $argo yet"; exit 1; }
  export ARGOCD_CHART_VERSION
  cd .render
  run() { argocd-diff-preview --repo lcampit/zion --target-branch "$branch" \
    --kind-options "--image $KIND_NODE_IMAGE" --timeout 120 \
    --output-app-manifests --include-helm-hooks; }
  # the cluster can flake (image pull, slow runner): one retry, never more
  run || { echo "render failed, retrying once"; run; }
  cd ..
  # the rendered manifests must be valid for the cluster's Kubernetes version (CRDs without a schema are skipped)
  {{kc}} -ignore-missing-schemas .render/output/target/
  just _images

# every image in the rendered manifests must come from ci/allowed-images.txt
_images:
  #!/usr/bin/env bash
  set -euo pipefail
  shopt -s nullglob
  files=(.render/output/target/*.yaml)
  # `image:` fields plus any registry/repo:tag string (Longhorn passes its sidecars as arguments)
  refs=$( { yq eval-all -N '.. | select(tag == "!!map" and has("image") and (.image | tag == "!!str")) | .image' "${files[@]}"
            grep -hoE '[a-z0-9.-]+\.[a-z]{2,}(:[0-9]+)?/[a-z0-9._/-]+:[A-Za-z0-9._-]+' "${files[@]}" || true; } | sort -u)
  test -n "$refs" || { echo "no images found in .render/output/target: did 'just render' run?"; exit 1; }
  bad=0
  while read -r ref; do
    case "$ref" in
      */*) first=${ref%%/*}; case "$first" in *.*|*:*|localhost) full=$ref;; *) full=docker.io/$ref;; esac;;
      *) full=docker.io/library/$ref;;
    esac
    ok=0
    while read -r p; do
      case "$p" in ''|'#'*) continue;; esac
      [[ "$full" == "$p" || "$full" == "$p"/* ]] && ok=1
    done < ci/allowed-images.txt
    (( ok )) || { echo "image not allowed: $ref"; bad=1; }
  done <<< "$refs"
  exit $bad

# everything the pull request gate runs
ci: validate render installer

# sync the Applications in a throwaway kind cluster and wait for Healthy (advisory); needs Docker and a pushed commit
preview:
  ci/preview.sh

# --- upgrades: merging a Talos or Kubernetes bump changes the repository, not the cluster (docs/upgrades.md) ---

# refuse to touch the cluster from anything but a clean, up to date main; FORCE=1 overrides
_guard:
  #!/usr/bin/env bash
  set -euo pipefail
  [[ -z "${FORCE:-}" ]] || { echo "guard skipped (FORCE)"; exit 0; }
  [[ "$(git branch --show-current)" == main ]] || { echo "not on main (FORCE=1 to override)"; exit 1; }
  [[ -z "$(git status --porcelain)" ]] || { echo "the working tree is not clean (FORCE=1 to override)"; exit 1; }
  git fetch -q origin main
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main is behind origin/main: git pull (FORCE=1 to override)"; exit 1; }

# the installer image of talosVersion must exist on the Image Factory, or an upgrade fails halfway
installer:
  docker manifest inspect "$(yq .installer.image talos/all/installer.yaml)" > /dev/null

# versions running in the cluster against this repository (first control plane node)
drift:
  #!/usr/bin/env bash
  set -euo pipefail
  want_talos=$(yq .talosVersion {{cfg}}); want_k8s=$(yq .kubernetesVersion {{cfg}})
  live_talos=$(talosctl version -n {{cp_ip}} -e {{cp_ip}} | awk '/^Server:/ {s=1} s && /Tag:/ {print $2; exit}')
  live_k8s=$(kubectl version -o json | yq -p json -oy '.serverVersion.gitVersion' | sed 's/^v//')
  printf '%-11s repository %-10s cluster %s\n' talos "$want_talos" "$live_talos" kubernetes "$want_k8s" "$live_k8s"
  [[ "$want_talos" == "$live_talos" && "$want_k8s" == "$live_k8s" ]] || { echo "the cluster is not at the versions of the repository: docs/upgrades.md"; exit 1; }

# plan (default) or apply the Kubernetes upgrade to kubernetesVersion; upgrade Talos first (docs/upgrades.md)
upgrade-k8s mode="plan":
  #!/usr/bin/env bash
  set -euo pipefail
  case "{{mode}}" in
    plan) flag=--dry-run ;;
    apply) just _guard; flag= ;;
    *) echo "mode is plan or apply"; exit 1 ;;
  esac
  talosctl upgrade-k8s ${flag:+$flag} --to "$(yq .kubernetesVersion {{cfg}})" -n {{cp_ip}} -e {{cp_ip}}
