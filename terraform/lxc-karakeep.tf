module "karakeep" {
  source = "./modules/lxc"

  name        = "karakeep"
  description = "Karakeep bookmarks (web, headless Chrome, Meilisearch)"
  vm_id       = var.lxc_vm_ids["karakeep"]

  # Three containers: web ~400 MB, headless Chrome 300-500 MB while crawling, Meilisearch
  # ~200 MB. Too much for lxc-tools' 1 GB, hence its own LXC.
  cpu_cores        = 2
  memory_dedicated = 3072
  memory_swap      = 512
  disk_size        = 8

  proxmox_node    = var.proxmox_node
  dns_server      = var.dns_server
  ip_eth0         = local.ip["karakeep"]
  ip_eth1         = local.ip_eth1["karakeep"]
  network_gateway = var.network_gateway
  ssh_public_key  = local.ssh_public_key
  lxc_template    = var.lxc_template
  storage_pool    = var.storage_pool

  proxmox_host_ip           = var.proxmox_host_ip
  proxmox_ssh_username      = var.proxmox_ssh_username
  terraform_ssh_private_key = var.terraform_ssh_private_key

  # Bookmarks, page archives and the Meilisearch index. Backed up by the
  # proxmox-backup-client role inside the container, so backup=0 (the default) here.
  mounts = [
    { host = "/mnt/containers/lxc-karakeep", mp = "/data" },
  ]
}
