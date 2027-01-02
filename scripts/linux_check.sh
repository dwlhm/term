#!/bin/sh
# linux_check.sh: build and test the headless stack (termd, termctl, the
# holder, termbridge) on Linux, in a container, with the toolchain of this repo's
# flake.lock (nix shell --inputs-from .: the same Odin as the devshell).
#
#   DOCKER=docker        the docker CLI to use (e.g. ~/.kiri/bin/docker)
#   LINUX_IMAGE=nixos/nix
#   LINUX_CMD=...        a shell command to run instead of the checks, after
#                        the same setup (to look into one failure)
#
# What is tested is the working tree as it is now (tracked files and new
# ones git does not ignore), sent in as a tar: the host's bin/ and build/
# are never touched. The nix store lives in the docker volume term-nix, so
# only the first run downloads the toolchain. scripts/linux_inner.sh runs
# inside.
set -eu
docker=${DOCKER:-docker}
image=${LINUX_IMAGE:-nixos/nix}
cd "$(dirname "$0")/.."
git ls-files -z --cached --others --exclude-standard |
	xargs -0 sh -c 'for f; do [ -e "$f" ] && printf "%s\0" "$f"; done' sh |
	tar --null -T - -cf - | "$docker" run --rm -i \
	-v term-nix:/nix \
	-e NIX_CONFIG="experimental-features = nix-command flakes" \
	-e LINUX_CMD="${LINUX_CMD:-}" \
	"$image" sh -c '
		mkdir /src && tar x -C /src && cd /src &&
		nix shell --inputs-from . \
			nixpkgs#odin nixpkgs#clang nixpkgs#gnumake nixpkgs#python3 \
			nixpkgs#coreutils nixpkgs#lsof nixpkgs#procps nixpkgs#gnused nixpkgs#gnugrep nixpkgs#gawk \
			nixpkgs#rustc nixpkgs#cargo nixpkgs#clippy nixpkgs#rustfmt \
			nixpkgs#fontconfig \
			-c sh scripts/linux_inner.sh'
