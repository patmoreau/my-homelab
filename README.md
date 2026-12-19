# My Homelab

Infrastructure-as-code for a Proxmox-based home server. LXC containers are provisioned with **Terraform** and configured with **Ansible**.

## Overview

![Homelab overview: network edge, Proxmox host with its LXC containers, NAS and gaming PC](docs/diagrams/homelab.png)

Source: [`docs/diagrams/homelab.excalidraw`](docs/diagrams/homelab.excalidraw). Open it on
`excalidraw.moreaulab.ca` (import) or excalidraw.com to edit, then re-export both files.
**Keep it current:** any change to containers, services, networking or storage updates this
diagram in the same change (see the Diagram Update Rule in `AGENTS.md`).

## Repository structure

| Directory    | Purpose                                                             |
| ------------ | ------------------------------------------------------------------- |
| `terraform/` | Provisions LXC containers on Proxmox via the `bpg/proxmox` provider |
| `ansible/`   | Configures Docker services inside each LXC container                |
| `tools/`     | Custom Node.js `service-watcher` utility, Mac helpers (`tools/mac`) |
| `docs/`      | Supplementary setup guides (GPU passthrough, NFS UID mapping, etc.) |

## LXC containers

| Container         | VMID | Primary IP   | Services                                                                                      |
| ----------------- | ---- | ------------ | --------------------------------------------------------------------------------------------- |
| lxc-gateway       | 110  | 192.168.8.40 | Traefik (reverse proxy), oauth2-proxy, Pocket ID (passkey SSO), Cloudflare tunnel             |
| lxc-media         | 111  | 192.168.8.41 | Jellyfin (GPU), Seerr, Radarr, Sonarr, Prowlarr, FlareSolverr, Transmission, Book Orbit, Filestash, service-watcher |
| lxc-essere        | 112  | 192.168.8.42 | Essere (Directus, web, Postgres), Umami, GitHub runner                                        |
| lxc-monitoring    | 113  | 192.168.8.43 | Prometheus, Loki, Grafana, Blackbox exporter, PVE exporter                                    |
| lxc-tools         | 114  | 192.168.8.44 | Homepage dashboards (home, maison), Mealie                                                    |
| lxc-vault         | 115  | 192.168.8.45 | Vaultwarden (Bitwarden-compatible)                                                            |
| lxc-immich        | 116  | 192.168.8.46 | Immich photo management, Immich Public Proxy (public share links)                             |
| lxc-homeassistant | 117  | 192.168.8.47 | Home Assistant, Matter Hub (eth2: IoT network 192.168.10.x via VLAN 10)                       |
| lxc-pbs           | 118  | 192.168.8.48 | Proxmox Backup Server (Debian 13)                                                             |
| lxc-holefeeder    | 119  | 192.168.8.49 | Holefeeder (API, web, Postgres, PowerSync), GitHub runner                                     |
| lxc-design        | 120  | 192.168.8.50 | Design tools: Penpot, Excalidraw canvas (LAN/Tailscale only)                                  |
| lxc-karakeep      | 121  | 192.168.8.51 | Karakeep bookmarks (web, headless Chrome, Meilisearch)                                        |

Every LXC except lxc-pbs also runs node_exporter, cAdvisor, Promtail and a read-only
socket proxy for Homepage. All services run as rootful Podman containers under systemd Quadlet.

## Quick start

```bash
# 1. Provision infrastructure
cd terraform
terraform init && terraform apply

# 2. Configure services
cd ansible
ansible-playbook -i inventory/hosts.yaml site.yaml
```

See [terraform/README.md](terraform/README.md) and [ansible/README.md](ansible/README.md) for full setup details.

## Networking

Routing is handled by a Flint 2 router (GL-MT6000)

- Primary network: `192.168.8.x` (Morindin_BlackTower)

  - WAN/LAN1 (2500 Mbps): pve (eth0 / vmbr0) — also carries VLAN 10 trunk to IoT network
  - LAN2 (): Apple TV
  - LAN3 (): Honeywell Gateway
  - LAN4 (): nas port 1
  - LAN5 (): nas port 2

- Guest network: `192.168.9.x` (Morindin_WhiteTower)
- IoT network: `192.168.10.x` (Morindin_GhenjeiTower)
- Direct network: `192.168.50.x`

  - pve (eth1 / vmbr1)
  - nas port 5

- All services are exposed via Traefik under `*.moreaulab.ca`
- `*.homelab.lan` is local DNS for direct host access (SSH, Proxmox API on `:8006`) that
  bypasses Traefik

### IoT VLAN trunk

The IoT network (`192.168.10.x`, VLAN 10) is trunked from the Flint 2 to the Proxmox host over the main LAN cable (Proxmox has no free NIC), then attached to LXC containers as `eth2`. This lets `lxc-homeassistant` reach IoT devices while keeping them isolated from the main LAN.

Full replication runbook — router trunk, Proxmox VLAN config, Terraform interface, and the proxy-ARP/firewall rules that let Home Assistant talk to isolated IoT devices — is in [docs/iot-vlan-network.md](docs/iot-vlan-network.md).

LXC containers that need IoT access set the `vlan_interfaces` parameter in their `terraform/lxc-<name>.tf`:

```hcl
vlan_interfaces = [
  { name = "eth2", bridge = "vmbr0", vlan = 10 }
]
```

## Services

The following services are configured in this homelab:

