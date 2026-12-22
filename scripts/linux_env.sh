# shellcheck shell=sh
# linux_env.sh: sourced inside a nixos/nix container, under nix shell with
# the toolchain (scripts/linux_check.sh, scripts/transport/
# termbridge_docker_test.py), from /src: what the build links and the FHS
# paths the tests and sessions run. Expects TMPDIR set.

# What the build links: -lpam (OS auth on Linux), -lz (vt media), and
# packages/text/core's -lfreetype, -lharfbuzz, -lfontconfig (font fallback).
LIBRARY_PATH=$(nix build --inputs-from . nixpkgs#linux-pam.out nixpkgs#zlib.out \
	nixpkgs#freetype.out nixpkgs#harfbuzz.out nixpkgs#fontconfig.lib \
	--no-link --print-out-paths | sed 's|$|/lib|' | paste -sd: -)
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
