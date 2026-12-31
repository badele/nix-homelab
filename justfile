#!/usr/bin/env just -f

# NOTE: If you would like test your recipe, you can sur just --dry-run xxx

set export

SSHPASS := "nixosusb"

# This help
@help:
    just -l -u

###############################################################################
# Installer
###############################################################################
# Create an
[group('clan')]
@create-bootable-usb-installer USBDISK KEYMAP="us" LANGUAGE="en_US.UTF8":
    ssh-add -L > /tmp/clan-yubikey.pub
    clan flash write --flake git+https://git.clan.lol/clan/clan-core \
    --ssh-pubkey /tmp/clan-yubikey.pub \
    --keymap fr \
    --language fr_FR.UTF-8 \
    --disk main ${USBDISK} \
    flash-installer

# Add new machine
[group('clan')]
@machine-add MACHINE:
    clan machines create {{MACHINE}}
    git add machines/{{MACHINE}}

# Get disk ID
[group('clan')]
@machine-get-disk-id HOST PORT="22":
    ssh root@{{HOST}} -p {{PORT}} -o StrictHostKeychecking=no lsblk --output NAME,ID-LINK,FSTYPE,SIZE,MOUNTPOINT

# Update machines (multiple hosts can be updated by space separated list)
[group('clan')]
@machine-update +HOST:
    clan machines update {{HOST}}

# Update current machine (local machine)
[group('clan')]
@local-update :
    just machine-update "$(hostname)"


# Get clan vars
[group('admin')]
@clan-vars-get HOST VARNAME:
    clan vars get {{HOST}} {{VARNAME}}

# Rebuild the devshell (.envrc: use flake) from scratch, after a change of flakes/shells (new tool)
[group('admin')]
direnv-reload:
    rm -rf .direnv
    direnv reload

###############################################################################
# Proxmox
###############################################################################

# Set (sops-encrypted) the root password of NODE (password + hash) for the Proxmox auto-installer
# Leave the prompt empty to generate a random password.
[group('proxmox')]
pve-set-root-password NODE:
    #!/usr/bin/env bash
    set -euo pipefail
    secrets="infra/proxmox/nodes/{{NODE}}/secrets.sops.yaml"
    [ -d "$(dirname "$secrets")" ] || { echo "error: infra/proxmox/nodes/{{NODE}}/ not found" >&2; exit 1; }

    read -rsp "Root password for {{NODE}} (empty = generate): " pw; echo
    if [ -z "$pw" ]; then
      pw="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)"
      echo "Generated password (also stored in $secrets)."
    else
      read -rsp "Confirm: " pw2; echo
      [ "$pw" = "$pw2" ] || { echo "error: passwords do not match" >&2; exit 1; }
    fi
    hash="$(printf '%s' "$pw" | openssl passwd -6 -stdin)"

    if [ -f "$secrets" ]; then
      # Update only these keys: keep the others (e.g. tofu_api_token, written by Ansible)
      json() { jq -Rn --arg v "$1" '$v'; }
      sops set "$secrets" '["root_password"]' "$(json "$pw")"
      sops set "$secrets" '["root_password_hash"]' "$(json "$hash")"
    else
      # YAML single-quoted strings: escape ' as ''
      q() { printf "'%s'" "${1//\'/\'\'}"; }
      printf 'root_password: %s\nroot_password_hash: %s\n' "$(q "$pw")" "$(q "$hash")" \
        | sops --encrypt --filename-override "$secrets" \
            --input-type yaml --output-type yaml /dev/stdin \
        > "$secrets"
    fi
    echo "$secrets updated (show it with: just pve-decrypt {{NODE}})"

# Set (sops-encrypted) the passphrase of the encrypted ZFS dataset of NODE (rpool/encrypted, role zfs_encryption)
# Leave the prompt empty to generate a random one. Only before the dataset exists: afterwards, see docs/PROXMOX.md.
[group('proxmox')]
pve-set-zfs-passphrase NODE:
    #!/usr/bin/env bash
    set -euo pipefail
    secrets="infra/proxmox/nodes/{{NODE}}/secrets.sops.yaml"
    [ -f "$secrets" ] || { echo "error: $secrets not found, run: just pve-set-root-password {{NODE}}" >&2; exit 1; }
    if sops --decrypt --extract '["zfs_passphrase"]' "$secrets" >/dev/null 2>&1; then
      # Changing it here would lock the dataset out: zfs change-key first (docs/PROXMOX.md)
      echo "error: zfs_passphrase already set in $secrets" >&2; exit 1
    fi
    read -rsp "ZFS passphrase for {{NODE}} (empty = generate, 8 chars min): " pw; echo
    if [ -z "$pw" ]; then
      pw="$(openssl rand -base64 32 | tr -d '/+=' | cut -c1-32)"
      echo "Generated passphrase (stored in $secrets, typed only for a manual unlock)."
    else
      [ "${#pw}" -ge 8 ] || { echo "error: 8 characters minimum (ZFS)" >&2; exit 1; }
      read -rsp "Confirm: " pw2; echo
      [ "$pw" = "$pw2" ] || { echo "error: passphrases do not match" >&2; exit 1; }
    fi
    sops set "$secrets" '["zfs_passphrase"]' "$(jq -Rn --arg v "$pw" '$v')"
    echo "$secrets updated (show it with: just pve-decrypt {{NODE}})"

# Unlock the encrypted ZFS dataset of NODE when Tang was down at boot, then start
# its onboot guests. The passphrase goes from sops to the node on stdin (never shown)
[group('proxmox')]
pve-unlock NODE:
    #!/usr/bin/env bash
    set -euo pipefail
    host="$(cd infra/proxmox/ansible && ansible-inventory --host {{NODE}} | jq -r .ansible_host)"
    sops --decrypt --extract '["zfs_passphrase"]' infra/proxmox/nodes/{{NODE}}/secrets.sops.yaml \
      | ssh root@"$host" /usr/local/sbin/pve-zfs-unlock

# Show the decrypted secrets of NODE
[group('proxmox')]
@pve-decrypt NODE:
    sops --decrypt infra/proxmox/nodes/{{NODE}}/secrets.sops.yaml

# Edit the secrets of NODE (decrypted in $EDITOR, re-encrypted on save)
[group('proxmox')]
@pve-edit-secrets NODE:
    sops infra/proxmox/nodes/{{NODE}}/secrets.sops.yaml

# Download the official Proxmox VE ISO into infra/proxmox/build/iso/ (checked
# against SHA256SUMS) and print its path. VERSION: 9.3 (latest 9.3-N) or 9.3-1
[doc('Download the official Proxmox VE ISO VERSION (9.3 = latest 9.3-N, or 9.3-1)')]
[group('proxmox')]
pve-download-iso VERSION:
    #!/usr/bin/env bash
    set -euo pipefail
    base="https://enterprise.proxmox.com/iso"
    dir="infra/proxmox/build/iso"
    mkdir -p "$dir"
    sums="$(curl -fsSL "$base/SHA256SUMS")"
    # amd64 ISO only (the arm64 ones end in -arm64.iso)
    case "{{VERSION}}" in
      *-*) name="proxmox-ve_{{VERSION}}.iso" ;;
      *) name="$(printf '%s\n' "$sums" | awk '{print $2}' \
           | { grep -E '^proxmox-ve_{{VERSION}}-[0-9]+\.iso$' || true; } | sort -V | tail -n1)" ;;
    esac
    sum="$(printf '%s\n' "$sums" | awk -v n="$name" '$2 == n {print $1}')"
    [ -n "$name" ] && [ -n "$sum" ] || { echo "error: no ISO for version {{VERSION}} in $base/SHA256SUMS" >&2; exit 1; }
    if ! echo "$sum  $dir/$name" | sha256sum --check --status 2>/dev/null; then
      echo "Downloading $base/$name" >&2
      curl -fL --continue-at - -o "$dir/$name" "$base/$name" >&2 || curl -fL -o "$dir/$name" "$base/$name" >&2
      echo "$sum  $dir/$name" | sha256sum --check --quiet >&2 \
        || { rm -f "$dir/$name"; echo "error: checksum mismatch, file removed" >&2; exit 1; }
    fi
    echo "$dir/$name"

