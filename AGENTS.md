# my-homelab — Agent Instructions

Canonical instructions for any coding agent working in this repository. Everything shared
lives here (always loaded); the detailed per-lane checklists live in `docs/checklists/` —
see **Checklists** below.

## Project Overview

A Proxmox-based home server, managed as code in three lanes:

- **Terraform** (`terraform/`) — provisions unprivileged LXC containers on Proxmox via the
  `bpg/proxmox` provider.
- **Ansible** (`ansible/`) — configures services inside the LXCs (`site.yaml`) and the
  Proxmox host itself (`proxmox.yaml`). Services are rootful Podman containers managed by
  systemd Quadlet units, deployed by roles (Immich, Jellyfin, Vaultwarden, monitoring, …).
- **Tools** (`tools/`) — custom Node.js utilities (e.g. `service-watcher`) and Mac helpers
  (`tools/mac`, e.g. the Tailscale accept-routes switcher).

Host-level how-tos (GPU passthrough, VLANs, NFS mapping, the Proxmox host setup) live in
`docs/`.

## General Conventions

- LXC containers are named `lxc-<name>` (e.g. `lxc-media`, `lxc-tools`).
- Networks: primary `192.168.8.x` (eth0/vmbr0); secondary `192.168.50.x` (eth1/vmbr1).
- Ansible connects to LXCs as `root` with `~/.ssh/terraform_homelab`. The **Proxmox host**
  (`pve-homelab`) is the exception — it connects as `terraform-admin` with `become`.
- Podman is the only container runtime in the LXCs (no Docker, no Docker Compose). Each
  container is a Quadlet `.container` unit in `/etc/containers/systemd/`, templated by the
  role and started through systemd. Service config and env files live under
  `/opt/docker/<service>/` on each LXC.
- Secrets live in alphabetical order in `ansible/group_vars/all/vault.yaml` (gitignored plaintext), committed
  only in encrypted form as `vault.yaml.vault`.

## README Update Rule (Always Apply)

> **When you change a component, update the relevant README in the same change.**

| Change                                | README to update                |
| ------------------------------------- | ------------------------------- |
| Add / remove an LXC container         | `terraform/README.md`           |
| Modify a Terraform variable or module | `terraform/README.md`           |
| Add / remove an Ansible role          | `ansible/README.md`             |
| Add a vault secret                    | `ansible/README.md` vault table |
| Add a host to inventory               | `ansible/README.md`             |

## Diagram Update Rule (Always Apply)

> **When the homelab's shape changes, update `docs/diagrams/homelab.excalidraw` in the same
> change.** That covers adding, removing, renaming or moving an LXC or a service, changing an IP,
> network path (Cloudflare tunnel, Traefik, Tailscale, VLAN), storage (NAS, volumes) or an
> external host (gaming PC, router). Also update the root `README.md` LXC table.

How (uses the `excalidraw-skill`, canvas at `excalidraw.moreaulab.ca`):

1. `npx -y mcp-excalidraw-server snapshot save before-<change>`, then
   `import docs/diagrams/homelab.excalidraw --replace`.
2. Edit elements by id (`describe` lists them: `gw`, `media`, `design`, `nas`, …), keeping the
   layout and colour scheme. Check with `screenshot` — no truncated text, overlaps or arrows
   crossing boxes.
3. Re-export **both** files: `export --out docs/diagrams/homelab.excalidraw` and
   `screenshot --scale 2 --out docs/diagrams/homelab.png`. Commit them with the change.

## Monitoring Rule (Always Apply)

> **Every new service must be monitored on the Grafana "Homelab Services Health" board.**
> Add a blackbox probe for it in `ansible/roles/prometheus/templates/prometheus.yml.j2`
> (job `blackbox` for the container's LAN endpoint; also `blackbox_public` if it is reached
> through the Cloudflare tunnel) with a `service:` label, using its health endpoint where it
> has one. The board's "All Services" panel and homepage's "Services Health" down-count pick
> up every probe on their own; do not hand-add per-service tiles. Add the probe to the
> `ansible/README.md` probe tables in the same change, and check the target answers 2xx from
> `lxc-monitoring` before committing.

## Ansible Linting (Always Apply)

> Before committing any change under `ansible/`, run `cd ansible && ansible-lint` and
> ensure it reports **0 failures**. Fix findings first. Rule config is in
> `ansible/.ansible-lint` — only skip/exclude genuinely opinionated rules or non-Ansible
> files, never to silence a real issue.

## Working Agreements

- **Trunk-based:** commit directly to `main`. Do not create a feature branch unless the user
  explicitly asks for one.
- **Detection is not remediation:** a check for a known, mechanical fault must also repair
  it, with a two-strike guard so transients are never acted on. Keep alert-only for faults
  that need human judgement. When reporting a fix, say whether the fault was only detected
  or also remediated.

## Checklists

The full step-by-step checklists are on-demand. Read and follow the matching one before
working in that lane:

- **`docs/checklists/terraform.md`** — create / modify / remove an LXC container (Terraform).
- **`docs/checklists/ansible.md`** — create / modify / remove an Ansible role, plus vault,
  inventory, and host variables.

## Repository Instruction Layout

- `AGENTS.md` (this file) — canonical, always-loaded instructions for all agents.
- `CLAUDE.md` — one-line import of `AGENTS.md` so Claude Code loads the same file.
- `.claude/` — Claude Code only: settings, and `/terraform` and `/ansible` slash commands that
  point at the checklists, plus skills: `/deploy` and `/new-service` (end-to-end recipe for
  adding a service to an existing LXC), and `excalidraw-skill` (third-party, from
  `npx mcp-excalidraw-server install-skill`) to draw diagrams on the self-hosted canvas at
  `excalidraw.moreaulab.ca` — `settings.json` points the CLI there via `EXPRESS_SERVER_URL`.
  Export finished diagrams to `docs/diagrams/*.excalidraw`. The canvas holds one scene at a
  time: `/diagram-list` shows the saved diagrams and which one is loaded, `/diagram-switch`
  saves the canvas to its file and loads another (both run `.claude/scripts/diagrams.py`).
  Other agents do not need it.
- `docs/checklists/{terraform,ansible}.md` — the detailed on-demand checklists.
- `docs/` — host-level how-to references.
