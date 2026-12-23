#!/usr/bin/env bash
# Checks that the frontend's access log never holds the MCP userToken. Runs the pinned
# penpot-frontend image with the role's nginx overrides mounted where the Quadlet unit mounts
# them. Needs Docker, no homelab access:
#   ansible/roles/penpot/tests/test-nginx-token-redaction.sh
set -uo pipefail

role=$(cd "$(dirname "$0")/.." && pwd)
unit=$role/templates/penpot-frontend.container
image=$(sed -n 's/^Image=//p' "$unit")
failed=0

expect_log() { # description pattern
  if grep -qF -- "$2" <<< "$access"; then echo "ok   $1"; else
    echo "FAIL $1: no access log line contains '$2' in:"; echo "$access"; failed=1
  fi
}

mounts=()
while IFS=: read -r host target _; do
  mounts+=(-v "$role/files/penpot-$(basename "$host"):$target:ro")
done < <(sed -n 's#^Volume=\(.*/etc/nginx/overrides/.*\)#\1#p' "$unit")

# Same loopback URIs as the role sets: nginx refuses to start on a name it cannot resolve.
id=$(docker run -d -p 127.0.0.1::8080 -e PENPOT_BACKEND_URI=http://127.0.0.1:6060 \
  -e PENPOT_EXPORTER_URI=http://127.0.0.1:6061 -e PENPOT_FLAGS=enable-mcp \
  -e PENPOT_ADMIN_CONSOLE_URI=http://127.0.0.1:3000 "${mounts[@]}" "$image") || exit 1
trap 'docker rm -f "$id" > /dev/null' EXIT

base=http://$(docker port "$id" 8080/tcp | head -1)
up=
for _ in $(seq 30); do
  curl -s -o /dev/null "$base/plain?a=1" 2> /dev/null && up=1 && break
  sleep 1
done
if [ -z "$up" ]; then
  echo "FAIL nginx did not start:"; docker logs --tail 5 "$id" 2>&1; exit 1
fi
curl -s -o /dev/null -X POST "$base/mcp/stream?userToken=s3cr3t.abc-_1"
curl -s -o /dev/null "$base/mcp/sse?x=1&userToken=s3cr3t.abc-_1&y=2"
sleep 1
access=$(docker logs "$id" 2> /dev/null)

if grep -q s3cr3t <<< "$access"; then
  echo "FAIL the access log holds the token"; failed=1
else
  echo "ok   the access log does not hold the token"
fi
expect_log "redacts the token as the only parameter" '"POST /mcp/stream?userToken=<redacted> HTTP/1.1" 502'
expect_log "keeps the other parameters" '"GET /mcp/sse?x=1&userToken=<redacted>&y=2 HTTP/1.1" 502'
expect_log "leaves other requests alone" '"GET /plain?a=1 HTTP/1.1"'
expect_log "keeps the upstream fields" 'us=502'
exit "$failed"
