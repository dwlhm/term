#!/bin/sh
# check_termctl_wait.sh <termctl>: `send --mark` + `wait` see the turn that
# the input started: not the state from before it, and also a turn that ended
# before the wait began (docs/internal/TERMCTL_SPEC.md §3.2). Runs the real
# binary in a sandbox session dir of its own (AGENTS.md), so the user's Term
# is not touched; its core exits once the last session ends.
ctl=$1
dir=$(mktemp -d /tmp/twt.XXXXXX) || exit 1
export TERM_SESSION_DIR="$dir"
fail=0
ids=""
cleanup() {
	for id in $ids; do "$ctl" "$id" kill >/dev/null 2>&1; done
	rm -rf "$dir" # the mktemp dir above
}
trap cleanup EXIT

# expect <what> <want code> <want stdout> <command...>
expect() {
	what=$1; want=$2; text=$3; shift 3
	out=$("$@" 2>"$dir/err" </dev/null)
	got=$?
	if [ "$got" -eq "$want" ] && [ "$out" = "$text" ]; then echo "WT ok   $what"
	else echo "WT FAIL $what: exit $got '$out', want $want '$text' ($(cat "$dir/err"))"; fail=1; fi
}
shows() { # shows <what> <id> <text>
	if "$ctl" "$2" read | grep -q "$3"; then echo "WT ok   $1"; else echo "WT FAIL $1: no '$3' on the screen"; fail=1; fi
}

# An agent that reports its state (OSC 7501), and a shell that marks its
# commands (OSC 133). The agent is awk: a program named sh is a shell to the
# core, and at rest it is at its prompt, not idle.
cat >"$dir/agent.awk" <<'EOF'
function st(s) { printf "\033]7501;state=%s:app=fake\007", s; fflush() }
BEGIN { st("idle"); print "READY"; fflush() }
/^quick/ { printf "\033]7501;state=working:app=fake\007asked %s\n\033]7501;state=blocked:app=fake\007", $0; fflush(); next }
{
	st("working"); print "got " $0; fflush(); system("/bin/sleep 0.4")
	if ($0 ~ /^ask/) { print "asked " $0; st("blocked") } else { print "end " $0; st("idle") }
}
EOF
cat >"$dir/shell.sh" <<'EOF'
printf '\033]133;A\007$ \033]133;B\007'
while read -r l; do
	printf '\033]133;C\007'; echo "out $l"; /bin/sleep 0.4
	printf '\033]133;D;%s\007\033]133;A\007$ \033]133;B\007' "$l"
done
EOF

agent=$("$ctl" new -- awk -f "$dir/agent.awk") || { echo "WT: cannot start a session"; exit 1; }
ids="$agent"
shell=$("$ctl" new -- /bin/sh "$dir/shell.sh") && ids="$ids $shell"
noisy=$("$ctl" new -- /bin/sh -c 'while :; do echo x; /bin/sleep 0.02; done') && ids="$ids $noisy"
expect "the agent starts idle" 0 idle "$ctl" "$agent" wait --until idle -t 10
expect "the shell starts at its prompt" 0 prompt "$ctl" "$shell" wait --until prompt -t 10

m=$("$ctl" "$agent" send one --key Enter --mark)
expect "the turn after the send" 0 idle "$ctl" "$agent" wait --while running --since "$m" -t 10
shows "it had ended" "$agent" "end one"
expect "a turn that ended before the wait: --while" 0 idle "$ctl" "$agent" wait --while running --since "$m" -t 2
expect "a turn that ended before the wait: finish" 0 finish "$ctl" "$agent" wait --until finish --since "$m" -t 2

m=$("$ctl" "$agent" send ask1 --key Enter --mark)
expect "the agent asks" 0 blocked "$ctl" "$agent" wait --while running --since "$m" -t 10
m=$("$ctl" "$agent" send ask2 --key Enter --mark)
expect "it asks again: not the question just answered" 0 blocked "$ctl" "$agent" wait --while running --since "$m" -t 10
shows "it was the second question" "$agent" "asked ask2"
m=$("$ctl" "$agent" send quick3 --key Enter --mark)
expect "it asks again at once, in one write" 0 blocked "$ctl" "$agent" wait --while running --since "$m" -t 5
m=$("$ctl" "$agent" send two --key Enter --mark)
expect "answered: the turn ends" 0 idle "$ctl" "$agent" wait --while running --since "$m" -t 10
shows "it had ended after the answer" "$agent" "end two"

m=$("$ctl" "$shell" send 7 --key Enter --mark)
expect "--until finish exits with the command's code" 7 finish "$ctl" "$shell" wait --until finish --since "$m" -t 10
expect "--block last --since is that command" 0 "out 7" "$ctl" "$shell" read --block last --since "$m" --clean
m=$("$ctl" "$shell" send 0 --key Enter --mark)
expect "--while running ends at the prompt" 0 prompt "$ctl" "$shell" wait --while running --since "$m" -t 10

m=$("$ctl" "$agent" send x --mark) # no Enter: no turn starts
expect "nothing new after the mark: timeout" 3 "" "$ctl" "$agent" wait --while running --since "$m" -t 1
expect "a mark ahead of the session" 1 "" "$ctl" "$agent" wait --while running --since 999999.1.1 -t 2
expect "constant output is not quiet" 3 "" "$ctl" "$noisy" wait --until idle:1s -t 2.5
expect "wait for nothing" 2 "" "$ctl" "$agent" wait -t 1
expect "read --until is refused" 2 "" "$ctl" "$agent" read --until idle

short=$("$ctl" new -- /bin/sleep 0.6) && ids="$ids $short"
expect "the session ended first, waited for from its start" 4 "" "$ctl" "$short" wait --while running -t 10
expect "--until exit" 0 exit "$ctl" "$short" wait --until exit -t 10
exit $fail
