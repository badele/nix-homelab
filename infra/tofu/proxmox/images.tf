# Bootstrap image: a Debian cloud image boots with the SSH key and static IPs
# from cloud-init, then clan machines install (nixos-anywhere, kexec) replaces
# it with NixOS. Imported into each VM disk at creation only.
resource "proxmox_download_file" "debian_cloud" {
  node_name    = var.proxmox_node
  datastore_id = "local" # content "import" enabled on the node
  content_type = "import"
  file_name    = "debian-13-genericcloud-amd64.qcow2"
  url          = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
  # "latest" changes over time: keep the downloaded file, it is only used to
  # create new VMs (NixOS replaces it right away).
  overwrite = false
}
