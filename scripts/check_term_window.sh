#!/bin/sh
# make check-term-window: drive a real Term.app window through `term` (the
# window's helper, docs/reference/term.md) in a private session dir, and check
# what `term view ls --json` and `termctl ls` say. Needs a desktop session
# (macOS); the user's own Term.app and core are not touched.
# Usage: scripts/check_term_window.sh [bin dir]
set -u
BIN=${1:-bin}
TERM_SESSION_DIR=/tmp/tw-$$
export TERM_SESSION_DIR
mkdir -p "$TERM_SESSION_DIR" && chmod 700 "$TERM_SESSION_DIR"
fails=0
gui=""
cleanup() {
	for id in $("$BIN/termctl" ls --json 2>/dev/null | jq -r '.[].id'); do "$BIN/termctl" "$id" kill >/dev/null 2>&1; done
	[ -n "$gui" ] && kill "$gui" 2>/dev/null
	sleep 1
	rm -rf "$TERM_SESSION_DIR"
}
trap cleanup EXIT
check() { # check <name> <ok: 0|1>
	if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
want_exit() { # want_exit <name> <code> <command…>
	name=$1 code=$2; shift 2
	"$@" >/dev/null 2>&1; got=$?
	[ "$got" = "$code" ]; check "$name (exit $got, want $code)" $?
}
view() { "$BIN/term" view ls --json; }

"$BIN/term" >/dev/null 2>&1 &
gui=$!
for _ in $(seq 1 80); do [ -S "$TERM_SESSION_DIR/ctl.sock" ] && break; sleep 0.25; done
[ -S "$TERM_SESSION_DIR/ctl.sock" ]; check "Term.app is up" $?
[ "$fails" = 0 ] || exit 1

a=$("$BIN/term" tab new -- sh -c 'sleep 300')
case "$a" in ''|*[!0-9]*) check "tab new prints a session id ($a)" 1; exit 1 ;; *) check "tab new prints a session id" 0 ;; esac
view | jq -e . >/dev/null; check "view ls --json is JSON" $?

n=$(view | jq '[.tabs[].sessions[]] | length')
"$BIN/term" "$a" attach >/dev/null
[ "$(view | jq '[.tabs[].sessions[]] | length')" = "$n" ]; check "attaching a shown session adds no pane" $?

"$BIN/term" tab . rename "e2e tab"
"$BIN/term" tab "e2e tab" select
[ "$(view | jq -r '.tabs[] | select(.active) | .title')" = "e2e tab" ]; check "a tab is renamed and selected by its title" $?

"$BIN/term" "$a" zoom
[ "$(view | jq "[.tabs[].sessions[] | select(.zoomed) | .session] == [$a]")" = true ]; check "zoom marks the session's pane" $?

"$BIN/term" "$a" detach
[ "$(view | jq "[.tabs[].sessions[] | select(.session == $a)] | length")" = 0 ]; check "detach closes its pane" $?
"$BIN/termctl" ls --json | jq -e ".[] | select(.id == $a)" >/dev/null; check "the detached session keeps running" $?
want_exit "a session not shown cannot be focused" 1 "$BIN/term" "$a" focus

for _ in 1 2; do "$BIN/term" tab new -- sh -c 'sleep 300' >/dev/null; "$BIN/term" tab . rename dup; done
want_exit "an ambiguous title is refused" 2 "$BIN/term" tab dup select
want_exit "an unknown title is not found" 1 "$BIN/term" tab nope select
want_exit "the old form is refused" 2 "$BIN/term" attach "$a"
want_exit "a malformed command is refused" 2 "$BIN/term" tab 1 move x

[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" = 0 ]
