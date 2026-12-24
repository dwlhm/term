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
PEER_DIR=/tmp/twb-$$ # the peer machine: a second core in its own session dir
cleanup() {
	[ -n "$gui" ] && kill "$gui" 2>/dev/null
	# Every core and holder this run started, then their dirs.
	TERM_SESSION_DIR=$PEER_DIR "$BIN/termctl" daemon stop --all >/dev/null 2>&1
	"$BIN/termctl" daemon stop --all >/dev/null 2>&1
	sleep 1
	rm -rf "$PEER_DIR" "$TERM_SESSION_DIR"
}
trap cleanup EXIT
check() { # check <name> <ok: 0|1>
	if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
expect() { # expect <name> <command…>: the command succeeds
	name=$1; shift
	"$@"; check "$name" $?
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
expect "Term.app is up" [ -S "$TERM_SESSION_DIR/ctl.sock" ]
[ "$fails" = 0 ] || exit 1

a=$("$BIN/term" tab new -- sh -c 'sleep 300')
case "$a" in ''|*[!0-9]*) check "tab new prints a session id ($a)" 1; exit 1 ;; *) check "tab new prints a session id" 0 ;; esac
view | jq -e . >/dev/null; check "view ls --json is JSON" $?

n=$(view | jq '[.tabs[].sessions[]] | length')
"$BIN/term" "$a" attach >/dev/null
expect "attaching a shown session adds no pane" [ "$(view | jq '[.tabs[].sessions[]] | length')" = "$n" ]

"$BIN/term" tab . rename "e2e tab"
"$BIN/term" tab "e2e tab" select
expect "a tab is renamed and selected by its title" [ "$(view | jq -r '.tabs[] | select(.active) | .title')" = "e2e tab" ]

"$BIN/term" "$a" zoom
expect "zoom marks the session's pane" [ "$(view | jq "[.tabs[].sessions[] | select(.zoomed) | .session] == [$a]")" = true ]

"$BIN/term" "$a" detach
expect "detach closes its pane" [ "$(view | jq "[.tabs[].sessions[] | select(.session == $a)] | length")" = 0 ]
"$BIN/termctl" ls --json | jq -e ".[] | select(.id == $a)" >/dev/null; check "the detached session keeps running" $?
want_exit "a session not shown cannot be focused" 1 "$BIN/term" "$a" focus

for _ in 1 2; do "$BIN/term" tab new -- sh -c 'sleep 300' >/dev/null; "$BIN/term" tab . rename dup; done
want_exit "an ambiguous title is refused" 2 "$BIN/term" tab dup select
want_exit "an unknown title is not found" 1 "$BIN/term" tab nope select
want_exit "the old form is refused" 2 "$BIN/term" attach "$a"
want_exit "a malformed command is refused" 2 "$BIN/term" tab 1 move x

# A linked peer (term --peer): termbridge is played by peers/box.sock, a
# symlink to the second core's core.sock.
peer() { TERM_SESSION_DIR=$PEER_DIR "$BIN/termctl" "$@"; }
mkdir -p "$PEER_DIR" && chmod 700 "$PEER_DIR"
pb=$(peer new -- sh -c 'echo on-the-peer; sleep 300')
mkdir -p "$TERM_SESSION_DIR/peers" && chmod 700 "$TERM_SESSION_DIR/peers"
ln -s "$PEER_DIR/core.sock" "$TERM_SESSION_DIR/peers/box.sock"
"$BIN/term" --peer box "$pb" attach >/dev/null; check "term --peer box <s> attach" $?
view | jq -e "[.tabs[].sessions[] | select(.session == $pb and .peer == \"box\")] | length == 1" >/dev/null; check "view ls names the pane's peer" $?
# title_has <prefix>: within 10 s a tab showing $pb has a title starting so.
title_has() {
	for _ in $(seq 1 40); do
		view | jq -e --arg p "$1" "[.tabs[] | select(any(.sessions[]; .session == $pb and .peer == \"box\")) | select(.title | startswith(\$p))] | length > 0" >/dev/null && return 0
		sleep 0.25
	done
	return 1
}
title_has "box: "; check "a peer's tab is titled with the peer" $?
lid=$(view | jq "[.tabs[].sessions[] | select(.peer == \"\")][0].session")
if [ "$lid" = "$pb" ]; then
	view | jq -e "[.tabs[].sessions[] | select(.session == $pb)] | length == 2" >/dev/null; check "the same id on two machines is two panes" $?
fi
pn=$("$BIN/term" --peer box tab new -- sh -c 'sleep 300')
peer ls --json | jq -e ".[] | select(.id == $pn)" >/dev/null; check "tab new -- cmd with --peer runs on the peer" $?
want_exit "--peer is refused for the window's own things" 2 "$BIN/term" --peer box view ls
want_exit "a peer without a link is refused, as termctl does" 2 "$BIN/term" --peer nobox 1 attach
# The bridge goes away while the peer's sessions live on: its socket is gone
# and the core behind it drops (its holder keeps the sessions and starts a
# new core).
rm "$TERM_SESSION_DIR/peers/box.sock"
core_b=$(lsof -t "$PEER_DIR/core.sock.lock" 2>/dev/null | head -1)
[ -n "$core_b" ] && kill -9 "$core_b"
lost=1; for _ in $(seq 1 40); do view | jq -e '[.tabs[].sessions[] | select(.peer == "box" and .lost)] | length > 0' >/dev/null && { lost=0; break; }; sleep 0.25; done
check "a peer whose core went away is marked lost" $lost
title_has "box (lost): "; check "a lost peer's tab says so" $?
kill -0 "$gui" 2>/dev/null; check "the window stays up when a peer is lost" $?
ln -s "$PEER_DIR/core.sock" "$TERM_SESSION_DIR/peers/box.sock" # the bridge is back
for _ in $(seq 1 40); do [ -S "$PEER_DIR/core.sock" ] && break; sleep 0.25; done
back=1; for _ in $(seq 1 40); do view | jq -e '[.tabs[].sessions[] | select(.lost)] | length == 0' >/dev/null && { back=0; break; }; sleep 0.25; done
check "the lost peer links again" $back
view | jq -e "[.tabs[].sessions[] | select(.session == $pb and .peer == \"box\")] | length == 1" >/dev/null
check "its pane shows the peer's session again" $?
title_has "box: "; check "its tab drops the lost mark" $?

[ "$fails" = 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" = 0 ]
