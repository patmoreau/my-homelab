---
name: new-service
description: >
  Add a new self-hosted tool / service (e.g. Mealie, Filestash) to an existing homelab LXC
  end to end: Ansible role with Podman Quadlet unit, Traefik route, backup, Prometheus
  blackbox probe, Homepage tile, README, lint, deploy and verification. Use when the user
  asks to "add <app> to my <name> LXC", "host <app>", "deploy a new tool/service".
argument-hint: "<app> [to lxc-<name>]"
---

# Add a new service to the homelab

Arguments: `$ARGUMENTS` — the app and, ideally, the target LXC. If no LXC is given, pick the
one whose purpose fits (tools = internal utilities, media, homeassistant, …) and say which.
Creating a **new** LXC is out of scope: follow `docs/checklists/terraform.md` first.

Read `docs/checklists/ansible.md` before starting — it has the role skeleton
(`tasks/main.yaml`, `tasks/podman.yaml`, plain `templates/<name>.container`, `<name>.env.j2`).
This skill adds the decisions and integration points that checklist does not spell out.

## 1. Research (before writing anything)

- **Image + pinned tag.** Query the registry for the latest stable semver tag; never `:latest`
  alone. If upstream only publishes a rolling tag, pin `:latest@sha256:<digest>` (see
  `roles/filestash`). Example for ghcr:
  ```bash
  T=$(curl -s 'https://ghcr.io/token?scope=repository:<org>/<repo>:pull' | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
  curl -s -H "Authorization: Bearer $T" 'https://ghcr.io/v2/<org>/<repo>/tags/list?n=2000'
  ```
- **App facts:** listen port, data dir inside the container, DB (SQLite vs needs Postgres),
  health endpoint (check the image's own `HEALTHCHECK`; it must answer 2xx unauthenticated
  and *before* any setup wizard is finished), env vars for base URL / sign-up / workers / TZ,
  default admin credentials, and the **user the image runs as** (non-root image → data dir
  needs mode `0777` or a `User=` override).
- **What it talks to.** If the app calls other containers on the same host (e.g. a request
  manager → Radarr/Sonarr/Jellyfin), check how they validate the Host header: Radarr/Sonarr
  `AllowedHosts=*.moreaulab.ca` return 400 to bare IPs, and the router refuses to resolve
  moreaulab.ca names to private IPs. Fix with
  `PodmanArgs=--add-host <svc>.moreaulab.ca:<bridge-ip> …` (see `roles/radarr`, `roles/seerr`)
  and use those names in the app's settings.
- **Target LXC state** (`ssh -i ~/.ssh/terraform_homelab root@<ip>`): `free -m`, `df -h /`,
  `ss -ltnp` (port free?), and the bridge IPs actually in use:
  `podman inspect --format '{{.Name}} {{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $(podman ps -q) 2>/dev/null`. Sizing lives in `terraform/lxc-<name>.tf`; VMIDs in
  `terraform/variables.tf` (`lxc_vm_ids`). IPs in `ansible/inventory/hosts.yaml`.
- **Name collisions:** `grep -rn -i <app> ansible terraform docs`.

## 2. Decisions to make (state them to the user, don't silently assume)

Ask **auth** and **hostname** with `AskUserQuestion` before writing files — the user may
pick neither suggested option (Seerr ended up on `media.moreaulab.ca`). Then
`grep -rn '<host>.moreaulab' ansible` for a collision.

| Decision | Rule |
|---|---|
| Networking | `Network=host` on lxc-tools (and wherever homepage/cadvisor do it) — avoids podman 4.9 netns/DNAT leaks. Elsewhere, roles pin `IP=10.88.0.x` + `PublishPort=`; pick an IP unused **on that host** (`grep -rn 'IP=10.88' ansible/roles/*/templates`). |
| Data location | Persistent, non-reproducible data goes under `/data/<app>` if the LXC has a `/data` volume (`terraform/lxc-<name>.tf` `mounts`), else `/opt/docker/<app>/data` on rootfs. A **new top-level `/data/<app>` must be pre-created on pve-homelab** (the volume root is outside the container idmap, container root gets EPERM): copy the host-side owner of a sibling, never guess it — `ssh terraform-admin@192.168.8.10 'ls -ln /mnt/containers/lxc-<name>'` then `sudo install -d -o <uid> -g <gid> -m 0777 /mnt/containers/lxc-<name>/<app>` (lxc-media: `3000:100`). Note the command in the role's task comment and the README. |
| Backup | **No vzdump job exists** — LXC rootfs and `/data` (`backup=0`) are NOT backed up by Proxmox. Real backup = `proxmox-backup-client` role on that host. If the host lacks it, add it to the host's play in `site.yaml`; if the data is not under `/data`, set `pbs_backup_path` / `pbs_backup_archive_name` in `host_vars/lxc-<name>.yaml`. If the host already backs up `/data` and the data is elsewhere, raise it with the user. Verify with `ssh root@<pve> 'sudo cat /etc/pve/jobs.cfg'` rather than assuming. |
| Auth in front | Default: `oauth2-auth@file` middleware on the Traefik router. Skip it only when the app has its own login **and** needs non-browser access (API tokens, mobile apps, share links) — and say why in a comment. |
| Domain | `<something>.moreaulab.ca` — wildcard split DNS already points at Traefik (192.168.8.40); no DNS change needed. Public (non-moreaulab) domains go through the Cloudflare tunnel (`roles/cloudflare`) — ask first. |
| Secrets | Only via `vault_<app>_<field>` in `group_vars/all/vault.yaml` → `./vault.sh encrypt` → README vault table. Never in the `.container` file. |
| Memory | If `available` minus the app's footprint leaves < ~300 MB, propose a Terraform memory bump instead of deploying. Cap workers (e.g. `WEB_CONCURRENCY=1`) on small LXCs. |

