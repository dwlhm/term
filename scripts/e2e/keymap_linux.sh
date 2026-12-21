#!/bin/sh
# keymap_linux.sh: build and run the Linux SDL3 keymap e2e probe (X11 + Wayland)
# inside a nixos/nix container with the toolchain pinned by flake.lock.
#
#   DOCKER=~/.kiri/bin/docker  docker CLI to use (auto-detects Kiri if unset)
#   LINUX_IMAGE=nixos/nix      container image
#   LINUX_CMD=...              optional shell command to run inside instead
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
cd "$(dirname "$0")/../.."
git ls-files -z --cached --others --exclude-standard |
	xargs -0 sh -c 'for f; do [ -e "$f" ] && printf "%s\0" "$f"; done' sh |
	COPYFILE_DISABLE=1 tar --no-xattrs --null -T - -cf - | "$docker" run --rm -i \
	-v term-nix:/nix \
	-e NIX_CONFIG="experimental-features = nix-command flakes" \
	-e LINUX_CMD="${LINUX_CMD:-}" \
	"$image" sh -c '
		mkdir /src && tar x -C /src && cd /src &&
		nix shell --inputs-from . \
			nixpkgs#odin nixpkgs#clang nixpkgs#python3 nixpkgs#coreutils \
			nixpkgs#xorg-server nixpkgs#setxkbmap nixpkgs#xkbcomp nixpkgs#xdotool \
			nixpkgs#sway-unwrapped nixpkgs#wayland-scanner nixpkgs#libxkbcommon nixpkgs#xkeyboard-config \
			-c sh scripts/e2e/keymap_linux_inner.sh'
