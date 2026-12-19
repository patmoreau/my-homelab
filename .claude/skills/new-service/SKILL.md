---
name: new-service
description: >
  Add a new self-hosted tool / service (e.g. Mealie, Seerr, Karakeep) to the homelab end to
  end, on an existing LXC or a new one: Terraform LXC + data volume when needed, Ansible role
  with Podman Quadlet units, Traefik route, backup, Prometheus blackbox probe, Homepage tile,
  README, lint, deploy and verification. Use when the user
  asks to "add <app> to my <name> LXC", "host <app>", "deploy a new tool/service".
argument-hint: "<app> [to lxc-<name>]"
---

# Add a new service to the homelab

Arguments: `$ARGUMENTS` — the app and, ideally, the target LXC. If no LXC is given, pick the
one whose purpose fits (tools = internal utilities, media, homeassistant, …) and say which.
If the target LXC is too small, offer a resize **or** a dedicated LXC; if the user picks a new
LXC, do **section 2b** first (it follows `docs/checklists/terraform.md` plus the gotchas below).

Read `docs/checklists/ansible.md` before starting — it has the role skeleton
(`tasks/main.yaml`, `tasks/podman.yaml`, plain `templates/<name>.container`, `<name>.env.j2`).
This skill adds the decisions and integration points that checklist does not spell out.

## 1. Research (before writing anything)

- **Image + pinned tag.** Query the registry for the latest stable semver tag; never `:latest`
  alone. If upstream only publishes a rolling tag, pin `:latest@sha256:<digest>` (see
  `roles/filestash`). Example for ghcr:
  ```bash
  T=$(curl -s 'https://ghcr.io/token?scope=repository:<org>/<repo>:pull' | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
  # ghcr caps a page at 1000 tags no matter what n= says, with no hint the list is cut —
  # page with &last=<last tag> until a page comes back short. Pocket ID has >1000 tags, and
  # reading only page 1 picked v2.5.0 when v3.0.0 was out.
  last=''; while :; do
    page=$(curl -s -H "Authorization: Bearer $T" "https://ghcr.io/v2/<org>/<repo>/tags/list?n=1000${last:+&last=$last}" | python3 -c 'import sys,json;print("\n".join(json.load(sys.stdin)["tags"] or []))')
    echo "$page"; [ "$(echo "$page" | grep -c .)" -lt 1000 ] && break; last=$(echo "$page" | tail -1)
  done | grep -E '^v?[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -5
  ```
  Then read the release notes of the newest **major** (`gh release view <tag> -R <org>/<repo>`):
  new majors often change the runtime user, volumes or env names.
  Docker Hub: list tags with
  `curl -s 'https://hub.docker.com/v2/repositories/<org>/<repo>/tags?page_size=30&ordering=last_updated'`;
  get a digest with a token from `https://auth.docker.io/token?service=registry.docker.io&scope=repository:<org>/<repo>:pull`
  and `curl -sI … https://registry-1.docker.io/v2/<org>/<repo>/manifests/<tag>` (`docker-content-digest`).
  Pin `<tag>@sha256:…` when upstream rebuilds a tag in place (e.g. `zenika/alpine-chrome:124`).
  gcr.io often refuses anonymous tag listing — look for a Docker Hub mirror.
- **Image config without pulling** (user, port, healthcheck, default env): fetch the amd64
  manifest from the index, then its `config` blob, and read `.config.User`, `ExposedPorts`,
  `Healthcheck`, `Env`.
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
- **Multi-container apps** (web + browser + search/DB, like Karakeep): list every sidecar, its
  image, port and memory. The sum decides whether the LXC fits.
- **Name collisions:** `grep -rn -i <app> ansible terraform docs`.

## 2. Decisions to make (state them to the user, don't silently assume)

Ask **auth**, **hostname**, **sizing** (when tight) and optional features (e.g. AI tagging that
needs a paid key — default off) with one `AskUserQuestion` before writing files — the user may
pick neither suggested option (Seerr ended up on `media.moreaulab.ca`). Then
`grep -rn '<host>.moreaulab' ansible` for a collision.

