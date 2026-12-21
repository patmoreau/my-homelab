#!/usr/bin/env bash
# Tests for files/transmission-rpc-check.sh. Runs it against stubbed curl, systemctl, logger
# and pgrep in a temporary directory, so it needs no Transmission, no NAS and no root:
#   ansible/roles/transmission/tests/test-transmission-rpc-check.sh
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

expect() { # description expected actual
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1: expected '$2', got '$3'"
    failed=1
  fi
}

setup() { # http code the RPC answers with
  rm -rf "${work:?}"/*
  mkdir -p "$work/bin" "$work/state" "$work/out"
  sed -e "s#^out_dir=.*#out_dir=$work/out#" -e "s#^state_dir=.*#state_dir=$work/state#" \
    "$here/../files/transmission-rpc-check.sh" > "$work/check"
  printf '#!/bin/sh\nprintf %s\n' "$1" > "$work/bin/curl"
  printf '#!/bin/sh\necho "$@" >> %s/systemctl.log\n' "$work" > "$work/bin/systemctl"
  printf '#!/bin/sh\necho "$@" >> %s/logger.log\n' "$work" > "$work/bin/logger"
  printf '#!/bin/sh\nexit 1\n' > "$work/bin/pgrep"
  chmod +x "$work/bin/"*
  touch "$work/systemctl.log" "$work/logger.log"
}

probe() {
  PATH="$work/bin:$PATH" TRANSMISSION_RPC_USER=u TRANSMISSION_RPC_PASS=p \
    bash "$work/check" 2> "$work/stderr"
}

metric() { awk -v m="$1" '$1 == m {print $2}' "$work/out/transmission_rpc.prom" 2>/dev/null; }

setup 409
probe
expect "ShouldExitZeroWhenRpcAnswers" 0 $?
expect "ShouldReportUpWhenRpcAnswers" 1 "$(metric transmission_rpc_up)"

setup 000
probe
expect "ShouldExitZeroWhenOneProbeFails" 0 $?
expect "ShouldReportDownWhenOneProbeFails" 0 "$(metric transmission_rpc_up)"
expect "ShouldCountOneFailure" 1 "$(cat "$work/state/failures" 2>/dev/null)"
expect "ShouldLogFailureAgainstThreshold" 1 "$(grep -c 'consecutive failures: 1/3 (blocked in NFS: 0)$' "$work/logger.log")"
expect "ShouldNotRestartOnFirstFailure" "" "$(cat "$work/systemctl.log")"

probe
probe
expect "ShouldRestartOnceOnThirdFailure" "restart transmission.service" "$(cat "$work/systemctl.log")"

exit "$failed"
