#!/bin/sh
# text_core_linux.sh: packages/text/core (and Term's per-code-point font
# discovery) on Linux, in a nixos/nix container: Fontconfig fallback with Noto
# fonts installed from this repo's flake.lock (scripts/text_core_linux_inner.sh).
#
#   DOCKER=~/.kiri/bin/docker  docker CLI to use (auto-detects Kiri if unset)
#   LINUX_IMAGE=nixos/nix      container image
#   LINUX_CMD=...              optional shell command to run inside instead,
#                              after the same setup
set -eu

if [ -z "${DOCKER:-}" ] && [ -x "$HOME/.kiri/bin/docker" ]; then
	docker="$HOME/.kiri/bin/docker"
else
	docker="${DOCKER:-docker}"
fi

# Kiri's docker CLI fails if ~/.docker/config.json references OrbStack's keychain helper.
tmp_docker_cfg=""
cleanup() {
	if [ -n "$tmp_docker_cfg" ]; then
		rm -rf "$tmp_docker_cfg"
	fi
}
trap cleanup EXIT

if [ -z "${DOCKER_CONFIG:-}" ] && [ "$docker" = "$HOME/.kiri/bin/docker" ]; then
	tmp_docker_cfg=$(mktemp -d "${TMPDIR:-/tmp}/term-kiri-cfg-$$-XXXXXX")
	printf '{"currentContext":"kiri"}\n' > "$tmp_docker_cfg/config.json"
	if [ -d "$HOME/.docker/contexts" ]; then
		ln -s "$HOME/.docker/contexts" "$tmp_docker_cfg/contexts"
	fi
	export DOCKER_CONFIG="$tmp_docker_cfg"
fi

image=${LINUX_IMAGE:-nixos/nix}
cd "$(dirname "$0")/.."
git ls-files -z --cached --others --exclude-standard |
	xargs -0 sh -c 'for f; do [ -e "$f" ] && printf "%s\0" "$f"; done' sh |
	COPYFILE_DISABLE=1 tar --no-xattrs --null -T - -cf - | "$docker" run --rm -i \
	-v term-nix:/nix \
	-e NIX_CONFIG="experimental-features = nix-command flakes" \
	-e LINUX_CMD="${LINUX_CMD:-}" \
	"$image" sh -c '
		mkdir /src && tar x -C /src && cd /src &&
		nix shell --inputs-from . \
			nixpkgs#odin nixpkgs#clang nixpkgs#python3 nixpkgs#coreutils nixpkgs#gnused \
			nixpkgs#fontconfig \
			-c sh scripts/text_core_linux_inner.sh'