## 3. Files to touch (all in one change)

1. `ansible/roles/<app>/tasks/main.yaml`, `tasks/podman.yaml` — per checklist; restart on
   unit **or** env change.
2. `ansible/roles/<app>/templates/<app>.container` — plain, no Jinja (Renovate bumps `Image=`).
   `<app>.env.j2` for TZ / URLs / secrets, mode `0600`.
3. `ansible/site.yaml` — add the role to the host's `Deploy <X>` play (+ `proxmox-backup-client`
   if step 2 required it).
4. `ansible/host_vars/lxc-<name>.yaml` — only if backup path or per-host values differ.
5. **Traefik:** `ansible/roles/traefik/templates/conf.d/<app>.yaml.j2` (router + service using
   `hostvars['lxc-<name>']['ansible_host']`) **and** add `<app>.yaml` to
   `roles/traefik/defaults/main.yaml` `traefik_conf_files` — that list is authoritative; files
   not listed are deleted.
6. **Monitoring (mandatory, AGENTS.md):** probe in
   `ansible/roles/prometheus/templates/prometheus.yml.j2`, job `blackbox`, with
   `service: '<app>'`, health endpoint not the SPA root. Module per checklist table (401 UI →
   `http_2xx_or_401`). Add `blackbox_public` too if exposed via the tunnel.
7. **Homepage tile:** `ansible/roles/homepage/config/services.yaml` with `server: lxc-<name>`,
   `container: <app>`, `proxmoxVMID`, no `siteMonitor`. Requirements:
   - the host must run `socket-proxy` (play in `site.yaml`), be in
     `roles/homepage/config/docker.yaml`, and be in the socket-proxy probe loop in
     `prometheus.yml.j2`;
   - if the group now has > 2 services, set `columns: 4` in `roles/homepage/config/settings.yaml`;
   - check the running Homepage build supports the widget type before using it:
     `ssh root@192.168.8.44 'podman exec homepage grep -rhoE "\"<type>\"" /app/.next/server | sort | uniq -c'`;
   - if the widget needs a key the app only generates after setup, ship the tile without it
     (comment `# Widget pending: …`) and list it as a follow-up. When the user adds
     `vault_<app>_api_key`: add `HOMEPAGE_VAR_<APP>_API_KEY={{ vault_<app>_api_key }}` to
     `roles/homepage/templates/homepage.env.j2`, the widget block (`key: {{HOMEPAGE_VAR_…}}`),
     a README vault-table row (alphabetical), run `./vault.sh encrypt`, deploy `lxc-tools`.
8. **`ansible/README.md`:** a `## <App> (lxc-<name>)` section (what/where, auth choice, data +
   backup, first-login credentials, and a setup-wizard table of host/port/key values when the
   app needs wiring to other services), probe table row, any changed role-host rows (e.g.
   socket-proxy coverage, probe counts), vault rows if secrets were added.

## 4. Lint, deploy, verify

```bash
cd ansible && ansible-lint          # must be 0 failures
ansible-playbook -i inventory/hosts.yaml site.yaml --limit lxc-<name>,lxc-gateway,lxc-monitoring,lxc-tools
```

`lxc-tools` is in the limit because that is where Homepage runs — leave it out and the new
tile never ships (it happened with Seerr).

Then verify at the app layer, from `lxc-monitoring` (that's where probes run):
- `curl -s -o /dev/null -w '%{http_code}' http://<lxc-ip>:<port><health>` → 200
- `curl -s -o /dev/null -w '%{http_code}' https://<app>.moreaulab.ca/` → 200 (or 302 to SSO)
- `systemctl is-active <app>` on the LXC; `free -m` after start
- backup: `systemctl start pbs-backup.service` then `journalctl -u pbs-backup.service -n 5`
- inter-container names (if `--add-host` used):
  `podman exec <app> wget -q -S -O /dev/null http://radarr.moreaulab.ca:7878/ping 2>&1 | grep -m1 HTTP` → 200
- widget (once keyed): `ssh root@192.168.8.44 'curl -s "http://localhost:3000/api/services/proxy?group=<Group>&service=<Tile>&endpoint=<endpoint>"'` returns JSON, not an error
- Prometheus: `curl -s http://192.168.8.43:9090/api/v1/query --data-urlencode 'query=probe_success{service="<app>"}'` → 1

## 5. Report and commit

- Report: URL, what was wired, backup status, memory headroom, first-login creds to change,
  follow-ups (widget API key, OIDC). Be explicit about anything not verified.
- Before committing a vault change: `git check-ignore -q ansible/group_vars/all/vault.yaml`
  (plaintext must be ignored) and stage only `vault.yaml.vault`.
- Commit to `main` only when the user says so (Conventional Commit `feat(<app>): …`, body
  listing the integration points). Do **not** push unless asked.
