output "lxc_ips" {
  value = {
    gateway       = module.gateway.ip
    media         = module.media.ip
    essere        = module.essere.ip
    monitoring    = module.monitoring.ip
    tools         = module.tools.ip
    vault         = module.vault.ip
    immich        = module.immich.ip
    homeassistant = module.homeassistant.ip
    pbs           = module.pbs.ip
    holefeeder    = module.holefeeder.ip
    penpot        = module.penpot.ip
    karakeep      = module.karakeep.ip
  }
}

output "lxc_ids" {
  value = {
    gateway       = module.gateway.vm_id
    media         = module.media.vm_id
    essere        = module.essere.vm_id
    monitoring    = module.monitoring.vm_id
    tools         = module.tools.vm_id
    vault         = module.vault.vm_id
    immich        = module.immich.vm_id
    homeassistant = module.homeassistant.vm_id
    pbs           = module.pbs.vm_id
    holefeeder    = module.holefeeder.vm_id
    penpot        = module.penpot.vm_id
    karakeep      = module.karakeep.vm_id
  }
}
