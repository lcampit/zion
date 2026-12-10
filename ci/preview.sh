#!/usr/bin/env bash
# Sync the Applications of this commit in a throwaway kind cluster and wait for them to be Healthy.
# Advisory check (docs/ci.md). Needs Docker, and the commit pushed: Argo CD reads it from GitHub.
set -euo pipefail

# Applications that cannot run in kind. Everything else is synced, so new ones are covered by default.
SKIP="argocd longhorn tailscale-operator" # argocd: installed below; longhorn: needs iSCSI and a real disk; tailscale-operator: needs a tailnet
NAME=zion-preview
DEADLINE=${PREVIEW_DEADLINE:-600} # seconds for every Application to become Synced and Healthy

sha=$(git rev-parse HEAD)
remote_refs=$(git ls-remote origin)
[[ "$remote_refs" == *"$sha"* ]] || { echo "push $sha first: Argo CD reads it from GitHub"; exit 1; }

# mise points KUBECONFIG at the real cluster: kind would write into it. Use a throwaway file.
KUBECONFIG=$(mktemp)
export KUBECONFIG
trap 'kind delete cluster --name "$NAME" >/dev/null 2>&1 || true; rm -f "$KUBECONFIG"' EXIT

dump() {
  echo "::group::cluster state"
  kubectl -n argocd get applications -o wide || true
  kubectl -n argocd get applications -o yaml | yq '.items[] | .metadata.name + ": " + ((.status.conditions // []) | tostring)' || true
  kubectl get pods -A -o wide || true
  kubectl get events -A --sort-by=.lastTimestamp | tail -40 || true
  for p in $(kubectl get pods -A --no-headers | awk '$4 != "Running" && $4 != "Completed" {print $1"/"$2}'); do
    kubectl -n "${p%%/*}" describe pod "${p##*/}" | tail -25 || true
  done
  echo "::endgroup::"
}

kind create cluster --name "$NAME" --image "$KIND_NODE_IMAGE" --wait 120s
test "$(kubectl config current-context)" = "kind-$NAME" || { echo "unexpected kube context"; exit 1; }

kubectl apply --server-side --force-conflicts -k kubernetes/infrastructure/argocd
kubectl wait --for=condition=established crd/applications.argoproj.io --timeout=60s
kubectl -n argocd rollout status deploy/argocd-server deploy/argocd-repo-server --timeout=300s
kubectl -n argocd rollout status sts/argocd-application-controller --timeout=300s

kubectl apply -f ci/preview-prep.yaml
# Tailscale Ingresses never get an address here: Argo CD would keep them Progressing forever
kubectl -n argocd patch cm argocd-cm --type merge \
  -p '{"data":{"resource.customizations.health.networking.k8s.io_Ingress":"hs = {}\nhs.status = \"Healthy\"\nreturn hs\n"}}'

apps=()
for f in kubernetes/applications/*.yaml; do
  name=$(yq .metadata.name "$f")
  [[ " $SKIP " == *" $name "* ]] && { echo "skip $name"; continue; }
  # Applications that live in this repository follow the commit under test, not main
  sha=$sha yq 'select(.spec.source.repoURL == "https://github.com/lcampit/zion.git").spec.source.targetRevision = strenv(sha)' "$f" \
    | kubectl apply -f -
  apps+=("$name")
done

end=$((SECONDS + DEADLINE))
for a in "${apps[@]}"; do
  for cond in '{.status.sync.status}=Synced' '{.status.health.status}=Healthy'; do
    left=$((end - SECONDS)); (( left > 0 )) || left=1
    kubectl -n argocd wait "app/$a" --for=jsonpath="$cond" --timeout="${left}s" \
      || { echo "FAILED: $a did not reach $cond"; dump; exit 1; }
  done
  echo "ok: $a is Synced and Healthy"
done
