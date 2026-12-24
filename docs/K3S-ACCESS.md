# k3s — utiliser un cluster (kubectl, k9s)

Ce document explique comment se connecter à un cluster k3s du homelab et
l'utiliser au quotidien avec **kubectl** et **k9s**. Il vaut pour tous les
clusters (`k3s-priv-01`, `k3s-pub-01`, `k3s-cloud-01`). Architecture :
[INFRA.md](../INFRA.md) (« Couche 3 : k3s + Flux + Helm »). Sauvegardes :
[K3S-BACKUP.md](./K3S-BACKUP.md).

> Statut : k3s tourne sur `k3s-priv-01` ; l'isolation réseau et Flux sont à
> valider.

## Règle : Git d'abord

Les objets du cluster sont gérés par **Flux** depuis `kubernetes/`. kubectl et
k9s servent à **regarder et dépanner**, pas à modifier :

| Action | Comment |
|---|---|
| Lire (pods, logs, événements, ressources) | kubectl, k9s |
| Dépanner (shell dans un pod, port-forward, redémarrer un pod) | kubectl, k9s |
| Changer une appli, une config, un secret | **commit dans `kubernetes/`**, Flux applique |

Un `kubectl edit` ou `kubectl apply` sur un objet géré par Flux est écrasé au
prochain passage de Flux (quelques minutes). k9s se lance donc en lecture seule
par défaut (`--readonly`, voir plus bas).

## Prérequis

- **Outils** sur le poste d'admin : `kubectl`, `kubectx`/`kubens`, `k9s`,
  `helm`, installés par home-manager
  (`modules/home-manager/term/development/aws.nix`, importé par
  `users/badele/dev.nix`). Alias zsh : `k` = `kubectl`, `kcc` = contexte
  courant, `h` = `helm`.
- **Réseau** : l'API k3s écoute sur le port **6443** de l'IP du nœud. Seul le
  poste d'admin y a droit : règle du Mikrotik (badxps → 6443) et pare-feu NixOS
  du nœud (`adminSources`). Voir la fiche de la machine
  (`machines/<nœud>/README.md`, « Network access »).
- **SSH root** sur le nœud (pour récupérer le kubeconfig).

## Récupérer l'accès (kubeconfig)

k3s écrit un kubeconfig administrateur sur le nœud
(`/etc/rancher/k3s/k3s.yaml`). La recette le copie sur le poste :

```bash
just k3s-kubeconfig k3s-priv-01
# → ~/.kube/k3s-priv-01.yml (mode 0600), contexte "k3s-priv-01"
```

Elle remplace l'adresse `127.0.0.1` par l'IP du nœud, et le nom `default` (le
même dans tous les k3s) par le nom de la machine, pour pouvoir avoir plusieurs
clusters côte à côte.

zsh charge automatiquement **tous** les fichiers `~/.kube/*.yml` dans
`KUBECONFIG` : ouvrir un nouveau shell, puis

```bash
kubectl config get-contexts           # un contexte par cluster
kubectl --context k3s-priv-01 get nodes
```

### Sécurité du kubeconfig

- C'est un accès **cluster-admin** complet (certificat client) : ne jamais le
  commiter, ne pas le copier ailleurs que dans `~/.kube/` (mode 0600).
- Il devient invalide quand le cluster est reconstruit (nouvelle CA) : relancer
  `just k3s-kubeconfig <nœud>`.
- Le certificat client est valable un an ; k3s le renouvelle à son redémarrage
  dans les 90 jours qui précèdent l'expiration. Après un renouvellement,
  relancer la recette.
- Poste perdu ou volé : changer les certificats du cluster
  (`k3s certificate rotate` sur le nœud, à valider), puis récupérer un nouveau
  kubeconfig.

## kubectl

### Choisir le cluster et le namespace

```bash
kubectx                      # liste les contextes ; kubectx k3s-priv-01 pour changer
kcc                          # contexte courant
kubens                       # liste les namespaces ; kubens monitoring pour changer
k --context k3s-pub-01 …     # une commande sur un autre cluster, sans changer
```

Le prompt (Starship, `users/badele/base.nix`) affiche en permanence le
contexte courant : `⎈ k3s-priv-01 (namespace)` en bleu, en **rouge** pour un
cluster exposé (`k3s-pub-*`). Le regarder avant toute commande qui modifie
quelque chose.