# Build an unattended Proxmox VE ISO for NODE from the official ISO VERSION (9.3
# or 9.3-1, downloaded by pve-download-iso); records the version in infra/proxmox/versions.json
[doc('Build the unattended ISO of NODE from Proxmox VE VERSION (9.3 or 9.3-1)')]
[group('proxmox')]
pve-iso NODE VERSION:
    #!/usr/bin/env bash
    set -euo pipefail
    src="infra/proxmox/nodes/{{NODE}}"
    [ -d "$src" ] || { echo "error: $src not found" >&2; exit 1; }
    iso="$(realpath "$(just pve-download-iso "{{VERSION}}")")"
    isoversion="$(basename "$iso" .iso)"; isoversion="${isoversion#proxmox-ve_}"
    out="$PWD/infra/proxmox/build"
    mkdir -p "$out"
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT

    # Render answer.toml (secret lives only in the temp dir)
    secrets="$src/secrets.sops.yaml"
    [ -f "$secrets" ] || { echo "error: $secrets not found, run: just pve-set-root-password {{NODE}}" >&2; exit 1; }
    hash="$(sops --decrypt --extract '["root_password_hash"]' "$secrets")"
    sed "s|@ROOT_PASSWORD_HASH@|${hash}|" "$src/answer.toml.tmpl" > "$work/answer.toml"
    cp "$src/first-boot.sh" "$work/first-boot.sh"

    podman run --rm \
      -v "$work:/work:Z" -v "$iso:/iso/proxmox-ve.iso:ro,Z" -v "$out:/out:Z" \
      docker.io/library/debian:trixie bash -euc '
        apt-get update -qq && apt-get install -y -qq curl ca-certificates >/dev/null
        curl -fsSL -o /usr/share/keyrings/proxmox-archive-keyring.gpg \
          https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg
        printf "Types: deb\nURIs: http://download.proxmox.com/debian/pve\nSuites: trixie\nComponents: pve-no-subscription\nSigned-By: /usr/share/keyrings/proxmox-archive-keyring.gpg\n" \
          > /etc/apt/sources.list.d/pve.sources
        apt-get update -qq && apt-get install -y -qq proxmox-auto-install-assistant xorriso >/dev/null
        proxmox-auto-install-assistant validate-answer /work/answer.toml
        proxmox-auto-install-assistant prepare-iso /iso/proxmox-ve.iso \
          --fetch-from iso \
          --answer-file /work/answer.toml \
          --on-first-boot /work/first-boot.sh \
          --output /out/proxmox-ve-auto-{{NODE}}.iso
      '
    # Proxmox VE version shown in the docs (catalog/default.nix)
    versions="infra/proxmox/versions.json"
    jq --arg v "$isoversion" '.proxmox_ve = $v' "$versions" > "$work/versions.json"
    cp "$work/versions.json" "$versions"
    echo "ISO: $out/proxmox-ve-auto-{{NODE}}.iso (Proxmox VE $isoversion, contains the root hash: keep the USB key safe)"
    echo "$versions: proxmox_ve = $isoversion (commit it after the install)"

# Register the USB key allowed to be overwritten by pve-usb-write (stable /dev/disk/by-id name)
[group('proxmox')]
pve-usb-register:
    #!/usr/bin/env bash
    set -euo pipefail
    cd /dev/disk/by-id
    lsblk --nodeps --output NAME,TRAN,SIZE,MODEL | grep -E 'NAME|usb'
    select key in $(ls usb-* | grep -v part); do
      echo "$key" > "{{justfile_directory()}}/infra/proxmox/.usbkey-id"
      echo "Registered: $key"
      break
    done

# Write the unattended ISO of NODE to the registered USB key (see pve-usb-register)
[group('proxmox')]
pve-usb-write NODE:
    #!/usr/bin/env bash
    set -euo pipefail
    iso="infra/proxmox/build/proxmox-ve-auto-{{NODE}}.iso"
    idfile="infra/proxmox/.usbkey-id"
    [ -f "$iso" ] || { echo "error: $iso not found, run: just pve-iso {{NODE}} <version>" >&2; exit 1; }
    [ -f "$idfile" ] || { echo "error: no registered key, run: just pve-usb-register" >&2; exit 1; }
    id="$(cat "$idfile")"
    link="/dev/disk/by-id/$id"
    [ -e "$link" ] || { echo "error: registered key not plugged in ($id)" >&2; exit 1; }
    dev="$(readlink -f "$link")"

    # Safety checks: whole disk, USB transport, removable, not a system disk
    [ "$(lsblk -dno TYPE "$dev")" = "disk" ] || { echo "error: $dev is not a whole disk" >&2; exit 1; }
    [ "$(lsblk -dno TRAN "$dev" | xargs)" = "usb" ] || { echo "error: $dev is not a USB device" >&2; exit 1; }
    [ "$(lsblk -dno RM "$dev" | xargs)" = "1" ] || { echo "error: $dev is not removable" >&2; exit 1; }
    if lsblk -no MOUNTPOINTS "$dev" | grep -qE '^/(boot|home|nix)?$'; then
      echo "error: $dev holds a system mount point" >&2; exit 1
    fi

    echo "ISO : $iso ($(du -h "$iso" | cut -f1))"
    echo "Key : $id"
    lsblk -o NAME,SIZE,MODEL,MOUNTPOINTS "$dev"
    echo "ALL DATA ON $dev WILL BE ERASED."
    read -rp "Type the node name ({{NODE}}) to confirm: " answer
    [ "$answer" = "{{NODE}}" ] || { echo "aborted" >&2; exit 1; }

    # Unmount any mounted partition of the key
    lsblk -lnpo NAME,MOUNTPOINTS "$dev" | awk 'NF>1 {print $1}' | xargs -r -n1 sudo umount
    sudo dd if="$iso" of="$dev" bs=4M status=progress oflag=sync conv=fsync
    sync
    echo "Done: $id is ready to boot {{NODE}}."

# Test the unattended ISO of NODE in a local QEMU VM (NVMe disk + node MAC)
[group('proxmox')]
pve-iso-test NODE MAC="4c:ea:41:6a:9a:d1":
    #!/usr/bin/env bash
    set -euo pipefail
    build="infra/proxmox/build"
    # Bootstrap IP of the node (from answer.toml.tmpl), reproduced by QEMU's NAT network
    ip="$(sed -n 's|^cidr *= *"\([0-9.]*\)/.*|\1|p' infra/proxmox/nodes/{{NODE}}/answer.toml.tmpl)"
    echo "VM: https://127.0.0.1:8006  |  ssh -p 2222 root@127.0.0.1   (guest $ip)"
    [ -f "$build/{{NODE}}-test.qcow2" ] || nix shell nixpkgs#qemu -c qemu-img create -f qcow2 "$build/{{NODE}}-test.qcow2" 64G
    nix shell nixpkgs#qemu -c bash -c '
      share="$(dirname "$(readlink -f "$(command -v qemu-system-x86_64)")")/../share/qemu"
      # UEFI firmware goes in pflash (code read-only + writable copy of the NVRAM vars)
      vars='"$build/{{NODE}}-test-vars.fd"'
      [ -f "$vars" ] || install -m 0644 "$share/edk2-i386-vars.fd" "$vars"
      qemu-system-x86_64 -machine q35 -enable-kvm -cpu host -smp 4 -m 8192 \
        -drive if=pflash,format=raw,readonly=on,file="$share/edk2-x86_64-code.fd" \
        -drive if=pflash,format=raw,file="$vars" \
        -drive file='"$build/{{NODE}}-test.qcow2"',if=none,id=nvm -device nvme,serial=pvetest,drive=nvm \
        -cdrom '"$build/proxmox-ve-auto-{{NODE}}.iso"' -boot once=d \
        -netdev user,id=n0,net=192.168.254.0/24,host=192.168.254.254,dns=192.168.254.1,hostfwd=tcp:127.0.0.1:8006-'"$ip"':8006,hostfwd=tcp:127.0.0.1:2222-'"$ip"':22 \
        -device virtio-net-pci,netdev=n0,mac={{MAC}}
    '

# Configure Proxmox NODE with Ansible (packages, smartd, ZFS ARC, OpenTofu token, GPU)
# Dry run first: just pve-configure pve-01 --check --diff
[group('proxmox')]
pve-configure NODE *ARGS:
    cd infra/proxmox/ansible && ansible-playbook site.yml --limit {{NODE}} {{ARGS}}

# Upgrade Proxmox NODE (apt dist-upgrade) and reboot it if needed (stops its VMs)
# No reboot: just pve-upgrade <node> -e pve_upgrade_reboot=false
[group('proxmox')]
pve-upgrade NODE *ARGS:
    cd infra/proxmox/ansible && ansible-playbook site.yml --limit {{NODE}} --tags upgrade {{ARGS}}

###############################################################################
# OpenTofu (infra/tofu/<hoster>)
###############################################################################

# OpenTofu for HOSTER (folder infra/tofu/<HOSTER>, e.g. proxmox), with its secrets
#   plan [args]  plan saved to tfplan: read it (args as-is, e.g. -replace='proxmox_virtual_environment_vm.nixos["<vm>"]')
#   apply        apply exactly that tfplan, then delete it; commit terraform.tfstate
#   <other>      passed as-is: output vms, state list, show…
[doc('OpenTofu in infra/tofu/HOSTER: plan [args] | apply | output, state list…')]
[group('tofu')]
[positional-arguments]
tofu HOSTER CMD *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    shift 2
    cd infra/tofu/{{HOSTER}} && . ./env.sh
    tofu init -input=false >/dev/null
    case "{{CMD}}" in
      plan)
        tofu plan -input=false -out=tfplan "$@" ;;
      apply)
        [ $# -eq 0 ] || { echo "error: apply takes no argument, put them on: just tofu {{HOSTER}} plan …" >&2; exit 1; }
        [ -f tfplan ] || { echo "error: no tfplan, run: just tofu {{HOSTER}} plan" >&2; exit 1; }
        tofu apply -input=false tfplan && rm -f tfplan
        echo "now commit infra/tofu/{{HOSTER}}/terraform.tfstate (encrypted)" ;;
      destroy)
        echo "error: use: just tofu {{HOSTER}} plan -destroy, then apply" >&2; exit 1 ;;
      *)
        tofu "{{CMD}}" "$@" ;;
    esac

