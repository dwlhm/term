#!/bin/sh
# check_termctl_laws.sh <termctl>: laws C1 and C2 (Term core Spec v0, tab
# termctl) with the real binary in a sandbox session dir (AGENTS.md).
#   C1 location transparency: the same verbs through a byte-for-byte peer
#      socket (scripts/unix_proxy.py standing in for termbridge) give the
#      same output and exit codes as through core.sock.
#   C2 non-destructive read: reads leave the screen generation and the text
#      as they were.
ctl=$1
here=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d /tmp/tcl.XXXXXX) || exit 1
export TERM_SESSION_DIR="$dir"
fail=0
ids=""
proxy_pid=""
cleanup() {
	for id in $ids; do "$ctl" kill "$id" >/dev/null 2>&1; done
	[ -n "$proxy_pid" ] && kill "$proxy_pid" 2>/dev/null
	rm -rf "$dir" # the mktemp dir above
}
trap cleanup EXIT
ok() { echo "$1 ok   $2"; }
bad() { echo "$1 FAIL $2"; fail=1; }

id=$("$ctl" new -- /bin/sh -c 'printf "hello from c1\n"; /bin/sleep 30') || { echo "cannot start a session"; exit 1; }
ids="$id"
sleep 0.5

# C2: two reads and two snapshots change nothing.
gen() { "$ctl" snapshot "$id" --json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["gen"])'; }
g1=$(gen); r1=$("$ctl" read "$id"); r2=$("$ctl" read "$id"); g2=$(gen)
if [ -n "$g1" ] && [ "$g1" = "$g2" ]; then ok C2 "screen generation unchanged by reads ($g1)"; else bad C2 "generation $g1 -> $g2"; fi
if [ "$r1" = "$r2" ]; then ok C2 "the same text twice"; else bad C2 "the text changed between reads"; fi

# C1: the same verbs, direct and through the peer socket.
mkdir -m 700 "$dir/peers" # termctl refuses a peers dir open to others
python3 -I "$here/unix_proxy.py" "$dir/peers/proxy.sock" "$dir/core.sock" &
proxy_pid=$!
i=0; while [ ! -S "$dir/peers/proxy.sock" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
same() {
	what=$1; shift
	a=$("$ctl" "$@" 2>&1); ac=$?
	b=$("$ctl" --peer proxy "$@" 2>&1); bc=$?
	if [ "$a" = "$b" ] && [ $ac -eq $bc ]; then ok C1 "$what (exit $ac)"; else bad C1 "$what: direct exit $ac, peer exit $bc"; fi
}
same "read" read "$id"
same "read of no session" read 999999
same "kill of no session" kill 999999
same "bad flag" read "$id" --no-such-flag
exit $fail