### Regarder

```bash
k get nodes -o wide
k get pods -A                          # tous les namespaces
k get pods -n <ns> -o wide             # IP du pod (10.42.x) et nœud
k get all -n <ns>
k describe pod <pod> -n <ns>           # état, événements, raison d'un échec
k get events -A --sort-by=.lastTimestamp | tail -30
k top nodes ; k top pods -A            # CPU/RAM (metrics-server, fourni par k3s)
```

### Logs

```bash
k logs <pod> -n <ns>                   # -f pour suivre, --previous après un crash
k logs deploy/<nom> -n <ns> -f         # le pod d'un déploiement, sans connaître son nom
k logs <pod> -n <ns> -c <conteneur>    # pod à plusieurs conteneurs
```

### Dépanner

```bash
k exec -it <pod> -n <ns> -- sh                      # shell dans le pod
k port-forward -n <ns> svc/<service> 8080:80        # http://localhost:8080 sans passer par l'ingress
k rollout restart deploy/<nom> -n <ns>              # redémarre les pods (l'objet ne change pas : Flux ne le défait pas)
k delete pod <pod> -n <ns>                          # le pod est recréé par son déploiement
```

### Flux

Flux applique le dossier du cluster dans `kubernetes/clusters/` (option
`flux` de la feature [k3s](./features/k3s.md)). Le CLI `flux` est installé sur
le nœud (`ssh root@<nœud> flux get all -A`), pas encore sur le poste. Avec
kubectl :

```bash
k get kustomizations,helmreleases -A          # READY=True partout attendu
k get gitrepositories -n flux-system          # dernier commit récupéré
k describe kustomization <nom> -n flux-system # raison d'un échec
```

## k9s

Interface plein écran au-dessus de kubectl : mêmes contextes, mêmes droits.

```bash
k9s --context k3s-priv-01 --readonly    # par défaut : lecture seule
k9s --context k3s-priv-01               # quand il faut agir (supprimer un pod…)
```

| Touche | Action |
|---|---|
| `:` + ressource | aller à une ressource : `:pods`, `:deploy`, `:svc`, `:ingress`, `:pvc`, `:events`, `:ns`, `:ctx` (changer de cluster) |
| `0` | tous les namespaces |
| `/` | filtrer la liste |
| `Entrée` | descendre (deploy → pods → conteneurs) ; `Échap` pour remonter |
| `d` | describe |
| `l` | logs (`0` : tout l'historique, `w` : retour à la ligne) |
| `s` | shell dans le conteneur |
| `Shift-F` | port-forward |
| `Ctrl-D` | supprimer (désactivé en `--readonly`) |
| `e` | éditer (à éviter : Flux écrase) |
| `?` | toutes les touches |

## Accès de secours (sans le réseau)

Si l'API n'est plus joignable (réseau de la VM, routeur, pare-feu) : la console
Proxmox donne un shell root sur le nœud, et k3s y embarque kubectl.

```bash
ssh -t root@192.168.240.16 qm terminal <id de la VM>   # pve-01 ; Entrée pour l'invite, Ctrl+O pour quitter
# login root (mot de passe : clan vars get <nœud> user-password-root/user-password)
k3s kubectl get nodes
k3s kubectl get pods -A
```

## Dépannage

- **`dial tcp …:6443: i/o timeout`** : règle du Mikrotik manquante, ou IP du
  poste absente de `adminSources` dans le pare-feu NixOS du nœud.
- **`connection refused`** : k3s n'écoute pas ; sur le nœud,
  `systemctl status k3s` et `journalctl -u k3s -e`.
- **`x509: certificate is valid for …, not …`** : l'adresse utilisée n'est pas
  dans le certificat de l'API. Utiliser l'IP du nœud (celle de la recette), ou
  ajouter le nom à `--tls-san` dans le module k3s.
- **`Unauthorized`** ou **`certificate signed by unknown authority`** : le
  kubeconfig date d'avant une reconstruction ou un renouvellement ; relancer
  `just k3s-kubeconfig <nœud>`.
- **`kubectl config get-contexts` est vide** : aucun `~/.kube/*.yml`, ou shell
  ouvert avant la recette (ouvrir un nouveau shell).