# New state encryption passphrase for HOSTER: the state is decrypted with the old
# one and encrypted again with the new one (clear state in RAM only, /dev/shm).
# Then commit secrets.sops.yaml and terraform.tfstate.
[group('tofu')]
tofu-rotate-passphrase HOSTER:
    #!/usr/bin/env bash
    set -euo pipefail
    cd infra/tofu/{{HOSTER}}
    [ -z "$(git status --porcelain terraform.tfstate secrets.sops.yaml)" ] \
      || { echo "error: commit terraform.tfstate and secrets.sops.yaml first" >&2; exit 1; }
    old="$(sops -d --extract '["state_passphrase"]' secrets.sops.yaml)"
    new="$(openssl rand -base64 48 | tr -d '\n')"
    TF_VAR_state_passphrase="$old" tofu init -input=false >/dev/null
    umask 077
    tmp="$(mktemp -p /dev/shm tofu-state.XXXXXX)"
    trap 'rm -f "$tmp"' EXIT
    TF_VAR_state_passphrase="$old" tofu state pull > "$tmp"
    [ -s "$tmp" ] || { echo "error: empty state" >&2; exit 1; }
    # The old encrypted state stays aside until the new one is checked
    mv terraform.tfstate .terraform/state-before-rotation
    restore() {
      mv -f .terraform/state-before-rotation terraform.tfstate
      echo "error: rotation failed, state and passphrase unchanged" >&2
      exit 1
    }
    TF_VAR_state_passphrase="$new" tofu state push "$tmp" || restore
    TF_VAR_state_passphrase="$new" tofu state list >/dev/null || restore
    sops set secrets.sops.yaml '["state_passphrase"]' "$(jq -Rn --arg v "$new" '$v')" || restore
    rm -f .terraform/state-before-rotation tfplan terraform.tfstate.backup
    echo "state encrypted with the new passphrase; check with: just tofu {{HOSTER}} plan (No changes)"
    echo "then commit infra/tofu/{{HOSTER}}/secrets.sops.yaml and terraform.tfstate"

###############################################################################
# k3s
###############################################################################

# Fetch the admin kubeconfig of the k3s node MACHINE into ~/.kube/MACHINE.yml (context MACHINE)
[group('k3s')]
k3s-kubeconfig MACHINE:
    #!/usr/bin/env bash
    set -euo pipefail
    ip="$(nix eval --raw .#nixosConfigurations.{{MACHINE}}.config.homelab.host.address)"
    out="$HOME/.kube/{{MACHINE}}.yml"
    install -d -m 0700 "$HOME/.kube"
    ssh "root@$ip" test -f /etc/rancher/k3s/k3s.yaml || {
      echo "error: no /etc/rancher/k3s/k3s.yaml on {{MACHINE}} ($ip): k3s is not installed or has never started (systemctl status k3s)" >&2
      exit 1
    }
    trap 'rm -f "$out.tmp"' EXIT
    # k3s names everything "default" and points to 127.0.0.1: rename to the
    # machine and point to its address, so several clusters can be merged
    ssh "root@$ip" cat /etc/rancher/k3s/k3s.yaml \
      | sed -e "s|https://127.0.0.1:6443|https://$ip:6443|" \
            -e "s|^\([ -]*\)name: default$|\1name: {{MACHINE}}|" \
            -e "s|^\(\s*\)cluster: default$|\1cluster: {{MACHINE}}|" \
            -e "s|^\(\s*\)user: default$|\1user: {{MACHINE}}|" \
            -e "s|^current-context: default$|current-context: {{MACHINE}}|" \
      > "$out.tmp"
    chmod 0600 "$out.tmp" && mv "$out.tmp" "$out"
    echo "$out written (cluster-admin, keep it private). Open a new shell, then: kubectl --context {{MACHINE}} get nodes"

# Check the Kubernetes apps without a cluster: instance names <app>-<NN>, options of the features (options.yaml)
[group('k3s')]
k8s-check:
    python3 scripts/k8s_check_instances.py kubernetes

# Live state of Flux on cluster CONTEXT: Kustomizations and HelmReleases (Ctrl+C to quit)
[group('k3s')]
flux-status CONTEXT="k3s-priv-01":
    watch -n 2 -t "flux --context {{CONTEXT}} get kustomizations; echo; flux --context {{CONTEXT}} get helmreleases -A"

# Apply the last commit of GitHub now (Kustomization KS, with its Git source), instead of waiting for the interval
[group('k3s')]
flux-reconcile KS="flux-system" CONTEXT="k3s-priv-01":
    flux --context {{CONTEXT}} reconcile kustomization {{KS}} -n flux-system --with-source

# Stop Flux from applying Kustomization KS (manual change in the cluster); undo with flux-resume
[group('k3s')]
flux-suspend KS CONTEXT="k3s-priv-01":
    flux --context {{CONTEXT}} suspend kustomization {{KS}} -n flux-system

# Let Flux apply Kustomization KS again (and apply it now)
[group('k3s')]
flux-resume KS CONTEXT="k3s-priv-01":
    flux --context {{CONTEXT}} resume kustomization {{KS}} -n flux-system

# When Flux fetches main next on cluster MACHINE, and whether it already runs the last commit of GitHub
[group('k3s')]
flux-next MACHINE="k3s-priv-01":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in kubectl jq git; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    k() { kubectl --context "{{MACHINE}}" -n flux-system "$@"; }
    seconds() {  # Go duration of the interval: 30s, 5m, 1h
      case "$1" in
        *h) echo $(( ${1%h} * 3600 )) ;; *m) echo $(( ${1%m} * 60 )) ;; *s) echo "${1%s}" ;;
        *) echo "error: interval $1 not supported" >&2; exit 1 ;;
      esac
    }
    repo="$(k get gitrepository flux-system -o json)"
    interval="$(jq -r .spec.interval <<<"$repo")"
    branch="$(jq -r .spec.ref.branch <<<"$repo")"
    revision="$(jq -r '.status.artifact.revision | sub(".*:"; "")' <<<"$repo")"
    # Last fetch: a log line at each check of GitHub, with or without a new
    # commit (status.artifact only changes on a new commit)
    pod="$(k get pods -l app=source-controller --field-selector=status.phase=Running -o name | head -1)"
    last="$(k logs "$pod" --since=24h \
      | jq -rR 'fromjson? | select(.GitRepository.name? == "flux-system" and (.msg | test("no changes|stored artifact"))) | .ts' \
      | tail -1)"
    [ -n "$last" ] || { echo "error: no fetch of flux-system in the logs of $pod (24h)" >&2; exit 1; }
    now="$(date +%s)"; last_s="$(date -d "$last" +%s)"
    next_s=$(( last_s + $(seconds "$interval") ))
    remote="$(git ls-remote "$(jq -r .spec.url <<<"$repo")" "refs/heads/$branch" | cut -f1)"
    echo "GitRepository flux-system ($branch, every $interval)"
    echo "  last fetch  $(date -d "@$last_s" +%T) ($(( now - last_s ))s ago)"
    if [ "$next_s" -gt "$now" ]; then
      echo "  next fetch  in $(( next_s - now ))s ($(date -d "@$next_s" +%T))"
    else
      echo "  next fetch  now (overdue by $(( now - next_s ))s)"
    fi
    echo "  cluster     ${revision:0:7}"
    if [ "$remote" = "$revision" ]; then
      echo "  GitHub      ${remote:0:7}  up to date"
    else
      echo "  GitHub      ${remote:0:7}  not fetched yet: wait, or flux reconcile source git flux-system"
    fi
    echo "Kustomizations (applied as soon as a new commit is fetched)"
    k get kustomizations -o json | jq -r '.items[] | "  \(.metadata.name | . + " " * (14 - length)) \((.status.lastAppliedRevision // "-") | sub(".*:"; "") | .[0:7])  \([.status.conditions[]? | select(.type == "Ready") | .status][0] | if . == "True" then "Ready" else "not Ready" end)"'

# Make cluster CONTEXT follow BRANCH of GitHub, to test an app before merging (back with BRANCH=main); without BRANCH: show the branch it follows
[group('k3s')]
flux-branch BRANCH="" CONTEXT="k3s-priv-01":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in kubectl flux jq git; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    k() { kubectl --context "{{CONTEXT}}" -n flux-system "$@"; }
    repo="$(k get gitrepository flux-system -o json)"
    url="$(jq -r .spec.url <<<"$repo")"
    current="$(jq -r .spec.ref.branch <<<"$repo")"
    revision="$(jq -r '(.status.artifact.revision // "-") | sub(".*:"; "") | .[0:7]' <<<"$repo")"
    branch="{{BRANCH}}"
    if [ -z "$branch" ]; then
      echo "{{CONTEXT}} follows $current ($revision)"
      exit 0
    fi
    remote="$(git ls-remote "$url" "refs/heads/$branch" | cut -f1)"
    [ -n "$remote" ] || { echo "error: no branch $branch on GitHub, push it first: git push -u origin $branch" >&2; exit 1; }
    local_rev="$(git rev-parse -q --verify "refs/heads/$branch" || true)"
    if [ -n "$local_rev" ] && [ "$local_rev" != "$remote" ]; then
      echo "warning: local $branch (${local_rev:0:7}) differs from GitHub (${remote:0:7}), Flux applies GitHub: git push?" >&2
    fi
    # The k3s module declares main (flux.branch): this patch lasts until k3s restarts
    k patch gitrepository flux-system --type merge -p "{\"spec\":{\"ref\":{\"branch\":\"$branch\"}}}" >/dev/null
    echo "{{CONTEXT}}: $current -> $branch (${remote:0:7})"
    flux --context "{{CONTEXT}}" reconcile kustomization flux-system -n flux-system --with-source
    if [ "$branch" = main ]; then
      echo "Back on main: Flux removes the instances only on $current, their volumes (Retain) and backups stay: just k3s-app-reset <app>"
    else
      echo "Temporary: a restart of k3s brings the cluster back to main. Back with: just flux-branch main"
    fi

