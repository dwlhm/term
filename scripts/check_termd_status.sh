#!/bin/sh
# check_termd_status.sh <termctl>: law D4 — `termctl status` never starts a core.
# Run against the real binary, whose core helper sits beside it (a test binary
# has none, so it could not see a start). An empty session dir must stay
# without core.sock.
ctl=$1
dir=$(mktemp -d /tmp/td4.XXXXXX) || exit 1
trap 'rm -rf "$dir"' EXIT
TERM_SESSION_DIR="$dir" "$ctl" status >/dev/null 2>&1
TERM_SESSION_DIR="$dir" "$ctl" status --json >/dev/null 2>&1
sleep 1 # a started core would have bound its socket by now
if [ -e "$dir/core.sock" ]; then
	echo "D4: termctl status started a core ($dir/core.sock exists)"
	TERM_SESSION_DIR="$dir" "$ctl" daemon stop --all >/dev/null 2>&1
	exit 1
fi
echo "D4: termctl status started nothing"
