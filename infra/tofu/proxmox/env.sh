# Sourced by the just tofu-* recipes (from this directory): secrets from sops.
export TF_VAR_state_passphrase="$(sops -d --extract '["state_passphrase"]' secrets.sops.yaml)"
export PROXMOX_VE_API_TOKEN="$(sops -d --extract '["tofu_api_token"]' ../../proxmox/nodes/pve-01/secrets.sops.yaml)"
