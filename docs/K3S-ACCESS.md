# k3s — using a cluster (kubectl, k9s)

This document explains how to connect to a k3s cluster of the homelab and use it
day to day with **kubectl** and **k9s**. It applies to every cluster
(`k3s-priv-01`, `k3s-pub-01`, `k3s-cloud-01`). Architecture:
[INFRA.md](../INFRA.md) (« Layers 4 and 5: k3s + Flux + Helm »). Backups:
[K3S-BACKUP.md](./K3S-BACKUP.md).

> Status: k3s runs on `k3s-priv-01`, network isolation validated; Flux applies
> `kubernetes/clusters/private` (first app: it-tools).

## Rule: Git first

Cluster objects are managed by **Flux** from `kubernetes/`. kubectl and k9s are
for **looking and troubleshooting**, not for changing things:

| Action                                                     | How                                          |
| ---------------------------------------------------------- | -------------------------------------------- |
| Read (pods, logs, events, resources)                       | kubectl, k9s                                 |
| Troubleshoot (shell in a pod, port-forward, restart a pod) | kubectl, k9s                                 |
| Change an app, a config, a secret                          | **commit in `kubernetes/`**, Flux applies it |

A `kubectl edit` or `kubectl apply` on an object managed by Flux is overwritten
at the next Flux run (a few minutes). k9s is therefore started read-only by
default (`--readonly`, see below).

## Prerequisites

- **Tools** on the admin workstation: `kubectl`, `kubectx`/`kubens`, `k9s`,
  `helm`, installed by home-manager
  (`modules/home-manager/term/development/aws.nix`, imported by
  `users/badele/dev.nix`); `kubectl` and `flux` are also in the devshell. zsh
  aliases: `k` = `kubectl`, `kcc` = current context, `h` = `helm`.
- **Network**: the k3s API listens on port **6443** of the node IP. Only the
  admin workstation may reach it: Mikrotik rule (badxps → 6443) and NixOS
  firewall of the node (`adminSources`). See the machine sheet
  (`machines/<node>/README.md`, « Network access »).
- **Root SSH** on the node (to fetch the kubeconfig).

## Getting access (kubeconfig)

k3s writes an administrator kubeconfig on the node
(`/etc/rancher/k3s/k3s.yaml`). The recipe copies it to the workstation:

```bash
just k3s-kubeconfig k3s-priv-01
# → ~/.kube/k3s-priv-01.yml (mode 0600), context "k3s-priv-01"
```

It replaces the address `127.0.0.1` with the node IP, and the name `default`
(the same in every k3s) with the machine name, so that several clusters can live
side by side.

zsh automatically loads **all** the `~/.kube/*.yml` files into `KUBECONFIG`:
open a new shell, then

```bash
kubectl config get-contexts           # one context per cluster
kubectl --context k3s-priv-01 get nodes
```

### Kubeconfig security

- It is a full **cluster-admin** access (client certificate): never commit it,
  never copy it anywhere else than `~/.kube/` (mode 0600).
- It becomes invalid when the cluster is rebuilt (new CA): run
  `just k3s-kubeconfig <node>` again.
- The client certificate is valid for one year; k3s renews it when it restarts
  within the 90 days before expiry. After a renewal, run the recipe again.
- Workstation lost or stolen: rotate the cluster certificates
  (`k3s certificate rotate` on the node, to be validated), then fetch a new
  kubeconfig.

## kubectl

### Choosing the cluster and the namespace

```bash
kubectx                      # list the contexts; kubectx k3s-priv-01 to switch
kcc                          # current context
kubens                       # list the namespaces; kubens monitoring to switch
k --context k3s-pub-01 …     # one command on another cluster, without switching
```

The prompt (Starship, `users/badele/base.nix`) always shows the current context:
`⎈ k3s-priv-01 (namespace)` in blue, in **red** for an exposed cluster
(`k3s-pub-*`). Look at it before any command that changes something.

### Looking