[doc('Security scan of a Flux app (kubernetes/*/base/APP): manifests as rendered (trivy config), then images (trivy image). Summary by default. ARGS, any order: a severity list (default HIGH,CRITICAL, images only), --detail (full report), other trivy image flags (--ignore-unfixed…)')]
[group('k3s')]
k8s-scan APP *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in trivy helm python3; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    out="$(mktemp -d)"
    trap 'rm -rf "$out"' EXIT
    severity="HIGH,CRITICAL"
    detail=false
    args=()
    for arg in {{ARGS}}; do
      if [ "$arg" = "--detail" ]; then
        detail=true
      elif [[ "$arg" =~ ^(UNKNOWN|LOW|MEDIUM|HIGH|CRITICAL)(,(UNKNOWN|LOW|MEDIUM|HIGH|CRITICAL))*$ ]]; then
        severity="$arg"
      else
        args+=("$arg")
      fi
    done
    mkdir "$out/manifests"
    images="$(python3 scripts/k8s_render.py "{{APP}}" "$out/manifests")"
    # .trivyignore (repo root, read by trivy from the working directory):
    # accepted findings, one ID per line with a comment explaining why
    echo "=== {{APP}}: manifests (trivy config, every severity) ==="
    if $detail; then
      trivy config --quiet "$out/manifests"
    else
      # JSON in a file: a trivy error stops here, with its own message
      trivy config --quiet --format json "$out/manifests" > "$out/config.json"
      python3 scripts/trivy_summary.py config < "$out/config.json"
    fi
    for image in $images; do
      echo "=== {{APP}}: image $image (trivy image, $severity) ==="
      if $detail; then
        trivy image --quiet --scanners vuln --severity "$severity" "${args[@]}" "$image"
      else
        trivy image --quiet --scanners vuln --severity "$severity" --format json "${args[@]}" "$image" > "$out/image.json"
        python3 scripts/trivy_summary.py image < "$out/image.json"
      fi
    done
    $detail || echo "(summary: add --detail for the full report)"

[doc('Posture scan of a Flux app (kubernetes/*/base/APP) with kubescape: manifests as rendered, frameworks NSA, MITRE and CIS. Summary by default. ARGS, any order: --detail (full report), other kubescape scan flags (--severity-threshold=high…)')]
[group('k3s')]
k8s-kubescape APP *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in kubescape helm python3; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    out="$(mktemp -d)"
    trap 'rm -rf "$out"' EXIT
    detail=false
    args=()
    for arg in {{ARGS}}; do
      if [ "$arg" = "--detail" ]; then detail=true; else args+=("$arg"); fi
    done
    mkdir "$out/manifests"
    python3 scripts/k8s_render.py "{{APP}}" "$out/manifests" > /dev/null
    # --keep-local: nothing sent to the kubescape SaaS (controls are downloaded
    # from the public regolibrary at each run)
    scan=(kubescape scan framework nsa,mitre,cis-v1.12.0 "$out/manifests" --keep-local --logger warning)
    echo "=== {{APP}}: manifests (kubescape, NSA, MITRE, CIS) ==="
    if $detail; then
      "${scan[@]}" "${args[@]}"
    else
      # messages in a file: shown only on failure (bad flag, threshold exceeded…)
      rc=0
      "${scan[@]}" --format json --output "$out/report.json" "${args[@]}" > "$out/log" 2>&1 || rc=$?
      [ -s "$out/report.json" ] && python3 scripts/kubescape_summary.py "$out/report.json"
      if [ "$rc" -ne 0 ]; then grep -m1 "^Error" "$out/log" >&2 || cat "$out/log" >&2; exit "$rc"; fi
      echo "(summary: add --detail for the full report)"
    fi

[doc('Renovate dry run on the local repo (renovate.json5): newer versions of the Flux charts and images, their age, and whether Renovate would open the PR now. No token, nothing pushed. --detail: keep the full JSON log')]
[group('k3s')]
renovate-check *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in renovate renovate-config-validator python3; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    log="$(mktemp --suffix=.renovate.json)"
    case " {{ARGS}} " in
      *" --detail "*) echo "full log: $log" ;;
      *) trap 'rm -f "$log"' EXIT ;;
    esac
    echo "=== renovate.json5 (renovate-config-validator) ==="
    out="$(renovate-config-validator --strict 2>&1)" || { echo "$out" >&2; exit 1; }
    echo "  valid"
    echo "=== updates (renovate --platform=local --dry-run=lookup) ==="
    # Reads the working tree (uncommitted changes included); the registries
    # are queried anonymously (GITHUB_COM_TOKEN raises the GitHub limits)
    LOG_LEVEL=debug LOG_FORMAT=json renovate --platform=local --dry-run=lookup > "$log" 2>&1 \
      || { tail -5 "$log" >&2; exit 1; }
    min_age="$(python3 -c 'import re,sys; print(re.search(r"minimumReleaseAge:\s*.(\d+) days", open("renovate.json5").read()).group(1))')"
    python3 scripts/renovate_summary.py "$log" "$min_age"

# Back up the data of APP now (VolSync, components/volsync), on top of its schedule
[group('k3s')]
k3s-backup-create APP CONTEXT="k3s-priv-01":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in kubectl jq; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    k() { kubectl --context "{{CONTEXT}}" -n "{{APP}}" "$@"; }
    k get replicationsource "{{APP}}" >/dev/null
    name="manual-$(date -u +%Y%m%dT%H%M%SZ)"
    # trigger.manual replaces the schedule while it is set: always remove it
    trap 'k patch replicationsource "{{APP}}" --type json -p "[{\"op\":\"remove\",\"path\":\"/spec/trigger/manual\"}]" >/dev/null 2>&1 || true' EXIT
    k patch replicationsource "{{APP}}" --type merge -p "{\"spec\":{\"trigger\":{\"manual\":\"$name\"}}}" >/dev/null
    echo "backup $name of {{APP}} ({{CONTEXT}}) started, waiting (60 min max)…"
    for _ in $(seq 1 720); do
      [ "$(k get replicationsource "{{APP}}" -o jsonpath='{.status.lastManualSync}')" = "$name" ] && break
      sleep 5
    done
    status="$(k get replicationsource "{{APP}}" -o json | jq -c '.status')"
    echo "$status" | jq -r '.latestMoverStatus.logs // empty'
    [ "$(echo "$status" | jq -r '.lastManualSync')" = "$name" ] || { echo "error: backup not finished after 60 min (kubectl -n {{APP}} get pods)" >&2; exit 1; }
    [ "$(echo "$status" | jq -r '.latestMoverStatus.result')" = "Successful" ] || { echo "error: backup failed" >&2; exit 1; }
    echo "backup $name: OK"

# List the backups (restic snapshots) of APP, from Garage, with the sops credentials of CLUSTER (works without the cluster)
[group('k3s')]
k3s-backup-list APP CLUSTER="private":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in sops restic; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    # Read from Git, not from the cluster: the app (or the cluster) may be gone
    f="kubernetes/infra/{{CLUSTER}}/volsync-restic.sops.yaml"
    [ -f "$f" ] || { echo "error: $f not found (CLUSTER: private, public…)" >&2; exit 1; }
    g() { sops decrypt --extract "[\"stringData\"][\"$1\"]" "$f"; }
    # Credentials in the environment of this script only, never on disk
    export RESTIC_REPOSITORY="$(g VOLSYNC_REPOSITORY_BASE)/{{APP}}"
    export RESTIC_PASSWORD="$(g VOLSYNC_RESTIC_PASSWORD)"
    export AWS_ACCESS_KEY_ID="$(g VOLSYNC_S3_ACCESS_KEY_ID)"
    export AWS_SECRET_ACCESS_KEY="$(g VOLSYNC_S3_SECRET_ACCESS_KEY)"
    export AWS_DEFAULT_REGION="$(g VOLSYNC_S3_REGION)"
    echo "repository: $RESTIC_REPOSITORY"
    restic snapshots --compact

# Copy the backups of instance SRC to instance DST (rename, move in the same bucket), credentials from Git
[group('k3s')]
k3s-backup-copy SRC DST CLUSTER="private":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in sops restic; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    f="kubernetes/infra/{{CLUSTER}}/volsync-restic.sops.yaml"
    [ -f "$f" ] || { echo "error: $f not found (CLUSTER: private, public…)" >&2; exit 1; }
    g() { sops decrypt --extract "[\"stringData\"][\"$1\"]" "$f"; }
    base="$(g VOLSYNC_REPOSITORY_BASE)"
    export RESTIC_PASSWORD="$(g VOLSYNC_RESTIC_PASSWORD)" RESTIC_FROM_PASSWORD="$(g VOLSYNC_RESTIC_PASSWORD)"
    export AWS_ACCESS_KEY_ID="$(g VOLSYNC_S3_ACCESS_KEY_ID)" AWS_SECRET_ACCESS_KEY="$(g VOLSYNC_S3_SECRET_ACCESS_KEY)"
    export AWS_DEFAULT_REGION="$(g VOLSYNC_S3_REGION)"
    if restic -r "$base/{{DST}}" cat config >/dev/null 2>&1; then
      echo "error: $base/{{DST}} already exists" >&2; exit 1
    fi
    # Same chunker parameters: the copy is deduplicated like the source
    restic -r "$base/{{DST}}" init --from-repo "$base/{{SRC}}" --copy-chunker-params
    restic -r "$base/{{DST}}" copy --from-repo "$base/{{SRC}}"
    restic -r "$base/{{DST}}" snapshots --compact

