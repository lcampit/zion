# Tailscale

Two separate pieces, both reachable only from the tailnet:

| Piece | What it does | Where |
| --- | --- | --- |
| Talos extension on the node | access to the node and the Kubernetes API (subnet router for the node and VIP addresses) | `talos/all/tailscale.yaml`, `talos/nodes/*/tailscale.yaml`; a single use auth key |
| Kubernetes operator | publishes `Ingress` objects with `ingressClassName: tailscale` (Argo CD, Karakeep) as devices of the tailnet | `kubernetes/applications/tailscale-operator.yaml` |

The operator runs from the official chart, pinned in the Application and updated by Renovate. Its namespace is `privileged` for the pods
that carry the traffic (the label is part of the Application).

## Credentials of the operator

The operator authenticates with an OAuth client, kept in the `operator-oauth` Secret of the `tailscale` namespace (keys `client_id` and
`client_secret`). It is never in git (decision 4): it is created by hand, from the password manager.

Create the client in the Tailscale admin console (Settings, OAuth clients) with the scopes *Devices: Core* and *Auth Keys*, both
write, and the tag `tag:k8s-operator`. Then:

```sh
kubectl -n tailscale create secret generic operator-oauth \
  --from-literal=client_id=<client id> --from-literal=client_secret=<client secret>
```

### Rotating the credentials

1. Create a new OAuth client with the same scopes and tag.
2. Replace the Secret, then restart the operator:

    ```sh
    kubectl -n tailscale create secret generic operator-oauth --from-literal=client_id=<id> --from-literal=client_secret=<secret> \
      --dry-run=client -o yaml | kubectl apply -f -
    kubectl -n tailscale rollout restart deploy/operator
    ```

3. Check that the operator is ready (`kubectl -n tailscale logs deploy/operator`) and that Argo CD and Karakeep still answer.
4. Revoke the old client in the console and update the password manager.

The proxies keep their own state in Secrets (`operator`, `ts-*`): a restart of the operator does not interrupt them.

## Access policy

Applied by hand in the console (Access controls). The pairing to keep:

```json
"tagOwners": {
  "tag:k8s-operator": ["<admins>"],
  "tag:k8s":          ["tag:k8s-operator"]
},
"grants": [
  { "src": ["<your user or group>"], "dst": ["tag:k8s"], "ip": ["*"] }
]
```

Review that only the intended users and devices reach `tag:k8s`, and that `tag:k8s` itself has no grant towards other devices.
Written from the structure of the Tailscale policy file: check the syntax against its documentation before saving.

## After a rebuild

The state of the proxies is in the cluster, so a rebuilt cluster registers them as new devices. Delete the old devices (`argocd`,
`karakeep`) from the admin console first, or the new ones get a numeric suffix.

## What the CI does not see

The image of the proxies is chosen by the operator and given to it as an environment variable: the `images` check, which reads `image:`
fields and fully qualified references, does not cover it.