```bash
k get nodes -o wide
k get pods -A                          # all namespaces
k get pods -n <ns> -o wide             # pod IP (10.42.x) and node
k get all -n <ns>
k describe pod <pod> -n <ns>           # state, events, reason of a failure
k get events -A --sort-by=.lastTimestamp | tail -30
k top nodes ; k top pods -A            # CPU/RAM (metrics-server, provided by k3s)
```

### Logs

```bash
k logs <pod> -n <ns>                   # -f to follow, --previous after a crash
k logs deploy/<name> -n <ns> -f        # the pod of a deployment, without knowing its name
k logs <pod> -n <ns> -c <container>    # pod with several containers
```

### Troubleshooting

```bash
k exec -it <pod> -n <ns> -- sh                      # shell in the pod
k port-forward -n <ns> svc/<service> 8080:80        # http://localhost:8080 without the ingress
k rollout restart deploy/<name> -n <ns>             # restart the pods (the object does not change: Flux does not undo it)
k delete pod <pod> -n <ns>                          # the pod is recreated by its deployment
```

### Flux

Flux applies the cluster folder in `kubernetes/clusters/` (option `flux` of the
[k3s](./features/k3s.md) feature). Managing it (layout, adding an app or a
secret, troubleshooting): [FLUX.md](./FLUX.md). The `flux` CLI is in the
devshell, with the same version as the Flux of the cluster (same nixpkgs), and
also on the node (`ssh root@<node> flux get all -A`):

```bash
flux check                                    # controllers and CRDs
flux get all -A                               # sources, Kustomizations, HelmReleases
flux reconcile kustomization flux-system --with-source   # apply the last commit now
```

With kubectl only:

```bash
k get kustomizations,helmreleases -A          # READY=True everywhere expected
k get gitrepositories -n flux-system          # last fetched commit
k describe kustomization <name> -n flux-system # reason of a failure
```

## k9s

Full-screen interface on top of kubectl: same contexts, same rights.

```bash
k9s --context k3s-priv-01 --readonly    # default: read-only
k9s --context k3s-priv-01               # when you need to act (delete a pod…)
```

| Key            | Action                                                                                                      |
| -------------- | ----------------------------------------------------------------------------------------------------------- |
| `:` + resource | go to a resource: `:pods`, `:deploy`, `:svc`, `:ingress`, `:pvc`, `:events`, `:ns`, `:ctx` (switch cluster) |
| `0`            | all namespaces                                                                                              |
| `/`            | filter the list                                                                                             |
| `Enter`        | go down (deploy → pods → containers); `Esc` to go back up                                                   |
| `d`            | describe                                                                                                    |
| `l`            | logs (`0`: whole history, `w`: line wrap)                                                                   |
| `s`            | shell in the container                                                                                      |
| `Shift-F`      | port-forward                                                                                                |
| `Ctrl-D`       | delete (disabled with `--readonly`)                                                                         |
| `e`            | edit (avoid: Flux overwrites)                                                                               |
| `?`            | all the keys                                                                                                |

## Emergency access (without the network)

If the API cannot be reached anymore (VM network, router, firewall): the Proxmox
console gives a root shell on the node, and k3s embeds kubectl.

```bash
ssh -t root@192.168.240.16 qm terminal <VM id>   # pve-01; Enter for the prompt, Ctrl+O to quit
# login root (password: clan vars get <node> user-password-root/user-password)
k3s kubectl get nodes
k3s kubectl get pods -A
```

## Troubleshooting

- **`dial tcp …:6443: i/o timeout`**: missing Mikrotik rule, or workstation IP
  missing from `adminSources` in the NixOS firewall of the node.
- **`connection refused`**: k3s is not listening; on the node,
  `systemctl status k3s` and `journalctl -u k3s -e`.
- **`x509: certificate is valid for …, not …`**: the address used is not in the
  API certificate. Use the node IP (the one of the recipe), or add the name to
  `--tls-san` in the k3s module.
- **`Unauthorized`** or **`certificate signed by unknown authority`**: the
  kubeconfig predates a rebuild or a renewal; run `just k3s-kubeconfig <node>`
  again.
- **`kubectl config get-contexts` is empty**: no `~/.kube/*.yml`, or shell
  opened before the recipe (open a new shell).
