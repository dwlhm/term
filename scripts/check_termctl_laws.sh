#!/bin/sh
# check_termctl_laws.sh <termctl>: laws C1, C2 and C3 (Term core Spec v0,
# tab termctl) with the real binary in a sandbox session dir (AGENTS.md).
#   C1 location transparency: the same verbs through a termbridge link
#      (termctl --peer) give the same output and exit codes as through
#      core.sock. Both ends of the link are on this machine, in this one
#      session dir, so the peer's core is this core; each end has its own
#      config dir (identity, pins), and the far end grants the near one
#      every class on every session.
#   C2 non-destructive read: reads leave the screen generation and the text
#      as they were.
#   C3 atomic send: a send reaches the program whole or is refused (5): to a
#      program that does not read, the send that would not fit is Busy, not
#      an OK whose bytes are dropped; to one that reads, every accepted byte
#      arrives; two sends at once arrive one after the other.
ctl=$1
dir=$(mktemp -d /tmp/tcl.XXXXXX) || exit 1
export TERM_SESSION_DIR="$dir"
fail=0
ids=""
link_pid=""
cfg=$(mktemp -d /tmp/tclc.XXXXXX) || exit 1
export XDG_CONFIG_HOME="$cfg/near"
cleanup() {
	for id in $ids; do "$ctl" "$id" kill >/dev/null 2>&1; done
	[ -n "$link_pid" ] && kill "$link_pid" 2>/dev/null && wait "$link_pid" 2>/dev/null
	rm -rf "$dir" "$cfg" # the mktemp dirs above
}
trap cleanup EXIT
ok() { echo "$1 ok   $2"; }
bad() { echo "$1 FAIL $2"; fail=1; }

id=$("$ctl" new -- /bin/sh -c 'printf "hello from c1\n"; /bin/sleep 30') || { echo "cannot start a session"; exit 1; }
ids="$id"
sleep 0.5

# C2: two reads and two snapshots change nothing.
gen() { "$ctl" "$id" snapshot --json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["gen"])'; }
g1=$(gen); r1=$("$ctl" "$id" read); r2=$("$ctl" "$id" read); g2=$(gen)
if [ -n "$g1" ] && [ "$g1" = "$g2" ]; then ok C2 "screen generation unchanged by reads ($g1)"; else bad C2 "generation $g1 -> $g2"; fi
if [ "$r1" = "$r2" ]; then ok C2 "the same text twice"; else bad C2 "the text changed between reads"; fi

