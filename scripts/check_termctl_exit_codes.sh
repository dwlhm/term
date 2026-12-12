#!/bin/sh
# check_termctl_exit_codes.sh <termctl>: law C4 (Term core Spec v0, tab
# termctl; docs/SPEC.md §3.4) — each condition gives its exit code. Runs the
# real binary in a sandbox session dir of its own (AGENTS.md), so the user's
# Term is not touched; its core exits once the last session ends.
ctl=$1
dir=$(mktemp -d /tmp/tc4.XXXXXX) || exit 1
export TERM_SESSION_DIR="$dir"
fail=0
ids=""
lease_pid=""
cleanup() {
	for id in $ids; do "$ctl" kill "$id" >/dev/null 2>&1; done
	[ -n "$lease_pid" ] && kill "$lease_pid" 2>/dev/null
	rm -rf "$dir" # the mktemp dir above
}
trap cleanup EXIT

# expect <code> <what> <command...>
expect() {
	want=$1; what=$2; shift 2
	"$@" >/dev/null 2>&1 </dev/null
	got=$?
	if [ "$got" -eq "$want" ]; then echo "C4 ok   $want $what"; else echo "C4 FAIL $what: exit $got, want $want"; fail=1; fi
}

long=$("$ctl" new -- /bin/sleep 30) || { echo "C4: cannot start a session"; exit 1; }
ids="$long"
expect 0 "success: read a running session" "$ctl" read "$long"
expect 2 "bad arguments" "$ctl" read "$long" --no-such-flag
expect 2 "bad arguments: send of nothing" "$ctl" send "$long"
expect 1 "the operation failed: kill a session that is not there" "$ctl" kill 999999
expect 3 "timeout: --until prompt on a program that never prompts" "$ctl" read "$long" --until prompt -t 0.5
short=$("$ctl" new -- /bin/sh -c '/bin/sleep 0.5') && ids="$ids $short"
expect 4 "the session ended first: --until text on a program that exits" "$ctl" read "$short" --until 'text:never-printed' -t 10
"$ctl" lease "$long" >/dev/null 2>&1 </dev/null &
lease_pid=$!
sleep 0.5
expect 5 "rejected: send while another client holds the lease" "$ctl" send "$long" x
exit $fail
