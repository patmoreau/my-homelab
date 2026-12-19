module "persistent_storage" {
  source                    = "../modules/lxc-storage"
  proxmox_host_ip           = var.proxmox_host_ip
  proxmox_ssh_username      = var.proxmox_ssh_username
  terraform_ssh_private_key = var.terraform_ssh_private_key
  storage_volumes           = var.storage_volumes
}

# lxc-penpot was renamed lxc-design, and its LV vm-120-penpot-data renamed to
# vm-120-design-data by hand on the host (lvrename + fstab). This keeps the existing
# null_resource instead of re-running the provisioner under the new key.
moved {
  from = module.persistent_storage.null_resource.persistent_volumes["lxc-penpot"]
  to   = module.persistent_storage.null_resource.persistent_volumes["lxc-design"]
}
