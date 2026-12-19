#!/bin/sh
# Tests for the accept-routes decision in tailscale-lan-routes.sh.
# Run: sh tools/mac/test-tailscale-lan-routes.sh
here=$(cd "$(dirname "$0")" && pwd)
script="$here/tailscale-lan-routes.sh"
fails=0

expect() { # <local ip> <expected decision>
  got=$(sh "$script" --decide "$1")
  if [ "$got" = "$2" ]; then
    echo "ok   $1 -> $2"
  else
    echo "FAIL $1: expected '$2', got '$got'"
    fails=$((fails + 1))
  fi
}

# On the home LAN the router's 192.168.8.0/24 route must not shadow en0.
expect 192.168.8.186 off
expect 192.168.8.2 off
expect 192.168.8.254 off
# Anywhere else the subnet route is how the homelab is reached.
expect 10.0.0.5 on
expect 172.20.10.3 on
expect 192.168.9.12 on
# Prefix lookalikes must not count as home.
expect 192.168.80.5 on
expect 192.168.88.1 on
expect 192.168.18.7 on
# No address (offline, no default route): leave the setting alone.
expect "" keep

if [ "$fails" -ne 0 ]; then
  echo "$fails failed"
  exit 1
fi
echo "all passed"
