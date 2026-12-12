#!/bin/sh
# linux_inner.sh: what scripts/linux_check.sh runs inside the container
# (/src, the toolchain on PATH). Every step runs, failed or not; the
# summary lists each, and the exit status is 1 when any failed.
set -u
export TMPDIR=/tmp/tq # short: socket paths must fit sun_path

# What the build links: -lpam (OS auth on Linux), -lz (vt media).
LIBRARY_PATH=$(nix build --inputs-from . nixpkgs#linux-pam.out nixpkgs#zlib.out --no-link --print-out-paths | sed 's|$|/lib|' | paste -sd: -)
export LIBRARY_PATH
busybox=$(nix build --inputs-from . nixpkgs#busybox --no-link --print-out-paths)

# nixos/nix has no FHS layout: no /bin/sleep, /usr/bin/printenv, ... The
# tests, like programs on any distro, run those paths: link the toolchain's
# programs there (never over one the image has).
mkdir -p /bin /usr/bin /usr/sbin
# Nix's coreutils is one multicall binary, and a program it runs names
# itself (/proc/<pid>/comm) by its argv[0] ("/bin/sleep", not "sleep"); the
# tests check foreground names, so sleep comes from busybox, whose applets
# keep the name the kernel gives them, as on a distro's own sleep.
[ -e /bin/sleep ] || ln -s "$busybox/bin/sleep" /bin/sleep
[ -e /usr/bin/sleep ] || ln -s "$busybox/bin/sleep" /usr/bin/sleep
old_ifs=$IFS; IFS=:
for dir in $PATH; do
	for f in "$dir"/*; do
		[ -e "$f" ] || continue
		n=${f##*/}
		[ -e "/bin/$n" ] || ln -s "$f" "/bin/$n"
		[ -e "/usr/bin/$n" ] || ln -s "$f" "/usr/bin/$n"
	done
done
IFS=$old_ifs
mkdir -p "$TMPDIR"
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

step "build termd, termctl and termbridge" make headless
step "test termbridge" make test-termbridge
for d in packages/vt/tests packages/pty/tests packages/session_wire/tests packages/headless/tests \
	packages/history/tests packages/ipc/tests packages/state_sync/tests src/features/session_runtime/tests \
	src/features/holder/tests src/features/session_core/tests src/app/cli src/tests; do
	step "test $d" odin test "$d" -vet -strict-style -define:ODIN_TEST_THREADS=1
done
step "check-headless-symbols" sh scripts/check_headless_symbols.sh bin/termd bin/termctl bin/termbridge
step "check-termd-status" sh scripts/check_termd_status.sh bin/termd
step "check-termctl-exit-codes" sh scripts/check_termctl_exit_codes.sh bin/termctl
step "check-termctl-laws" sh scripts/check_termctl_laws.sh bin/termctl
step "check-bridge-stream" python3 -I scripts/transport/bridge_stream_test.py bin/termd
step "check-termbridge-link" python3 -I scripts/transport/termbridge_test.py bin
step "check-termbridge-pair" python3 -I scripts/transport/pair_test.py bin
step "check-termd-owner-only" sh scripts/check_termd_owner_only.sh bin/termctl # root here: D1

echo "==== linux ($(uname -m))$results"
exit $fail
