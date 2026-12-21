#!/bin/sh
# Cap the unwritten (dirty + writeback) page cache of NFS mounts.
# Usage: pve-nas-write-cap <max-bytes> <mountpoint>...
#
# The setting lives on the mount's backing device and is lost on every remount, and pvestatd
# mounts the stores outside systemd's control, so a timer reapplies it. Mounts that are absent
# are skipped: a NAS that is down is somebody else's alert.
set -eu
max_bytes=$1
shift
for mount in "$@"; do
  # Read /proc rather than stat the mount: statting a dead NFS server hangs.
  dev=$(awk -v m="$mount" '$5 == m {d = $3} END {print d}' /proc/self/mountinfo)
  [ -n "$dev" ] || continue
  bdi=/sys/class/bdi/$dev
  # A fresh mount has strict_limit 0. The kernel stores max_bytes as a share of
  # available memory, so it drifts by a few percent: only correct it beyond 10%.
  current=$(cat "$bdi/max_bytes")
  diff=$((current - max_bytes))
  [ "$diff" -ge 0 ] || diff=$((-diff))
  if [ "$(cat "$bdi/strict_limit")" = 1 ] && [ "$diff" -lt $((max_bytes / 10)) ]; then
    continue
  fi
  echo "$max_bytes" > "$bdi/max_bytes"
  # Without strict_limit the cap only applies once the whole host nears its dirty limit.
  echo 1 > "$bdi/strict_limit"
  echo "capped $mount ($dev) at $max_bytes bytes (was $current)"
done
