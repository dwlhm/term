#!/bin/sh
# text_core_linux_inner.sh: what scripts/text_core_linux.sh runs inside the
# container (/src, the toolchain on PATH).
set -eu
export TMPDIR=/tmp/tcl # short: socket paths must fit sun_path

. scripts/linux_env.sh

# Fonts for the system fallback tests: Latin and Arabic (noto-fonts), CJK, and
# color emoji. Fontconfig reads only them: FONTCONFIG_FILE "is used to override
# the default configuration file" (fontconfig 2.18.3 doc/fontconfig-user.sgml:870-871).
noto=$(nix build --inputs-from . nixpkgs#noto-fonts --no-link --print-out-paths)
noto_cjk=$(nix build --inputs-from . nixpkgs#noto-fonts-cjk-sans --no-link --print-out-paths)
noto_emoji=$(nix build --inputs-from . nixpkgs#noto-fonts-color-emoji --no-link --print-out-paths)
fc_out=$(nix build --inputs-from . nixpkgs#fontconfig.out --no-link --print-out-paths)
mkdir -p "$TMPDIR/fc-cache"
cat > "$TMPDIR/fonts.conf" <<CONF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
	<dir>$noto/share/fonts</dir>
	<dir>$noto_cjk/share/fonts</dir>
	<dir>$noto_emoji/share/fonts</dir>
	<cachedir>$TMPDIR/fc-cache</cachedir>
	<include ignore_missing="yes">$fc_out/etc/fonts/conf.d</include>
</fontconfig>
CONF
export FONTCONFIG_FILE="$TMPDIR/fonts.conf"
export LD_LIBRARY_PATH="$LIBRARY_PATH"

if [ -n "${LINUX_CMD:-}" ]; then
	eval "$LINUX_CMD"
	exit
fi

echo "==> fonts: $(fc-list : family | wc -l) families"
fc-match -s 'monospace:charset=65e5' file | head -1
for pkg in segment bidi linebreak core layout; do
	echo "==> packages/text/$pkg/tests"
	odin test "packages/text/$pkg/tests" -strict-style -vet -define:ODIN_TEST_THREADS=1
done
echo "==> packages/text/core/bench"
odin run packages/text/core/bench -o:speed -strict-style
echo "==> src/platform/font/tests: Term's per-code-point discovery"
odin test src/platform/font/tests -strict-style -define:ODIN_TEST_THREADS=1 \
	-define:ODIN_TEST_NAMES=platform_font_tests.test_query_font_for_codepoint_cjk
