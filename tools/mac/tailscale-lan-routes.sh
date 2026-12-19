#!/bin/sh
# Turn Tailscale "accept routes" off while this Mac sits on the home LAN, on elsewhere.
#
# The Flint 2 router advertises 192.168.8.0/24 to the tailnet. With accept-routes on, that
# route lands on utun and shadows en0 for the LAN the Mac is already on: "No route to host"
# to every homelab host after a reboot (docs/tailscale-lan-route-conflict.md). Away from
# home the same route is how the homelab is reached, so the setting must follow the network.
#
# Home = the Mac's own address on its default-route interface is in 192.168.8.0/24. macOS
# redacts the Wi-Fi SSID without location permission, so the subnet is the signal. Any other
# network using 192.168.8.0/24 would clash with the advertised route anyway, so off is right
# there too.
#
# Runs from a launchd agent on every network change (tools/mac/README.md).
#   --decide <ip>  print on | off | keep for a local IPv4 address (used by the tests)
set -eu

TAILSCALE=${TAILSCALE:-/usr/local/bin/tailscale}

decide() {
  case "$1" in
    "") echo keep ;;
    192.168.8.*) echo off ;;
    *) echo on ;;
  esac
}

local_ip() {
  iface=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')
  [ -n "$iface" ] || return 0
  ipconfig getifaddr "$iface" 2>/dev/null || true
}

current() {
  if "$TAILSCALE" debug prefs 2>/dev/null | grep -q '"RouteAll": true'; then
    echo on
  else
    echo off
  fi
}

log() { echo "$(date '+%Y-%m-%dT%H:%M:%S') $*"; }

if [ "${1:-}" = "--decide" ]; then
  decide "${2:-}"
  exit 0
fi

ip=$(local_ip)
want=$(decide "$ip")
[ "$want" = keep ] && exit 0

have=$(current)
[ "$want" = "$have" ] && exit 0

if [ "$want" = on ]; then flag=true; else flag=false; fi
"$TAILSCALE" set --accept-routes="$flag"
log "local ip ${ip}: accept-routes ${have} -> ${want}"