# Restore the data of APP from a backup (ASOF: "latest" or a date, 2026-12-30T03:00:00Z): stops the app, restores, restarts it
[group('k3s')]
k3s-backup-restore APP ASOF="latest" CONTEXT="k3s-priv-01":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in kubectl jq flux; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    app="{{APP}}" ctx="{{CONTEXT}}" asof="{{ASOF}}"
    k() { kubectl --context "$ctx" -n "$app" "$@"; }
    rs="$(k get replicationsource "$app" -o json)"
    pvc="$(echo "$rs" | jq -r '.spec.sourcePVC')"
    # Workloads mounting the PVC, with their replicas, to restart them after
    workloads="$(k get deployment,statefulset -o json | jq -r --arg p "$pvc" '.items[]
      | select(any(.spec.template.spec.volumes[]?; .persistentVolumeClaim.claimName == $p))
      | "\(.kind | ascii_downcase)/\(.metadata.name) \(.spec.replicas)"')"
    echo "Restore of $app ($ctx) from the backup: $asof"
    echo "PVC $pvc: its current data are replaced (files absent from the backup are deleted)."
    echo "Stopped during the restore: ${workloads:-(no workload)}"
    read -r -p "Type the app name to confirm: " answer
    [ "$answer" = "$app" ] || { echo "aborted" >&2; exit 1; }

    rd="$app-restore"
    ok=false
    cleanup() {
      k delete replicationdestination "$rd" --ignore-not-found >/dev/null || true
      k patch replicationsource "$app" --type merge -p '{"spec":{"paused":false}}' >/dev/null || true
      if $ok; then
        while read -r w replicas; do
          [ -n "$w" ] && k scale "$w" --replicas="$replicas" >/dev/null
        done <<< "$workloads"
        flux --context "$ctx" resume helmrelease --all -n "$app" >/dev/null 2>&1 || true
        flux --context "$ctx" resume kustomization "$app" -n flux-system >/dev/null 2>&1 || true
        echo "$app restarted"
      else
        echo "error: restore failed, $app left stopped (Flux suspended). Once fixed:" >&2
        echo "  flux resume kustomization $app -n flux-system; flux resume helmrelease --all -n $app" >&2
      fi
    }
    trap cleanup EXIT

    # Flux and the scheduled backup must not undo or overlap the restore
    flux --context "$ctx" suspend kustomization "$app" -n flux-system >/dev/null 2>&1 \
      || { echo "error: flux suspend kustomization $app failed" >&2; exit 1; }
    flux --context "$ctx" suspend helmrelease --all -n "$app" >/dev/null 2>&1 || true
    k patch replicationsource "$app" --type merge -p '{"spec":{"paused":true}}' >/dev/null
    while read -r w _; do
      [ -n "$w" ] && k scale "$w" --replicas=0 >/dev/null
    done <<< "$workloads"
    echo "waiting for the pods using $pvc to stop…"
    for _ in $(seq 1 60); do
      k get pods -o json | jq -e --arg p "$pvc" 'any(.items[];
        any(.spec.volumes[]?; .persistentVolumeClaim.claimName == $p))' >/dev/null || break
      sleep 5
    done

    echo "$rs" | jq --arg rd "$rd" --arg pvc "$pvc" --arg asof "$asof" '{
      apiVersion: "volsync.backube/v1alpha1",
      kind: "ReplicationDestination",
      metadata: { name: $rd, namespace: .metadata.namespace },
      spec: {
        trigger: { manual: "restore" },
        restic: ({
          repository: .spec.restic.repository,
          destinationPVC: $pvc,
          copyMethod: "Direct",
          enableFileDeletion: true,
          cacheStorageClassName: "local-path",
          moverSecurityContext: (.spec.restic.moverSecurityContext // {})
        } + (if $asof == "latest" then {} else { restoreAsOf: $asof } end))
      }
    }' | k apply -f - >/dev/null
    echo "restoring (60 min max)…"
    for _ in $(seq 1 720); do
      [ "$(k get replicationdestination "$rd" -o jsonpath='{.status.lastManualSync}')" = "restore" ] && break
      sleep 5
    done
    status="$(k get replicationdestination "$rd" -o json | jq -c '.status')"
    echo "$status" | jq -r '.latestMoverStatus.logs // empty'
    [ "$(echo "$status" | jq -r '.latestMoverStatus.result')" = "Successful" ] && ok=true
    $ok

# Delete instance APP with its volumes and backups, to start it again empty (asks a confirmation if APP is on main)
[group('k3s')]
k3s-app-reset APP CONTEXT="k3s-priv-01" CLUSTER="private":
    #!/usr/bin/env bash
    set -euo pipefail
    for tool in kubectl flux jq git sops restic; do
      command -v "$tool" >/dev/null || { echo "error: $tool not found, load the devshell (nix develop)" >&2; exit 1; }
    done
    app="{{APP}}" ctx="{{CONTEXT}}" zfsns="zfs-localpv"
    kc() { kubectl --context "$ctx" "$@"; }

    # Real data or a test: an instance on main must be confirmed by its name
    git fetch -q origin main
    on_main=false
    git cat-file -e "origin/main:kubernetes/apps/{{CLUSTER}}/$app/ks.yaml" 2>/dev/null && on_main=true

    # Inventory before deleting anything: bound or Released PVs of the
    # namespace (an instance already removed by Flux leaves Released PVs),
    # and the ZFS snapshots of its VolumeSnapshotContents (handle <volume>@<snapshot>)
    pvs="$(kc get pv -o json | jq -r --arg ns "$app" '.items[] | select(.spec.claimRef.namespace == $ns) | .metadata.name')"
    snaps="$(kc get volumesnapshotcontent -o json | jq -r --arg ns "$app" '.items[]
      | select(.spec.volumeSnapshotRef.namespace == $ns) | .status.snapshotHandle // empty | sub(".*@"; "")')"
    has_ns=false; kc get namespace "$app" >/dev/null 2>&1 && has_ns=true
    has_ks=false; kc -n flux-system get kustomization "$app" >/dev/null 2>&1 && has_ks=true

    # Backups: credentials read from Git, kept in this environment only
    f="kubernetes/infra/{{CLUSTER}}/volsync-restic.sops.yaml"
    [ -f "$f" ] || { echo "error: $f not found (CLUSTER: private, public…)" >&2; exit 1; }
    g() { sops decrypt --extract "[\"stringData\"][\"$1\"]" "$f"; }
    export RESTIC_REPOSITORY="$(g VOLSYNC_REPOSITORY_BASE)/$app"
    export RESTIC_PASSWORD="$(g VOLSYNC_RESTIC_PASSWORD)"
    export AWS_ACCESS_KEY_ID="$(g VOLSYNC_S3_ACCESS_KEY_ID)"
    export AWS_SECRET_ACCESS_KEY="$(g VOLSYNC_S3_SECRET_ACCESS_KEY)"
    export AWS_DEFAULT_REGION="$(g VOLSYNC_S3_REGION)"
    backups=0
    restic cat config >/dev/null 2>&1 && backups="$(restic snapshots --json | jq length)"

    echo "Reset of $app ($ctx):"
    echo "  namespace  $($has_ns && echo "$app, deleted with everything in it" || echo "absent")"
    echo "  volumes    $(wc -w <<<"$pvs") PV, deleted with their dataset: $(echo $pvs)"
    echo "  snapshots  $(wc -w <<<"$snaps") ZFS snapshot(s)"
    echo "  backups    $backups restic snapshot(s) in $RESTIC_REPOSITORY, forgotten"
    if $on_main; then
      echo "$app is on main: its data are real and cannot be recovered after this."
      read -r -p "Type the app name to confirm: " answer
      [ "$answer" = "$app" ] || { echo "aborted" >&2; exit 1; }
    else
      echo "$app is not on main (test instance): no confirmation."
    fi

    # Flux must not recreate the instance while it is deleted
    $has_ks && flux --context "$ctx" suspend kustomization "$app" -n flux-system >/dev/null
    for pv in $pvs; do
      kc patch pv "$pv" -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}' >/dev/null
    done
    if $has_ns; then
      echo "deleting namespace $app (HelmReleases uninstalled)…"
      kc delete namespace "$app" --wait --timeout=5m >/dev/null
    fi

    left() {  # what is left of the inventory
      for pv in $pvs; do
        kc get pv "$pv" -o name 2>/dev/null || true
        kc -n "$zfsns" get zfsvolume "$pv" -o name 2>/dev/null || true
      done
      for s in $snaps; do kc -n "$zfsns" get zfssnapshot "$s" -o name 2>/dev/null || true; done
    }
    # The driver can answer DeleteVolume while a snapshot of the volume is still
    # being destroyed: the PV goes, its ZFSVolume stays, never marked for
    # deletion. Such an orphan is deleted once no ZFS snapshot is left.
    reap() {
      for s in $snaps; do kc -n "$zfsns" get zfssnapshot "$s" >/dev/null 2>&1 && return 0; done
      for pv in $pvs; do
        kc get pv "$pv" >/dev/null 2>&1 && continue
        # name alone = the ZFSVolume exists and has no deletionTimestamp
        [ "$(kc -n "$zfsns" get zfsvolume "$pv" -o jsonpath='{.metadata.name}{.metadata.deletionTimestamp}' 2>/dev/null || true)" = "$pv" ] || continue
        echo "  $pv: PV gone but its ZFSVolume is left, deleting it"
        kc -n "$zfsns" delete zfsvolume "$pv" --wait=false >/dev/null
      done
    }
    gone() {  # up to 5 min, progress every 30 s
      local rest
      for i in $(seq 1 60); do
        rest="$(left | sed 's|.*/||' | sort -u)"
        [ -z "$rest" ] && return 0
        reap
        if (( i % 6 == 0 )); then
          echo "  $((i * 5))s, $(wc -l <<<"$rest") left: $(echo $rest)"
        fi
        sleep 5
      done
      return 1
    }
    echo "waiting for the datasets to be destroyed…"
    if ! gone; then
      # Left over: clones before their snapshot, snapshots before their source
      for pv in $pvs; do
        [ -n "$(kc -n "$zfsns" get zfsvolume "$pv" -o jsonpath='{.spec.snapname}' 2>/dev/null || true)" ] \
          && kc -n "$zfsns" delete zfsvolume "$pv" --wait=false >/dev/null
      done
      for s in $snaps; do kc -n "$zfsns" delete zfssnapshot "$s" --ignore-not-found --wait=false >/dev/null; done
      for pv in $pvs; do kc -n "$zfsns" delete zfsvolume "$pv" --ignore-not-found --wait=false >/dev/null; done
      if ! gone; then
        echo "error: still there after 10 min:" >&2
        left >&2
        echo "  check: kubectl -n $zfsns get zfsvolumes,zfssnapshots; zfs list -t all -r rpool/k3s (on the node)" >&2
        exit 1
      fi
    fi

    # An empty repository restores an empty volume: no need to delete it
    if [ "$backups" -gt 0 ]; then
      echo "forgetting the $backups backup(s)…"
      restic snapshots --json | jq -r '.[].id' | xargs restic forget --prune --quiet
    fi

    echo "$app reset: $(wc -w <<<"$pvs") volume(s), $(wc -w <<<"$snaps") ZFS snapshot(s), $backups backup(s) deleted."
    if $has_ks && kc -n flux-system get kustomization "$app" >/dev/null 2>&1; then
      flux --context "$ctx" resume kustomization "$app" -n flux-system >/dev/null
      echo "Flux still declares $app: recreated empty (just flux-status)."
    fi

