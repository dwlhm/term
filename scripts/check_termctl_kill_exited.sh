#!/bin/sh
# check_termctl_kill_exited.sh <termctl>: `termctl kill --exited` removes
# every exited session, prints each removed id, and leaves running ones
# (docs/internal/TERMCTL_SPEC.md §3.1). Runs the real binary in a sandbox
# session dir of its own (AGENTS.md), so the user's Term is not touched.
ctl=$1
dir=$(mktemp -d /tmp/tke.XXXXXX) || exit 1
export TERM_SESSION_DIR="$dir"
fail=0
ids=""
cleanup() {
	for id in $ids; do "$ctl" "$id" kill >/dev/null 2>&1; done
	rm -rf "$dir" # the mktemp dir above
}
trap cleanup EXIT

ok() { echo "KE ok   $1"; }
bad() { echo "KE FAIL $1"; fail=1; }

# No core yet: nothing to remove, exit 0, no output.
out=$("$ctl" kill --exited 2>&1); code=$?
[ "$code" -eq 0 ] && [ -z "$out" ] && ok "no core: exit 0, nothing printed" || bad "no core: exit $code, output '$out'"

# usage2 <what> <args...>: termctl kill <args> is bad usage (exit 2).
usage2() {
	what=$1; shift
	"$ctl" kill "$@" >/dev/null 2>&1 </dev/null; code=$?
	[ "$code" -eq 2 ] && ok "bad arguments ($what): exit 2" || bad "bad arguments ($what): exit $code, want 2"
}
usage2 "none"
usage2 "unknown flag" --running
usage2 "flag twice" --exited --exited
usage2 "extra argument" --exited 1

long=$("$ctl" new -- /bin/sleep 30) || { echo "KE: cannot start a session"; exit 1; }
ids="$long"
e1=$("$ctl" new -- /bin/sh -c 'exit 0') && ids="$ids $e1"
e2=$("$ctl" new --name gone -- /bin/sh -c 'exit 3') && ids="$ids $e2"
"$ctl" "$e1" read --until exit -t 10 >/dev/null 2>&1
"$ctl" "$e2" read --until exit -t 10 >/dev/null 2>&1

out=$("$ctl" kill --exited); code=$?
want=$(printf '%s\n%s' "$e1" "$e2")
[ "$code" -eq 0 ] && [ "$out" = "$want" ] && ok "removed exited $e1 $e2: exit 0" || bad "remove: exit $code, printed '$out', want '$want'"

left=$("$ctl" ls | sed 1d | cut -d' ' -f1)
[ "$left" = "$long" ] && ok "running $long left alone" || bad "ls after: '$left', want '$long'"

out=$("$ctl" kill --exited); code=$?
[ "$code" -eq 0 ] && [ -z "$out" ] && ok "second run: nothing to remove" || bad "second run: exit $code, printed '$out'"

# The removed name is free again.
again=$("$ctl" new --name gone -- /bin/sleep 30) && ids="$ids $again" && ok "name of a removed session reusable" || bad "name 'gone' not reusable"
exit $fail
