# NixOS VMs of the node. Adding a VM = one entry here, then
# machines/<name>/ for clan (see README.md).
#
# One NIC per VM, on the VLAN of its role (INFRA.md, « Network plan »). Access
# from the other VLANs goes through the router (firewall), never through a
# second NIC. The first NIC carries the default route.
locals {
  vms = {
    k3s-priv-01 = {
      vm_id     = 101
      cores     = 4
      memory    = 10240 # MiB
      disk_size = 100   # GiB, thin provisioned on local-zfs-enc
      tags      = ["k3s", "private"]
      nics = [
        { bridge = "br-infra", address = "192.168.244.48/24", gateway = "192.168.244.254" },
      ]
    }
  }

  dns_servers = ["192.168.244.1"] # blocky (constellation), INFRA
}

resource "proxmox_virtual_environment_vm" "nixos" {
  for_each = local.vms

  name        = each.key
  description = "NixOS (clan), created by OpenTofu: infra/tofu/proxmox"
  node_name   = var.proxmox_node
  vm_id       = each.value.vm_id
  tags        = sort(concat(["nixos", "tofu"], each.value.tags))
  on_boot     = true

  machine       = "q35"
  bios          = "ovmf"
  scsi_hardware = "virtio-scsi-single"

  operating_system {
    type = "l26"
  }

  cpu {
    type  = "host" # single node, no live migration
    cores = each.value.cores
  }

  memory {
    dedicated = each.value.memory
  }

  efi_disk {
    datastore_id      = proxmox_storage_zfspool.encrypted.id
    type              = "4m"
    pre_enrolled_keys = false # no Secure Boot (NixOS)
  }

  disk {
    datastore_id = proxmox_storage_zfspool.encrypted.id
    interface    = "scsi0"
    import_from  = proxmox_download_file.debian_cloud.id
    size         = each.value.disk_size
    discard      = "on"
    iothread     = true
    ssd          = true
  }

  dynamic "network_device" {
    for_each = each.value.nics
    content {
      bridge = network_device.value.bridge
      model  = "virtio"
      # Fixed MAC: BC:24:11 (Proxmox prefix) : vm_id : NIC index
      mac_address = format("BC:24:11:%02X:%02X:%02X", floor(each.value.vm_id / 256), each.value.vm_id % 256, network_device.key)
    }
  }

  # NixOS enables the guest agent (services.qemuGuest); the Debian bootstrap
  # image does not have it: never wait for it, the IPs are static.
  agent {
    enabled = true
    wait_for_ip {
      disabled = true
    }
  }
  stop_on_destroy = true

  # Only used by the Debian bootstrap image, ignored by NixOS.
  initialization {
    datastore_id = proxmox_storage_zfspool.encrypted.id

    dns {
      servers = local.dns_servers
    }

    dynamic "ip_config" {
      for_each = each.value.nics
      content {
        ipv4 {
          address = ip_config.value.address
          gateway = ip_config.value.gateway
        }
      }
    }

    user_account {
      username = "debian"
      keys     = var.ssh_public_keys
    }
  }

  serial_device {} # console for debugging
}