###############################################################################
# MikroTik (infra/network/<device>)
###############################################################################

# Build the Tang container image of the RB4011 (Nix, cross-compiled for armv7) into infra/network/rb4011/build/tang.tar
[group('mikrotik')]
mikrotik-tang-image:
    #!/usr/bin/env bash
    set -euo pipefail
    out="infra/network/rb4011/build"
    mkdir -p "$out"
    img="$(nix build --no-link --print-out-paths .#tang-mikrotik)"
    # RouterOS imports an uncompressed docker archive
    gzip -dc "$img" > "$out/tang.tar"
    manifest="$(tar -xOf "$out/tang.tar" manifest.json)"
    platform="$(tar -xOf "$out/tang.tar" "$(jq -r '.[0].Config' <<< "$manifest")" | jq -r '"\(.os)/\(.architecture)"')"
    echo "$out/tang.tar: $(jq -r '.[0].RepoTags[0]' <<< "$manifest"), $platform, $(du -h "$out/tang.tar" | cut -f1)"
    [ "$platform" = "linux/arm" ] || { echo "error: expected linux/arm for the RB4011" >&2; exit 1; }

# Generate the Tang keys of the RB4011 once, sops-encrypted in infra/network/rb4011/secrets.sops.yaml (never in clear on disk)
[group('mikrotik')]
mikrotik-tang-keygen:
    #!/usr/bin/env bash
    set -euo pipefail
    secrets="infra/network/rb4011/secrets.sops.yaml"
    # New keys = every server bound to the old ones asks for its passphrase: rotation is a separate, explicit step
    [ ! -e "$secrets" ] || { echo "error: $secrets exists, keys already generated" >&2; exit 1; }
    tang="$(nix build --no-link --print-out-paths --inputs-from . 'nixpkgs#tang^out')"
    umask 077
    tmp="$(mktemp -d /dev/shm/tang-keys.XXXXXX)"   # tmpfs: the clear keys never reach the disk
    trap 'rm -rf "$tmp"' EXIT
    "$tang/libexec/tangd-keygen" "$tmp"
    # { "<thumbprint>.jwk": "<JWK>", … }
    for f in "$tmp"/*.jwk; do jq -n --arg k "$(basename "$f")" --rawfile v "$f" '{($k): $v}'; done \
      | jq -s 'add' \
      | sops --encrypt --filename-override "$secrets" --input-type json --output-type yaml /dev/stdin \
      > "$secrets"
    echo "$secrets created: $(ls "$tmp" | tr '\n' ' ')"

# Upload the Tang image and keys to the RB4011 (files tang.tar and tang-db/), then import tang.rsc on the router
[group('mikrotik')]
mikrotik-tang-upload HOST="192.168.240.253" USER="admin":
    #!/usr/bin/env bash
    set -euo pipefail
    dir="infra/network/rb4011"
    [ -f "$dir/build/tang.tar" ] || { echo "error: $dir/build/tang.tar not found, run: just mikrotik-tang-image" >&2; exit 1; }
    [ -f "$dir/secrets.sops.yaml" ] || { echo "error: $dir/secrets.sops.yaml not found, run: just mikrotik-tang-keygen" >&2; exit 1; }
    umask 077
    tmp="$(mktemp -d /dev/shm/tang-keys.XXXXXX)"
    trap 'rm -rf "$tmp"' EXIT
    sops --decrypt --output-type json "$dir/secrets.sops.yaml" > "$tmp/keys.json"
    jq -r 'keys[] | select(endswith(".jwk"))' "$tmp/keys.json" | while read -r key; do
      jq -r --arg k "$key" '.[$k]' "$tmp/keys.json" > "$tmp/$key"
    done
    # SFTP (RouterOS), commands on stdin (no -b: it forbids password authentication);
    # "-mkdir" ignores an existing directory
    sftp "{{USER}}@{{HOST}}" <<EOF
    -mkdir tang-db
    put $dir/build/tang.tar tang.tar
    put $dir/tang.rsc tang.rsc
    put $tmp/*.jwk tang-db/
    ls -l tang-db
    EOF
    echo "uploaded; on the router: /import file-name=tang.rsc (first time), or the image update of $dir/README.md"

###############################################################################
# Hetzner
###############################################################################

# Get the public IPv4 address of a Hetzner Cloud machine
[group('hetzner')]
@hcloud-machine-ip MACHINE:
    #!/usr/bin/env bash
    set -euo pipefail
    export HCLOUD_TOKEN="$(clan secrets get hetzner-homelab-token)"
    hcloud server describe "{{MACHINE}}" -o json | jq -r '.public_net.ipv4.ip'

# Create a Hetzner Cloud machine and install NixOS with clan/nixos-anywhere
[group('hetzner')]
hcloud-create-machine MACHINE SERVER_TYPE="cpx12" LOCATION="nbg1" IMAGE="debian-12" SSH_KEY="badele":
    #!/usr/bin/env bash
    set -euo pipefail
    export HCLOUD_TOKEN="$(clan secrets get hetzner-homelab-token)"

    if ! hcloud server describe "{{MACHINE}}" >/dev/null 2>&1; then
        hcloud server create \
            --name "{{MACHINE}}" \
            --type "{{SERVER_TYPE}}" \
            --image "{{IMAGE}}" \
            --location "{{LOCATION}}" \
            --ssh-key "{{SSH_KEY}}"
    fi

    ip="$(hcloud server describe "{{MACHINE}}" -o json | jq -r '.public_net.ipv4.ip')"
    test -n "$ip" && test "$ip" != "null"

    echo "Hetzner IPv4 for {{MACHINE}}: $ip"
    clan machines install "{{MACHINE}}" --update-hardware-config nixos-facter --target-host "root@$ip" --yes

###############################################################################
# Pre-commit
###############################################################################

# Install the git pre-commit hook
[group('precommit')]
@precommit-install:
    pre-commit install

# Update the pinned versions of the pre-commit hooks
[group('precommit')]
@precommit-update:
    pre-commit autoupdate

# Run every pre-commit hook on the whole repo (default shell, docupdate included)
[group('precommit')]
@precommit-check:
    pre-commit run --all-files

# Reproduce the CI locally in its light shell (devShells.ci): one group or all
[group('precommit')]
@precommit-ci GROUP="":
    nix develop .#ci --command just ci {{GROUP}}

# Hooks of the CI in the current shell, run by GitHub: one group (lint, security, format, kubernetes) or all
[group('precommit')]
ci GROUP="":
    #!/usr/bin/env bash
    set -euo pipefail
    # Every hook needs an alias (its CI group), or the CI would never run it
    python3 - <<'PY'
    import sys, yaml
    hooks = [h for r in yaml.safe_load(open(".pre-commit-config.yaml"))["repos"] for h in r["hooks"]]
    missing = [h["id"] for h in hooks if not h.get("alias")]
    if missing:
        sys.exit("hooks without alias (CI group) in .pre-commit-config.yaml: " + ", ".join(missing))
    PY
    case "{{GROUP}}" in
      "") SKIP=docupdate,no-commit-to-branch pre-commit run --all-files --show-diff-on-failure ;;
      lint|security|format|kubernetes) pre-commit run "{{GROUP}}" --all-files --show-diff-on-failure ;;
      *) echo "unknown group {{GROUP}} (lint, security, format, kubernetes)" >&2; exit 1 ;;
    esac

###############################################################################
# Documentation
###############################################################################
# Render the d2 diagrams (docs/*.d2 -> docs/imgs/*.svg, light and dark mode)
[group('documentation')]
@doc-diagrams:
    d2 --theme 0 --dark-theme 200 --pad 20 docs/stack.d2 docs/imgs/stack.svg

# Update documentation
[group('documentation')]
@doc-update:
    # Diagrams
    just doc-diagrams

    # Generate all templates
    python scripts/get_app_list.py

    # Update markdown docs
    gosect -file README.md
    gosect -file docs/all-features.md

    # Update all markdown features
    find "$PWD/docs/features" -name "*.md" -exec gosect -file {} \;

    # Update screenshots commands
    # termshot -f docs/commands.png -- just

# Serve markdown documentation
[group('doc')]
@doc-serve:
   go-grip


###############################################################################
# Debug
###############################################################################

# Repl the project
[group('debug')]
@debug-repl:
    nix repl --extra-experimental-features repl-flake .#

###############################################################################
# Flake
###############################################################################

# Show flake metadata
[group('flake')]
@flake-metadata:
    nix flake metadata

# Update the flake
[group('flake')]
@flake-update:
    nix flake update

# Sync the nix registry with the current running nix version
[group('flake')]
@flake-sync-registry:
    nix registry pin nixpkgs github:NixOS/nixpkgs/$(nix flake metadata --json | jq -r '.locks.nodes."nixpkgs".locked.rev')
    # nix flake metadata --json | jq -r '.locks.nodes."nixpkgs".locked.rev'
    # nix flake metadata --json | jq -r '.locks.nodes."home-manager".locked.rev'

# Check the nix homelab configuration
[group('flake')]
@flake-check:
    nix flake check

###############################################################################
# NIXOS installer
###############################################################################

# Create SSH key and store on passwordstore
[group('installer')]
create-ssh-key folder account save="true":
    #!/usr/bin/env bash
    mkdir -p ./configuration/{{folder}}/ssh /tmp/nix-homelab
    cleanup() {
    rm -rf "/tmp/nix-homelab"
    }
    trap cleanup EXIT

    PREFIXKEY="ssh_account_{{account}}"
    if [ ! -f ./configuration/{{folder}}/ssh/${PREFIXKEY}_ed25519.pub ]; then
        # Generate ssh keys
        ssh-keygen -q -N "" -t rsa -b 4096 -f /tmp/nix-homelab/${PREFIXKEY}_rsa_key
        ssh-keygen -q -N "" -t ed25519 -f /tmp/nix-homelab/${PREFIXKEY}_ed25519_key

        # Insert ssh keys to pass
        if [ "{{save}}" == "true" ]; then
            pass insert -m nix-homelab/{{folder}}/ssh/${PREFIXKEY}_rsa_key < /tmp/nix-homelab/${PREFIXKEY}_rsa_key
            pass insert -m nix-homelab/{{folder}}/ssh/${PREFIXKEY}_ed25519_key < /tmp/nix-homelab/${PREFIXKEY}_ed25519_key
        else
            cp /tmp/nix-homelab/${PREFIXKEY}_rsa_key ./configuration/{{folder}}/ssh
            cp /tmp/nix-homelab/${PREFIXKEY}_ed25519_key ./configuration/{{folder}}/ssh
        fi

        # Copy ssh pub keys to host configuration
        cp /tmp/nix-homelab/${PREFIXKEY}_rsa_key.pub ./configuration/{{folder}}/ssh
        cp /tmp/nix-homelab/${PREFIXKEY}_ed25519_key.pub ./configuration/{{folder}}/ssh
    fi

[private]
[group('installer')]
nixos-init-ssh-host host save="true":
    #!/usr/bin/env bash
    mkdir -p ./hosts/{{host}} /tmp/nix-homelab
    cleanup() {
    rm -rf "/tmp/nix-homelab"
    }
    trap cleanup EXIT

    if [ ! -f ./hosts/{{host}}/ssh_host_ed25519_key.pub ]; then
        # Generate ssh keys
        ssh-keygen -q -N "" -t rsa -b 4096 -f /tmp/nix-homelab/ssh_host_rsa_key
        ssh-keygen -q -N "" -t ed25519 -f /tmp/nix-homelab/ssh_host_ed25519_key

        # Insert ssh keys to pass
        if [ "{{save}}" == "true" ]; then
            pass insert -m nix-homelab/hosts/{{host}}/ssh_host_rsa_key < /tmp/nix-homelab/ssh_host_rsa_key
            pass insert -m nix-homelab/hosts/{{host}}/ssh_host_ed25519_key < /tmp/nix-homelab/ssh_host_ed25519_key
        else
            cp /tmp/nix-homelab/ssh_host_rsa_key ./hosts/{{host}}
            cp /tmp/nix-homelab/ssh_host_ed25519_key ./hosts/{{host}}
        fi

        # Copy ssh pub keys to host configuration
        cp /tmp/nix-homelab/ssh_host_rsa_key.pub ./hosts/{{host}}
        cp /tmp/nix-homelab/ssh_host_ed25519_key.pub ./hosts/{{host}}

        # Create age key from host ssh key
        ssh-to-age -i ./hosts/{{host}}/ssh_host_ed25519_key.pub -o ./hosts/{{host}}/ssh-to-age.txt
    fi

[private]
nixos-init-root-pass host:
    #!/usr/bin/env bash
    if [ ! -f ./hosts/{{host}}/ssh_host_ed25519_key.pub ]; then
        # Generate root password
        just passwd-generate | pass insert -m nix-homelab/hosts/{{host}}/accounts/root
    fi

# Init nixos host if not exists
[group('installer')]
nixos-init-host host: (nixos-init-root-pass host) (nixos-init-ssh-host host)

# Install new <hostname> to <target>:<port> system wide
[group('installer')]
nixos-install hostname targetip:
    clan machines install {{hostname}} --target-host {{targetip}}

# Answers the passphrase prompt of the s3-01 initrd over SSH, when Tang was
# down at boot (port 2222, host key checked against the clan var). Never shown.
# Unlock the encrypted disk of s3-01 when Tang was down at boot
[group('nixos')]
s3-unlock HOST="192.168.244.32":
    #!/usr/bin/env bash
    set -euo pipefail
    umask 077
    known="$(mktemp -p /dev/shm s3-unlock.XXXXXX)"
    trap 'rm -f "$known"' EXIT
    echo "[{{HOST}}]:2222 $(cat vars/per-machine/s3-01/zfs-crypt-ssh/ssh_host_ed25519_key.pub/value)" > "$known"
    pass="$(clan vars get s3-01 zfs-crypt/passphrase)"
    # -tt: the password agent reads from a terminal. That terminal echoes what
    # it gets until the agent turns echo off: echo off first (stty), and send
    # the passphrase only once the agent waits, or it is printed back here.
    { sleep 3; printf '%s\n' "$pass"; } \
      | ssh -tt -p 2222 -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
          root@{{HOST}} 'stty -echo; systemd-tty-ask-password-agent --query' \
      | grep -vF -- "$pass" && rc=0 || rc=${PIPESTATUS[1]}
    [ "$rc" -eq 0 ] \
      || { echo "error: ssh to the initrd failed (rc=$rc): not in the initrd, or no prompt yet (Tang wait, up to 10 min)" >&2; exit 1; }
    # The agent exits 0 without a prompt too: check the key really got loaded
    sleep 2
    st="$(ssh -p 2222 -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
      root@{{HOST}} zfs get -H -o value keystatus rpool/crypt 2>/dev/null || echo booting)"
    case "$st" in
      available|booting) echo "rpool/crypt unlocked: s3-01 goes on booting (ping 192.168.240.32)" ;;
      *) echo "error: rpool/crypt still locked: no prompt yet (Tang wait, up to 10 min), run it again later" >&2; exit 1 ;;
    esac

# Its secrets are re-encrypted for the new key (clan commits). The machine
# cannot read them until it gets the key: deploy right after
# (just nixos-update MACHINE, or the reinstall).
# New post-quantum age key for MACHINE
[group('installer')]
nixos-rotate-machine-key MACHINE:
    #!/usr/bin/env bash
    set -euo pipefail
    [ -e "sops/machines/{{MACHINE}}/key.json" ] \
      || { echo "error: {{MACHINE}} has no machine key yet (clan vars generate {{MACHINE}} creates one)" >&2; exit 1; }
    umask 077
    key="$(mktemp -p /dev/shm age-key.XXXXXX)"
    trap 'rm -f "$key"' EXIT
    # age >= 1.4: post-quantum by default. Not -o: it refuses the file made by mktemp
    age-keygen > "$key" 2>/dev/null || { echo "error: age-keygen failed" >&2; exit 1; }
    pub="$(age-keygen -y "$key")"
    case "$pub" in
      age1pq1*) ;;
      *) echo "error: age-keygen made a non post-quantum key (age < 1.4?)" >&2; exit 1 ;;
    esac
    grep '^AGE-SECRET-KEY-' "$key" | tr -d '\n' | clan secrets set "{{MACHINE}}-age.key"
    clan secrets machines add -f "{{MACHINE}}" "$pub"
    echo "new key of {{MACHINE}}: ${pub:0:20}…, deploy it now"

# Update NixOS on local host
[group('nixos')]
@nixos-update +hostnames:
    clan machines update {{hostnames}}


[private]
nixos-command action hostname="" *options:
    sudo nixos-rebuild {{ action }} {{ options }} --no-reexec --option accept-flake-config true --flake .#{{ hostname }}

# Nixos clean build cache and garbage unused derivations
[group('nixos')]
@nixos-garbage:
    sudo nix-collect-garbage -d

# Nixos build local host
[group('nixos')]
@nixos-build hostname="" *options:
    just nixos-command build {{ hostname }} {{ options }}

# Test NixOS configuration on the target host without making it the boot default
[group('nixos')]
nixos-test hostname="" *options:
    #!/usr/bin/env bash
    set -euo pipefail

    target_host="$(nix eval --raw --option accept-flake-config true .#nixosConfigurations.{{ hostname }}.config.clan.core.networking.targetHost)"
    nixos-rebuild test {{ options }} --no-reexec --option accept-flake-config true --target-host "$target_host" --flake .#{{ hostname }}

# Build local host as a QEMU VM
[group('nixos')]
@nixos-build-vm hostname="" *options:
    just nixos-command build-vm {{ hostname }} {{ options }}

# Run the generated QEMU VM
[group('nixos')]
@nixos-run-vm hostname="" *options:
    just nixos-build-vm {{ hostname }} {{ options }}
    ./result/bin/run-*


# Update on remote host
[group('nixos')]
@nixos-remote-update hostname targetip *options:
    just nixos-command switch {{hostname}} "--target-host root@{{ targetip }}" {{ options }}

# Apply local disko template to a machine folder
[group('clan')]
nixos-apply-disko MACHINE TEMPLATE DISKID="":
    #!/usr/bin/env bash
    set -euo pipefail

    template="templates/disko/{{TEMPLATE}}/default.nix"
    target="machines/{{MACHINE}}/disko.nix"
    placeholder_main_disk="@DISKID@"

    test -f "${template}" || { echo "Template not found: ${template}" >&2; exit 1; }

    if [ -n "{{DISKID}}" ]; then
        sed "s|${placeholder_main_disk}|{{DISKID}}|g" "${template}" > "${target}"
        echo "Generated ${target} from ${template}"
    else
        test -f "machines/{{MACHINE}}/facter.json" || { echo "{{MACHINE}}/facter.json Hardware configuration not found:" >&2; exit 1; }

        echo "Please define DISKID Disk ID parameter from below list"
        jq -r '.hardware.disk[]
        | (.unix_device_names | map(select(test("disk/by-id"))) + .)[0]
        | split("/")[-1]
        ' machines/{{MACHINE}}/facter.json
    fi



[private]
home-command action:
    home-manager {{action}} --option accept-flake-config true --flake .

# Home build for local user
[group('home-manager')]
@home-build:
    just home-command build

# Home deploy local user
[group('home-manager')]
@home-deploy:
    just home-command switch

###############################################################################
# ISO & Demo
###############################################################################

# Build NixOS ISO image
[group('demo')]
@iso-build:
    nix build '.#nixosConfigurations.iso.config.system.build.isoImage'

# Init demo credentials
[group('demo')]
demo-init-credentials passwd="demopass": (nixos-init-ssh-host "demovm" "false")
    #!/usr/bin/env bash

    # Generate demo age key
    if [ ! -f ./users/demo/age-key.txt ]; then
        age-keygen -o ./users/demo/age-key.txt
    fi

    PUBLICKEY=$(head -n2 ./users/demo/age-key.txt  | tail -1 | sed 's/.*: age/age/')
    PRIVATEKEY=$(tail -1 ./users/demo/age-key.txt)
    HOSTAGEKEY=$(cat hosts/demovm/ssh-to-age.txt)

    # Add private key to sops
    if ! grep -q "$PRIVATEKEY" ~/.config/sops/age/keys.txt; then
        echo "$PRIVATEKEY" >> ~/.config/sops/age/keys.txt
    fi

    # Add public key to sops
    sed -i "s/\&demo .*/\&demo $PUBLICKEY/" .sops.yaml
    sed -i "s/\&demovm .*/\&demovm $HOSTAGEKEY/" .sops.yaml

    cat << EOF > ./hosts/demovm/secrets.tmp
    system:
        user:
            root-hash: $(echo "{{passwd}}" | mkpasswd -m sha-512 -s)
            demo-hash: $(echo "{{passwd}}" | mkpasswd -m sha-512 -s)
    EOF
    sops --input-type yaml --output-type yaml -e ./hosts/demovm/secrets.tmp > ./hosts/demovm/secrets.yml
    rm -f ./hosts/demovm/secrets.tmp

