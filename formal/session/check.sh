#!/bin/sh
# Model-check Confine.tla with TLC under every run below and compare each
# outcome with the expected one. Needs tlc on PATH (~/.dotfiles#policy).
# usage: sh formal/session/check.sh   exit 0 when every run ends as expected
set -u
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/confine.XXXXXX")
trap 'rm -r "$work"' EXIT
cp "$here/Confine.tla" "$work/"
fail=0

# name | Model | Mutant | Spawn | Exits | Hostile | invariant | expected
run() {
	cat >"$work/$1.cfg" <<EOF
SPECIFICATION Spec
CONSTANTS
  Model = "$2"
  Mutant = "$3"
  Spawn = $4
  Exits = $5
  Hostile = $6
  MaxPid = 10
  MaxSess = 4
INVARIANT $7
EOF
	out=$(cd "$work" && tlc -deadlock -workers auto -metadir "$work/meta-$1" -config "$1.cfg" Confine.tla 2>&1)
	if printf '%s\n' "$out" | grep -q "Invariant $7 is violated"; then got=violated
	elif printf '%s\n' "$out" | grep -q "No error has been found"; then got=holds
	else got=error; fi
	states=$(printf '%s\n' "$out" | sed -n 's/^\([0-9,]*\) states generated, \([0-9,]*\) distinct states found.*/\2 distinct states/p' | tail -1)
	if [ "$got" = "$8" ]; then mark="ok  "; else mark="FAIL"; fail=1; fi
	printf '%s %-34s %s %s (%s)\n' "$mark" "$1" "$7" "$got" "$states"
	if [ "$got" = violated ]; then
		printf '%s\n' "$out" | grep -E '^/\\ req = ' | sed 's/^/       /'
	fi
	[ "$got" = error ] && printf '%s\n' "$out" | tail -20
}

run guest_retired       guest     none       TRUE  TRUE  FALSE C1 violated
run guest_retired_nospawn guest     none       FALSE TRUE  FALSE C1 violated
run guest_retired_noexit  guest     none       TRUE  FALSE FALSE C1 violated
run sess_tree           sess_tree none       TRUE  TRUE  FALSE C1 violated
run sess_sid            sess_sid  none       TRUE  TRUE  FALSE C1 holds
run sess_sid_nv         sess_sid  none       TRUE  TRUE  FALSE NoTypingIntoSpawned violated
run sess_sid_no_inherit sess_sid  no_inherit TRUE  TRUE  FALSE C1 violated
run sess_sid_ends_with_session sess_sid ends_with_session TRUE TRUE FALSE C1 violated
run sess_sid_hostile    sess_sid  none       TRUE  TRUE  TRUE  C1 violated
exit $fail