# C1: the same verbs, direct and through an auto-bridge OSC link.
far_dir=$(mktemp -d /tmp/tclf.XXXXXX) || exit 1
near="env XDG_CONFIG_HOME=$cfg/near TERM_SESSION_DIR=$dir"
far="env XDG_CONFIG_HOME=$cfg/far TERM_SESSION_DIR=$far_dir"
near_key=$($near "$ctl" peer id 2>/dev/null | head -1)
far_key=$($far "$ctl" peer id 2>/dev/null | head -1)
$far "$ctl" peer add near "$near_key" >/dev/null
$near "$ctl" peer add far "$far_key" >/dev/null
mkdir -p "$cfg/far/term/grants"
chmod 700 "$cfg/far/term/grants"
cat > "$cfg/far/term/grants/near.lua" <<'LUA'
return term.define {
  allow = {
    spawn = { max = 8, expiry = "1h" },
    observe = { sessions = "any", expiry = "1h" },
    act = { sessions = "any", expiry = "1h" },
    kill = { sessions = "any", expiry = "1h" },
    shape = { sessions = "any", expiry = "1h" },
  },
}
LUA
chmod 600 "$cfg/far/term/grants/near.lua"
far_id=$($far "$ctl" new -- /bin/sh -c 'printf "hello from c1\n"; /bin/sleep 30') || { echo "cannot start far session"; exit 1; }
sleep 0.5
bridge_id=$($near "$ctl" new -- /usr/bin/env -u TERM_SESSION_ID -u TERM_PEER XDG_CONFIG_HOME="$cfg/far" TERM_SESSION_DIR="$far_dir" "$ctl" "$far_id" attach) || { echo "cannot start bridge session"; exit 1; }
ids="$ids $bridge_id"
i=0; while [ ! -S "$dir/peers/far.sock" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
[ -S "$dir/peers/far.sock" ] || bad C1 "the auto-bridge OSC link did not come up"
same() {
	what=$1; shift
	a=$($far "$ctl" "$@" 2>&1); ac=$?
	b=$($near "$ctl" --peer far "$@" 2>&1); bc=$?
	if [ "$a" = "$b" ] && [ $ac -eq $bc ]; then ok C1 "$what (exit $ac)"; else bad C1 "$what: direct exit $ac, peer exit $bc"; fi
}
same "read" "$far_id" read
same "read of no session" 999999 read
same "kill of no session" 999999 kill
same "bad flag" "$far_id" read --no-such-flag
$far "$ctl" daemon stop --all >/dev/null 2>&1
rm -rf "$far_dir"
# C3: a whole send, or a refusal; never an OK whose bytes are lost.
CHUNK=65536 # ACT_TEXT_MAX: the most one text send carries
QUEUE=1048576 # HOLDER_INPUT_BYTES
chunk=$(head -c $CHUNK /dev/zero | tr '\0' x)
# Raw mode: in canonical mode the tty itself discards what passes its line
# limit (MAX_INPUT), as for a person typing at a program that does not
# read; that is the terminal's rule, not a queue of ours.
idle=$("$ctl" new -- /bin/sh -c 'stty raw -echo; /bin/sleep 30') && ids="$ids $idle"
sleep 0.3
taken=0; code=0; n=0
while [ $n -lt 24 ]; do # 24 x 64 KiB = 1.5 MiB: more than the queue
	"$ctl" "$idle" send "$chunk" >/dev/null 2>&1; code=$?
	[ $code -ne 0 ] && break
	taken=$((taken + CHUNK)); n=$((n + 1))
done
# The tty itself buffers some before the queue (a few KiB): allow one chunk.
if [ $code -eq 5 ] && [ $taken -le $((QUEUE + CHUNK)) ]; then ok C3 "a program that does not read: refused (5) once $taken bytes wait, never an OK past the queue"; else bad C3 "a program that does not read: last exit $code after $taken bytes"; fi

out="$dir/c3.out"
want=$((30 * CHUNK))
reader=$("$ctl" new -- /bin/sh -c "stty raw -echo; head -c $want > '$out'; /bin/sleep 30") && ids="$ids $reader"
sleep 0.5
sent=0; n=0
while [ $n -lt 30 ]; do
	tries=0
	until "$ctl" "$reader" send "$chunk" >/dev/null 2>&1; do # Busy: the program has not read enough yet
		tries=$((tries + 1)); [ $tries -gt 100 ] && break; sleep 0.05
	done
	[ $tries -le 100 ] && sent=$((sent + CHUNK))
	n=$((n + 1))
done
i=0; while [ "$(wc -c < "$out" 2>/dev/null | tr -d ' ')" != "$want" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
got=$(wc -c < "$out" | tr -d ' ')
if [ $sent -eq $want ] && [ "$got" = "$want" ]; then ok C3 "a program that reads: all $want accepted bytes arrive"; else bad C3 "a program that reads: $sent bytes accepted, $got arrived"; fi

out2="$dir/c3b.out"
half=61440
pair=$("$ctl" new -- /bin/sh -c "stty raw -echo; head -c $((2 * half)) > '$out2'; /bin/sleep 30") && ids="$ids $pair"
sleep 0.5
a=$(head -c $half /dev/zero | tr '\0' a); b=$(head -c $half /dev/zero | tr '\0' b)
"$ctl" "$pair" send "$a" >/dev/null 2>&1 & pa=$!
"$ctl" "$pair" send "$b" >/dev/null 2>&1 & pb=$!
wait $pa; wait $pb
i=0; while [ "$(wc -c < "$out2" 2>/dev/null | tr -d ' ')" != "$((2 * half))" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
if python3 -I -c 'import re,sys; n=int(sys.argv[2]); d=open(sys.argv[1]).read(); sys.exit(0 if re.fullmatch("a{%d}b{%d}|b{%d}a{%d}" % (n, n, n, n), d) else 1)' "$out2" $half; then ok C3 "two sends at once arrive one after the other"; else bad C3 "two sends at once interleaved or lost bytes"; fi
exit $fail
