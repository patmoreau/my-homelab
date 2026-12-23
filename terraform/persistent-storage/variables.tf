variable "proxmox_endpoint" {
  type = string
}

variable "proxmox_host_ip" {
  description = "Host IP address for Proxmox (used for SSH provisioner)"
  type        = string
}

variable "proxmox_token_id" {
  type      = string
  sensitive = false
}

variable "proxmox_token_secret" {
  type      = string
  sensitive = true
}

variable "proxmox_ssh_username" {
  type = string
}

variable "terraform_ssh_private_key" {
  type = string
}

variable "storage_volumes" {
  type = map(object({
    vmid         = number
    size         = string
    storage_name = string
    disk_name    = string
  }))
  default = {
    "lxc-media" = { vmid = 111, size = "10G", storage_name = "local-lvm", disk_name = "media-data" },
    # Torrent scratch, deliberately its own volume rather than more room on media-data:
    # an in-flight season pack is ~90G and torrents expand to fill whatever they are
    # given, so sharing with Radarr/Sonarr/Prowlarr state would put their databases one
    # oversized download away from ENOSPC. Same lesson as monitoring-data vs Grafana.
    "lxc-media-downloads" = { vmid = 111, size = "200G", storage_name = "local-lvm", disk_name = "media-downloads" },
    "lxc-essere"          = { vmid = 112, size = "10G", storage_name = "local-lvm", disk_name = "essere-data" },
    "lxc-monitoring"      = { vmid = 113, size = "8G", storage_name = "local-lvm", disk_name = "monitoring-data" },
    "lxc-vault"           = { vmid = 115, size = "2G", storage_name = "local-lvm", disk_name = "vault-data" },
    "lxc-immich"          = { vmid = 116, size = "25G", storage_name = "local-lvm", disk_name = "immich-data" },
    "lxc-homeassistant"   = { vmid = 117, size = "10G", storage_name = "local-lvm", disk_name = "homeassistant-data" },
    "lxc-holefeeder"      = { vmid = 119, size = "20G", storage_name = "local-lvm", disk_name = "holefeeder-data" },
    "lxc-design"          = { vmid = 120, size = "32G", storage_name = "local-lvm", disk_name = "design-data" },
    "lxc-karakeep"        = { vmid = 121, size = "20G", storage_name = "local-lvm", disk_name = "karakeep-data" },
    # Local cache of the r2-offsite S3 datastore. PBS caches data chunks there, not only
    # indexes, so it grows toward the size of the bucket: on lxc-pbs's 8G rootfs it reached
    # 4.8G and filled the disk to 95%. PBS recommends a dedicated 64-128G volume.
    "lxc-pbs-s3-cache" = { vmid = 118, size = "64G", storage_name = "local-lvm", disk_name = "pbs-s3-cache" },
  }
}
