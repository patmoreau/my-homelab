# Mac helpers

## tailscale-lan-routes

Keeps Tailscale's subnet route from shadowing the home LAN on the MacBook. At home (own
address in `192.168.8.0/24`) it runs `tailscale set --accept-routes=false`; anywhere else
`--accept-routes=true`, so the homelab is still reachable through the Flint 2 subnet
router. Background and diagnosis: [docs/tailscale-lan-route-conflict.md](../../docs/tailscale-lan-route-conflict.md).

A launchd agent runs it at login, on every network change (`WatchPaths` on
`/Library/Preferences/SystemConfiguration`) and every 5 minutes as a fallback. It only calls
`tailscale set` when the setting has to change, and logs each switch to
`/tmp/tailscale-lan-routes.log`.

Install (no sudo):

```bash
install -m 0755 tools/mac/tailscale-lan-routes.sh ~/.local/bin/tailscale-lan-routes
cp tools/mac/ca.moreaulab.tailscale-lan-routes.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/ca.moreaulab.tailscale-lan-routes.plist
```

Update after editing the script: re-run the `install` line. Remove:

```bash
launchctl bootout gui/$(id -u)/ca.moreaulab.tailscale-lan-routes
rm ~/Library/LaunchAgents/ca.moreaulab.tailscale-lan-routes.plist ~/.local/bin/tailscale-lan-routes
```

Tests (decision logic only): `sh tools/mac/test-tailscale-lan-routes.sh`.

Needs the Tailscale CLI at `/usr/local/bin/tailscale` (override with `TAILSCALE=`).
