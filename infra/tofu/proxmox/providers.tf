# Token tofu@pve!tofu, created by Ansible (role tofu_access) and exported by
# env.sh as PROXMOX_VE_API_TOKEN. Only API calls: no SSH access to the node.
provider "proxmox" {
  endpoint = var.proxmox_endpoint
  # Self-signed certificate of the node, reached on the mgmt VLAN only.
  insecure = true
}
