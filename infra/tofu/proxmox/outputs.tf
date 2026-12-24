output "vms" {
  description = "Address of the VMs and the clan install command"
  value = {
    for name, vm in local.vms : name => {
      vm_id   = vm.vm_id
      ip      = split("/", vm.nics[0].address)[0]
      install = "just nixos-install ${name} debian@${split("/", vm.nics[0].address)[0]}"
    }
  }
}
