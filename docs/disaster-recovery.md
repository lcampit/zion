# Disaster recovery

Rebuild the cluster from this repository on a fresh machine.

> Status: written from the procedure used to build the cluster; not yet exercised end to end.

## What lives outside git (keep it backed up)

| Item | Where |
| --- | --- |
| age private key (`~/.config/sops/age/keys.txt`) | password manager |
| Talos PKI (encrypted) (`talos/secrets.sops.yaml`) | password manager + offline copy |
| Kubernetes bootstrap secrets | password manager |
| Longhorn volume data | not backed up yet |
| Tailscale Auth key (Talos extension) | single use key, need to create a new one |
| Tailscale OAuth client of the operator (`client_id`, `client_secret`) | password manager; see [`tailscale.md`](tailscale.md) |

## Procedure

1. **Boot Talos.** Build an ISO for the schematic ID and Talos version
in `talos/all/installer.yaml` from <https://factory.talos.dev> and
boot the machine from it.

2. **Restore the secrets and tools.**

    ```sh
    mkdir -p ~/.config/sops/age && cp <backup>/keys.txt ~/.config/sops/age/keys.txt
    cp <backup>/secrets.sops.yaml talos/secrets.sops.yaml
    mise install
    ```

3. **Render and apply the machine config.** The first apply happens
in maintenance mode, hence `--insecure`:

    ```sh
    just build 
    talosctl apply-config --insecure -n <node-ip> -f talos/_out/<node>.yaml
    ```

4. **Bootstrap etcd, once, on one control plane node.**

    ```sh
    talosctl bootstrap -n <node-ip> -e <node-ip>
    just health 
    just kubeconfig <node>
    ```

5. **Hand control to ArgoCD.**

    ```sh
    just bootstrap
    ```

6. **Recreate the Kubernetes secrets.** (values from the password manager). ArgoCD
creates the namespaces; the pods wait until the Secrets exist:

    ```sh
    kubectl -n <namespace> create secret generic <secret-name> --from-literal=<key>=<value> ...
    ```

    This includes `operator-oauth` in the `tailscale` namespace (keys `client_id` and `client_secret`, see
    [`tailscale.md`](tailscale.md)). Until it exists the Tailscale operator does not start and Argo CD is reachable only with
    `kubectl port-forward`.