| Service             | Domain                                                               | Description                                                           |
| :------------------ | :------------------------------------------------------------------- | :-------------------------------------------------------------------- |
| **Traefik**         | [gateway.moreaulab.ca](https://gateway.moreaulab.ca)                 | Reverse proxy managing access to all services                         |
| **Homepage**        | [home.moreaulab.ca](https://home.moreaulab.ca)                       | Customizable dashboard for all homelab services                       |
| **Maison**          | [maison.moreaulab.ca](https://maison.moreaulab.ca)                   | French family dashboard (second Homepage), family-accessible apps only |
| **Jellyfin**        | [jellyfin.moreaulab.ca](https://jellyfin.moreaulab.ca)               | Media server for movies, TV, and other media                          |
| **Book Orbit**      | [books.moreaulab.ca](https://books.moreaulab.ca)                     | Web app for browsing and downloading eBooks                           |
| **Transmission**    | [transmission.moreaulab.ca](https://transmission.moreaulab.ca)       | BitTorrent client                                                     |
| **Filestash**       | [docs.moreaulab.ca](https://docs.moreaulab.ca)                       | Web-based file manager                                                |
| **Radarr**          | [radarr.moreaulab.ca](https://radarr.moreaulab.ca)                   | Movie library manager; sends downloads to Transmission                |
| **Sonarr**          | [sonarr.moreaulab.ca](https://sonarr.moreaulab.ca)                   | Series library manager; sends downloads to Transmission               |
| **Prowlarr**        | [prowlarr.moreaulab.ca](https://prowlarr.moreaulab.ca)               | Indexer manager; syncs its indexer list into Radarr and Sonarr        |
| **Immich**          | [photos.moreaulab.ca](https://photos.moreaulab.ca)                   | Self-hosted photo and video management                                |
| **Photo shares**    | [photos.clanmoreau.ca](https://photos.clanmoreau.ca)                 | Public Immich share links only (Immich Public Proxy, tunnel)          |
| **Penpot**          | [penpot.moreaulab.ca](https://penpot.moreaulab.ca)                   | Design tool, LAN/Tailscale only, invite-only                          |
| **Vaultwarden**     | [vault.moreaulab.ca](https://vault.moreaulab.ca)                     | Bitwarden-compatible password manager, LAN/Tailscale only             |
| **Grafana**         | [grafana.moreaulab.ca](https://grafana.moreaulab.ca)                 | Metrics and log dashboards (Prometheus + Loki)                        |
| **Prometheus**      | [prometheus.moreaulab.ca](https://prometheus.moreaulab.ca)           | Metrics collection and alerting                                       |
| **Essere**          | [essere.ca](https://essere.ca)                                       | Public site + Directus CMS (`admin.essere.ca`)                        |
| **Umami**           | [analytics.moreaulab.ca](https://analytics.moreaulab.ca)             | Cookieless web analytics for essere.ca                                |
| **Service Watcher** | [service-watcher.moreaulab.ca](https://service-watcher.moreaulab.ca) | Custom Node.js utility monitoring QNAP and other services             |
| **NAS**             | [nas.moreaulab.ca](https://nas.moreaulab.ca)                         | QNAP NAS web UI                                                       |
| **Proxmox VE**      | [pve.moreaulab.ca](https://pve.moreaulab.ca)                         | Hypervisor web UI                                                     |
| **Router**          | [router.moreaulab.ca](https://router.moreaulab.ca)                   | GL.iNet Flint 2 panel (LuCI on `:8443`)                               |
| **Home Assistant**  | [ha.moreaulab.ca](https://ha.moreaulab.ca)                           | Home automation platform                                              |
| **Matter Hub**      | [matter.moreaulab.ca](https://matter.moreaulab.ca)                   | Matter bridge for Google Home and Alexa (SSO)                         |
| **PBS**             | [pbs.moreaulab.ca](https://pbs.moreaulab.ca)                         | Enterprise backup solution for Proxmox                                |

### Volumes & Mounts

NFS shares from the NAS are mounted on the Proxmox host under `/mnt/pve/` and bind-mounted into LXC containers via Terraform:

| Host path (Proxmox)            | Container mount point | Used by                        |
| ------------------------------ | --------------------- | ------------------------------ |
| `/mnt/pve/nas-media`           | `/media`              | Jellyfin, Transmission, Radarr, Sonarr, Prowlarr, Filestash |
| `/mnt/pve/nas-photos`          | `/photos`             | Immich (read/write)            |
| `/mnt/containers/lxc-*`        | `/data`               | All LXCs (persistent app data) |

The whole `nas-media` export is bind-mounted **once**, at `/media`; its subdirectories
(`downloads`, `movies`, `tv`, `kids`, `holidays`, `les-mills`, …) are plain directories
inside that mount. Binding each subdirectory separately — as this used to — made every one
of them its own mount inside the container, so `rename(2)` between them failed with
`EXDEV` / `Invalid cross-device link` even though they share a single QNAP filesystem. That
broke all cross-directory moves, e.g. `downloads` → `kids` in Filestash and any
Transmission → Jellyfin workflow. The book library used to be a second export (`nas-books`)
nested at `/media/books`, which hit exactly that trap — `link(2)` from `downloads` into the
book library failed with `EXDEV` despite both living on the same QNAP volume. It was folded
into the `nas-media` share as a plain `books/` directory, so the container path is unchanged
and the whole tree is one mount again.

> Two bind mounts are two mounts even when the superblock is identical: `do_linkat` compares
> the mounts, not just the filesystem. This still bites the `book-orbit` container, which
> binds `/media/books` and `/media/downloads` separately — see the BookOrbit notes in
> `ansible/README.md`.
