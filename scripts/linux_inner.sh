#!/bin/sh
# linux_inner.sh: what scripts/linux_check.sh runs inside the container
# (/src, the toolchain on PATH). Every step runs, failed or not; the
# summary lists each, and the exit status is 1 when any failed.
set -u
export TMPDIR=/tmp/tq # short: socket paths must fit sun_path

. scripts/linux_env.sh
if [ -n "${LINUX_CMD:-}" ]; then
	eval "$LINUX_CMD"
	exit
fi
log=$TMPDIR/step.log
results=""
fail=0

step() {
	name=$1; shift
	if "$@" > "$log" 2>&1; then
		results="$results
ok   $name"
	else
		results="$results
FAIL $name"
		fail=1
		echo "---- FAIL $name (last lines)"
		tail -25 "$log"
	fi
}

step "build termd, termctl and term-bridge" make headless
step "test term-bridge" make test-termbridge
for d in packages/vt/tests packages/pty/tests packages/pty/driver/host/tests packages/session_wire/tests packages/headless/tests \
	packages/history/tests packages/wait/tests packages/wait/driver/host/tests src/adapters/host/headless/tests packages/ipc packages/ipc/tests packages/ipc/contract packages/state_sync/tests src/features/session_runtime/tests \
	src/platform/procinfo/tests src/platform/osauth/tests src/features/holder/tests src/features/session_core/tests src/app/cli src/tests; do
	step "test $d" odin test "$d" -vet -strict-style -define:ODIN_TEST_THREADS=1
done
step "check-headless-symbols" sh scripts/check_headless_symbols.sh bin/termd bin/termctl bin/term-bridge
step "check-termd-status" sh scripts/check_termd_status.sh bin/termctl
step "check-termctl-exit-codes" sh scripts/check_termctl_exit_codes.sh bin/termctl
step "check-termctl-kill-exited" sh scripts/check_termctl_kill_exited.sh bin/termctl
step "check-termctl-wait" sh scripts/check_termctl_wait.sh bin/termctl
step "check-termctl-laws" sh scripts/check_termctl_laws.sh bin/termctl
step "check-bridge-stream" python3 -I scripts/transport/bridge_stream_test.py bin/termd
step "check-termbridge-link" python3 -I scripts/transport/termbridge_test.py bin
step "check-termd-owner-only" sh scripts/check_termd_owner_only.sh bin/termctl # root here: D1

echo "==== linux ($(uname -m))$results"
exit $fail
