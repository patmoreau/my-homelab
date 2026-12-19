# Was lxc-penpot until it also took Excalidraw. The moved block keeps the existing container
# (VMID 120) instead of destroying it and creating a new one under the new address.
moved {
  from = module.penpot
  to   = module.design
}

module "design" {
  source = "./modules/lxc"

  name        = "design"
  description = "Design tools: Penpot, Excalidraw (Tailscale/LAN only)"
  vm_id       = var.lxc_vm_ids["design"]

  cpu_cores        = 2
  memory_dedicated = 6144
  memory_swap      = 1024
  disk_size        = 24

  proxmox_node    = var.proxmox_node
  dns_server      = var.dns_server
  ip_eth0         = local.ip["design"]
  ip_eth1         = local.ip_eth1["design"]
  network_gateway = var.network_gateway
  ssh_public_key  = local.ssh_public_key
  lxc_template    = var.lxc_template
  storage_pool    = var.storage_pool

  proxmox_host_ip           = var.proxmox_host_ip
  proxmox_ssh_username      = var.proxmox_ssh_username
  terraform_ssh_private_key = var.terraform_ssh_private_key

  # Postgres data and uploaded assets are not reproducible, so this volume is included in
  # PBS backups (backup = true), unlike the default /data mounts.
  mounts = [
    { host = "/mnt/containers/lxc-design", mp = "/data", backup = true },
  ]
}
