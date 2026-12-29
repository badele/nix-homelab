# Encrypted storage of the guests: dataset rpool/encrypted, created and
# unlocked at boot (Clevis + Tang) by Ansible, role zfs_encryption. Run
# `just pve-configure <node>` before the first apply: the dataset must exist.
# local-zfs (rpool/data, from the installer) stays, unencrypted, unused by the VMs.
resource "proxmox_storage_zfspool" "encrypted" {
  id             = "local-zfs-enc"
  nodes          = [var.proxmox_node]
  zfs_pool       = "rpool/encrypted"
  content        = ["images", "rootdir"]
  thin_provision = true
}