# Install new <hostname> to <target>:<port> system wide
[group('demo')]
demo-nixos-install hostname targetip port="22":
    #!/usr/bin/env bash
    mkdir -p /tmp/nix-homelab
    cleanup() {
    rm -rf "/tmp/nix-homelab"
    }
    trap cleanup EXIT

    # Copy host ssh keys
    install -d -m755 "/tmp/nix-homelab/etc/ssh"
    cp ./hosts/demovm/ssh_host_ed25519_key /tmp/nix-homelab/etc/ssh/ssh_host_ed25519_key
    chmod 600 /tmp/nix-homelab/etc/ssh/ssh_host_ed25519_key

    # copy demo age key
    install -d -m755 "/tmp/nix-homelab/root/.config/sops/age"
    PRIVATEKEY=$(tail -1 ./users/demo/age-key.txt)
    echo "$PRIVATEKEY" > /tmp/nix-homelab/root/.config/sops/age/keys.txt
    chmod 600 "/tmp/nix-homelab/etc/ssh/ssh_host_ed25519_key" "/tmp/nix-homelab/root/.config/sops/age/keys.txt"
    nixos-anywhere --env-password --extra-files /tmp/nix-homelab -p {{port}} --flake .#{{hostname}} root@{{targetip}}


[private]
@demo-create-disk:
    [ -e disk-demo.raw ] || qemu-img create disk-demo.raw 20G

