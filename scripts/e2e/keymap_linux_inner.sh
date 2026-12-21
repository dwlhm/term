#!/bin/sh
# keymap_linux_inner.sh: runs inside the nixos/nix container under nix shell.
set -eu

export TMPDIR=/tmp/keymap-e2e-$$
mkdir -p "$TMPDIR"

sdl3_out=$(nix build --inputs-from . nixpkgs#sdl3.lib --no-link --print-out-paths)
xkb_out=$(nix build --inputs-from . nixpkgs#xkeyboard-config.out --no-link --print-out-paths)
mesa_out=$(nix build --inputs-from . nixpkgs#mesa --no-link --print-out-paths)
wl_lib=$(nix build --inputs-from . nixpkgs#wayland.out --no-link --print-out-paths)
wl_dev=$(nix build --inputs-from . nixpkgs#wayland.dev --no-link --print-out-paths)
xkb_lib=$(nix build --inputs-from . nixpkgs#libxkbcommon.out --no-link --print-out-paths)
xkb_dev=$(nix build --inputs-from . nixpkgs#libxkbcommon.dev --no-link --print-out-paths)
wtype_src=$(nix build --inputs-from . nixpkgs#wtype.src --no-link --print-out-paths)

export LIBRARY_PATH="${sdl3_out}/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
export LD_LIBRARY_PATH="${sdl3_out}/lib:${mesa_out}/lib:${wl_lib}/lib:${xkb_lib}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export __EGL_VENDOR_LIBRARY_FILENAMES="${mesa_out}/share/glvnd/egl_vendor.d/50_mesa.json"
export LIBGL_DRIVERS_PATH="${mesa_out}/lib/dri"
export LIBGL_ALWAYS_SOFTWARE=1
export XKB_CONFIG_ROOT="${xkb_out}/share/X11/xkb"
export XKB_DEFAULT_RULES=evdev

if [ -n "${LINUX_CMD:-}" ]; then
	exec sh -c "$LINUX_CMD"
fi

probe_bin="$TMPDIR/keymap_probe"
vkbd_bin="$TMPDIR/wl_vkbd"
proto_xml="${wtype_src}/protocol/virtual-keyboard-unstable-v1.xml"

echo "==> Building keymap probe (Odin + SDL3)"
odin build tests/e2e/keymap/probe -out:"$probe_bin" -strict-style \
	-extra-linker-flags:"-L${sdl3_out}/lib -Wl,-rpath,${sdl3_out}/lib -lSDL3"

echo "==> Building Wayland virtual-keyboard injector (wl_vkbd)"
wayland-scanner client-header "$proto_xml" "$TMPDIR/virtual-keyboard-unstable-v1-client-protocol.h"
wayland-scanner private-code "$proto_xml" "$TMPDIR/virtual-keyboard-unstable-v1-protocol.c"
clang -O2 -Wall -Wextra \
	-I"$TMPDIR" -I"${wl_dev}/include" -I"${xkb_dev}/include" \
	tests/e2e/keymap/wl_vkbd/main.c "$TMPDIR/virtual-keyboard-unstable-v1-protocol.c" \
	-L"${wl_lib}/lib" -Wl,-rpath,"${wl_lib}/lib" -lwayland-client \
	-L"${xkb_lib}/lib" -Wl,-rpath,"${xkb_lib}/lib" -lxkbcommon \
	-o "$vkbd_bin"

echo "==> Running Linux keymap e2e driver (X11 + Wayland)"
python3 -I scripts/e2e/keymap_driver.py "$probe_bin" "$XKB_CONFIG_ROOT" "$vkbd_bin"