| Decision | Rule |
|---|---|
| Networking | `Network=host` on lxc-tools (and wherever homepage/cadvisor do it) — avoids podman 4.9 netns/DNAT leaks. Elsewhere, roles pin `IP=10.88.0.x` + `PublishPort=`; pick an IP unused **on that host** (`grep -rn 'IP=10.88' ansible/roles/*/templates`; on a fresh LXC start at `.241`). **Sidecars get a pinned IP and no `PublishPort`** — headless Chrome's DevTools (9222) is unauthenticated remote control, Meilisearch/DBs need no LAN access; the app reaches them by bridge IP in its env. |
| Data location | Persistent, non-reproducible data goes under `/data/<app>` if the LXC has a `/data` volume (`terraform/lxc-<name>.tf` `mounts`), else `/opt/docker/<app>/data` on rootfs. A **new top-level `/data/<app>` must be pre-created on pve-homelab** (the volume root is outside the container idmap, container root gets EPERM): copy the host-side owner of a sibling, never guess it — `ssh terraform-admin@192.168.8.10 'ls -ln /mnt/containers/lxc-<name>'` then `sudo install -d -o <uid> -g <gid> -m 0777 /mnt/containers/lxc-<name>/<app>` (lxc-media: `3000:100`). Note the command in the role's task comment and the README. |
| Backup | **No vzdump job exists** — LXC rootfs and `/data` (`backup=0`) are NOT backed up by Proxmox. Real backup = `proxmox-backup-client` role on that host. If the host lacks it, add it to the host's play in `site.yaml`; if the data is not under `/data`, set `pbs_backup_path` / `pbs_backup_archive_name` in `host_vars/lxc-<name>.yaml`. If the host already backs up `/data` and the data is elsewhere, raise it with the user. Verify with `ssh root@<pve> 'sudo cat /etc/pve/jobs.cfg'` rather than assuming. |
| Auth in front | Default: `oauth2-auth@file` middleware on the Traefik router. Skip it only when the app has its own login **and** needs non-browser access (API tokens, mobile apps, share links) — and say why in a comment. |
| Domain | `<something>.moreaulab.ca` — wildcard split DNS already points at Traefik (192.168.8.40); no DNS change needed. Public (non-moreaulab) domains go through the Cloudflare tunnel (`roles/cloudflare`) — ask first. |
| Secrets | Only via `vault_<app>_<field>` in `group_vars/all/vault.yaml` → `./vault.sh encrypt` → README vault table. Never in the `.container` file. App-internal secrets (session secret, search master key) you can generate yourself straight into `vault.yaml` with Python `secrets.token_hex(32)` — **never print the values**. The file is only *mostly* sorted (e.g. `vault_umami_app_secret` sits among the f's), so don't insert "before the first larger key": list key names (`grep -nE '^vault_[a-z0-9_]+:' … \| cut -d: -f1,2`) and place by hand between the right neighbours. Leave pre-existing disorder alone. |
| Memory | If `available` minus the app's footprint leaves < ~300 MB (or swap is already in use), don't deploy: offer a Terraform resize or a dedicated LXC (section 2b). Cap workers (e.g. `WEB_CONCURRENCY=1`) on small LXCs. |
| Backup scope | Exclude data the app can rebuild (search indexes, caches) with `pbs_backup_excludes` in `host_vars` (see `lxc-monitoring`, `lxc-karakeep`), and say how to rebuild it in the README. |

## 2b. New LXC (only when the user chose one)

Follow `docs/checklists/terraform.md` (module file, the **three** maps in `variables.tf`, **both**
output blocks in `outputs.tf`, inventory, README table). On top of it:

1. **Capacity + addresses:** `ssh terraform-admin@192.168.8.10 'free -g; sudo pvesm status | grep local-lvm; sudo pct list'`
   (thin pool free matters, not `vgs` free); next VMID / `.8.x` / `.50.x` after the current max,
   and `ping -c1 -W1` both IPs to confirm they're unused.
2. **Data volume:** add `"lxc-<name>" = { vmid, size, storage_name = "local-lvm", disk_name = "<name>-data" }`
   to `terraform/persistent-storage/variables.tf`, and `mounts = [{ host = "/mnt/containers/lxc-<name>", mp = "/data" }]`
   in the module (default `backup=0`; real backup = `proxmox-backup-client` on `/data`). Add a row to
   the volume table in `terraform/README.md`. Apply **persistent-storage first** (its own dir/state).
3. **Main apply:** `terraform init` first if Renovate bumped `.terraform.lock.hcl` ("Required plugins
   are not installed"). Run `terraform plan`; if it also wants to change existing containers
   (provider-default drift such as `replicate false -> true`), **don't** apply it as a side effect:
   `terraform apply -target=module.<name>` and report the drift for the user to decide.
4. **SSH host key:** IPs get reused, so the first SSH may hit "REMOTE HOST IDENTIFICATION HAS
   CHANGED". Never just delete the line: compare with
   `ssh terraform-admin@192.168.8.10 'sudo pct exec <vmid> -- ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'`;
   only on a match run `ssh-keygen -R <ip>` and reconnect with `-o StrictHostKeyChecking=accept-new`.
   Report it.
5. **Ansible host wiring:** inventory under `lxc`; `site.yaml` — add `'!lxc-<name>'` to the
   `Provision all LXC` exclusion list (a YAML list; the old one-line pattern broke the 160-char
   `yaml[line-length]` rule), add the host to `Provision Podman LXC`, and a new
   `Deploy <Name>` play with the role + `proxmox-backup-client`. node_exporter/cadvisor scrape
   targets and the `socket-proxy` play pick the host up automatically (`groups['lxc']`,
   `lxc:!lxc-pbs`), but **`roles/homepage/config/docker.yaml` and the socket-proxy probe loop in
   `prometheus.yml.j2` are hand-maintained** — add it to both, and bump the socket-proxy count in
   the README probe table.
6. A new LXC has no `nas_idmap`, so container root owns `/data` and the role can create
   `/data/<app>` itself — no pre-create on the PVE host (that's only for idmapped volumes like
   lxc-media).

## 3. Files to touch (all in one change)

1. `ansible/roles/<app>/tasks/main.yaml`, `tasks/podman.yaml` — per checklist; restart on
   unit **or** env change.
2. `ansible/roles/<app>/templates/<app>.container` — plain, no Jinja (Renovate bumps `Image=`).
   `<app>.env.j2` for TZ / URLs / secrets, mode `0600`.
3. `ansible/site.yaml` — add the role to the host's `Deploy <X>` play (+ `proxmox-backup-client`
   if step 2 required it). Multi-container roles: one `.container` per unit, deploy them in a
   loop, `Requires=`/`After=` the sidecars in the main unit, and restart every unit when the
   shared env file changes (see `roles/karakeep/tasks/podman.yaml`).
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

9. **Diagram (AGENTS.md Diagram Update Rule):** add the service to its LXC box in
   `docs/diagrams/homelab.excalidraw` (new LXC: a new box in the host zone), re-export the
   `.excalidraw` and `homelab.png`, and update the root `README.md` LXC table.

## 4. Lint, deploy, verify

```bash
cd ansible && ansible-lint          # must be 0 failures (watch yaml[line-length] > 160)
ansible-playbook -i inventory/hosts.yaml site.yaml --limit lxc-<name>,lxc-gateway,lxc-monitoring,lxc-tools
```

`lxc-tools` is in the limit because that is where Homepage runs — leave it out and the new
tile never ships (it happened with Seerr).

Then verify at the app layer, from `lxc-monitoring` (that's where probes run):
- `curl -s -o /dev/null -w '%{http_code}' http://<lxc-ip>:<port><health>` → 200
- `curl -s -o /dev/null -w '%{http_code}' https://<app>.moreaulab.ca/` → 200 (or 302 to SSO)
- `systemctl is-active <app>` on the LXC; `free -m` after start
- backup: `systemctl start pbs-backup.service` then `journalctl -u pbs-backup.service -n 5`
- sidecars not exposed: `curl -s -m3 http://<lxc-ip>:<sidecar-port>/` from lxc-monitoring must
  fail to connect; then from inside the app container confirm it reaches each sidecar (app
  logs, or `podman exec <app> wget -qO- http://<sidecar-ip>:<port>/health`)
- inter-container names (if `--add-host` used):
  `podman exec <app> wget -q -S -O /dev/null http://radarr.moreaulab.ca:7878/ping 2>&1 | grep -m1 HTTP` → 200
- widget (once keyed): `ssh root@192.168.8.44 'curl -s "http://localhost:3000/api/services/proxy?group=<Group>&service=<Tile>&endpoint=<endpoint>"'` returns JSON, not an error
- Prometheus: `curl -s http://192.168.8.43:9090/api/v1/query --data-urlencode 'query=probe_success{service="<app>"}'` → 1

## 5. Report and commit

- Report: URL, what was wired, backup status, memory headroom, first-login creds to change,
  follow-ups (widget API key, OIDC). Be explicit about anything not verified.
- Report Terraform drift you skipped with `-target`, and any pre-existing mess you left
  alone (e.g. vault ordering), so the user decides.
- Before committing: `git check-ignore -q` must succeed for `ansible/group_vars/all/vault.yaml`,
  `terraform/terraform.tfstate` and `terraform/terraform.tfvars`; stage only `vault.yaml.vault`.
- Commit to `main` only when the user says so (Conventional Commit `feat(<app>): …`, body
  listing the integration points). Do **not** push unless asked.