# Start NixOS demo from ISO image
[group('demo')]
@demo-start: demo-create-disk
    qemu-system-x86_64 -enable-kvm -smp 2 -m 4096 --bios $UEFI_FILE -device virtio-vga -net nic,model=virtio-net-pci -net user,hostfwd=tcp::2222-:22 -drive file=disk-demo.raw,format=raw -cdrom result/iso/nixos-*.iso &

# (type ESC for select boot device)
# Test NixOS installation deployment on qemu virutal machine
[group('demo')]
@demo-qemu-nixos-install: demo-init-credentials demo-start
    ssh-keygen -R "[127.0.0.1]:2222"
    just demo-nixos-install demovm 127.0.0.1 2222

# (type ESC for select boot device)
# Test NixOS update deployment on qemu virutal machine
[group('demo')]
@demo-qemu-nixos-update: demo-start
    ssh-keygen -R "[127.0.0.1]:2222"
    # Disable --fast (if you have error: cached failure of attribute)
    # Disable --fallback (if you have error: cannot build derivation)
    NIX_SSHOPTS="-l root -p 2222 -o StrictHostKeychecking=no" nixos-rebuild switch --fallback --show-trace --option accept-flake-config true --target-host 127.0.0.1 --flake .#demovm

# Stop demo vm test
[group('demo')]
@demo-stop:
    pkill qemu

# Clean demo vm test
[group('demo')]
@demo-clean:
    rm -f disk-demo.raw

###############################################################################
# Secrets
###############################################################################
# Generate random password
[group('secrets')]
@passwd-generate:
    pwgen -s 12 1

# Update secrets SOPS
[group('secrets')]
@secret-update FILE:
    sops updatekeys {{ FILE }}

[group('secrets')]
@init-git-crypt-secrefiles HOST:
    mkdir -p configuration/hosts/{{HOST}}/secretfiles/
    echo "* filter=git-crypt diff=git-crypt" > configuration/hosts/{{HOST}}/secretfiles/.gitattributes
    echo ".gitattributes !filter !diff" >> configuration/hosts/{{HOST}}/secretfiles/.gitattributes

# List encrypted file with git-crypt
[group('secrets')]
@file-encryption-list:
    git-crypt status | grep -v "not encrypted"

[group('certificate')]
@init-ca DOMAIN HOST:
    #!/usr/bin/env bash
    just init-git-crypt-secrefiles {{HOST}}
    export STEPPATH="configuration/hosts/{{HOST}}/secretfiles"

    step ca init \
    --name "Homelab CA" \
    --dns "localhost" \
    --address ":443" \
    --provisioner "admin@{{DOMAIN}}" \
    --deployment-type standalone

# Show installed packages
[group('flake')]
@packages:
    echo $PATH | tr ":" "\n" | grep -E "/nix/store" | sed -e "s/\/nix\/store\/[a-z0-9]\+\-//g" | sed -e "s/\/.*//g"

# Show installed packages
[group('misc')]
@generate_nixos_gif:
    cd docs/imgs && magick -delay 300 -loop 0  neofetch_top.png grafana_attacks_dashboard.png homeassistant.png nixos.gif
