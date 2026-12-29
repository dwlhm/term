#!/bin/bash
# Makes Term.app standalone: copies every non-system dylib the executable needs, transitively,
# into Contents/Frameworks, points all references at @rpath and ad-hoc signs inside out. The
# libraries are found where the linker took them from (the Nix dev shell's store paths), so this
# script names no package manager and no fixed library list.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_BUNDLE="${1:-$REPO_ROOT/bin/Term.app}"
BIN_SUFFIX="${2:-}"

if [ ! -d "$APP_BUNDLE" ]; then
    echo "Error: App bundle '$APP_BUNDLE' does not exist."
    exit 1
fi

EXEC="$APP_BUNDLE/Contents/MacOS/term${BIN_SUFFIX}"
# The headless binaries (docs/internal/SPEC.md §1, Headless-First) link no library outside the OS.
HEADLESS=(
    "$APP_BUNDLE/Contents/MacOS/termd${BIN_SUFFIX}"
    "$APP_BUNDLE/Contents/MacOS/termctl${BIN_SUFFIX}"
    "$APP_BUNDLE/Contents/Helpers/term-bridge${BIN_SUFFIX}"
)
for bin in "$EXEC" "${HEADLESS[@]}"; do
    if [ ! -f "$bin" ]; then
        echo "Error: Executable not found at $bin"
        exit 1
    fi
done

FRAMEWORKS_DIR="$APP_BUNDLE/Contents/Frameworks"
rm -rf "$FRAMEWORKS_DIR"
mkdir -p "$FRAMEWORKS_DIR"

# Load commands of a Mach-O file, without its own install name.
deps_of() {
    local own
    own=$(otool -D "$1" | sed -n '2p')
    otool -L "$1" | sed '1d' | awk '{print $1}' | grep -v -x -F -- "${own:-/}" || true
}

is_system() {
    case "$1" in
        /System/* | /usr/lib/*) return 0 ;;
        *) return 1 ;;
    esac
}

for bin in "${HEADLESS[@]}"; do
    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        if ! is_system "$dep"; then
            echo "Error: headless $(basename "$bin") links $dep"
            exit 1
        fi
    done <<EOF
$(deps_of "$bin")
EOF
done

echo "==> Bundling dylibs into $FRAMEWORKS_DIR..."
BUNDLED=()
queue=("$EXEC")
while [ ${#queue[@]} -gt 0 ]; do
    current="${queue[0]}"
    queue=("${queue[@]:1}")
    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        is_system "$dep" && continue
        name=$(basename "$dep")
        [ -e "$FRAMEWORKS_DIR/$name" ] && continue
        if [ ! -f "$dep" ]; then
            echo "Error: $current needs $dep, which is not an absolute path to an existing file."
            exit 1
        fi
        echo "  Copying $name from $dep"
        cp -L "$dep" "$FRAMEWORKS_DIR/$name"
        chmod 755 "$FRAMEWORKS_DIR/$name"
        BUNDLED+=("$name")
        queue+=("$dep")
    done <<EOF
$(deps_of "$current")
EOF
done

relocate_deps() {
    local target="$1" dep
    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        is_system "$dep" && continue
        install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$target"
    done <<EOF
$(deps_of "$target")
EOF
}

# The GUI links SDL3, freetype and harfbuzz; none found means Contents/MacOS/term is not the GUI.
if [ ${#BUNDLED[@]} -eq 0 ]; then
    echo "Error: $EXEC links no library to bundle; is it the GUI binary?"
    exit 1
fi

echo "==> Relocating install names and dependencies..."
for name in "${BUNDLED[@]}"; do
    install_name_tool -id "@rpath/$name" "$FRAMEWORKS_DIR/$name"
    relocate_deps "$FRAMEWORKS_DIR/$name"
done

chmod 755 "$EXEC"
if ! otool -l "$EXEC" | grep -A 2 LC_RPATH | grep -q "@executable_path/../Frameworks"; then
    echo "  Adding @executable_path/../Frameworks to $EXEC"
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$EXEC"
fi
relocate_deps "$EXEC"

# Tier helpers (src/features/session_runtime/spawn.odin): one copy of termd,
# signed on its own, and hard links to it, so each tier runs under a name of its
# own. Not hard links to MacOS/termd: that file is signed as itself.
HELPERS_DIR="$APP_BUNDLE/Contents/Helpers"
HELPERS=("term-core${BIN_SUFFIX}" "term-holder${BIN_SUFFIX}" "term-history${BIN_SUFFIX}")
mkdir -p "$HELPERS_DIR"
for name in "${HELPERS[@]}"; do
    rm -f "$HELPERS_DIR/$name"
done
cp "$APP_BUNDLE/Contents/MacOS/termd${BIN_SUFFIX}" "$HELPERS_DIR/${HELPERS[0]}"

echo "==> Performing inside-out ad-hoc codesigning..."
for name in "${BUNDLED[@]}"; do
    codesign --force --sign - "$FRAMEWORKS_DIR/$name"
done

ENTITLEMENTS="${REPO_ROOT}/assets/Term.entitlements"
sign_exec() {
    if [ -f "$ENTITLEMENTS" ]; then
        codesign --force --sign - --entitlements "$ENTITLEMENTS" "$1"
    else
        codesign --force --sign - "$1"
    fi
}
echo "  Signing tier helpers: ${HELPERS[*]}"
sign_exec "$HELPERS_DIR/${HELPERS[0]}"
for name in "${HELPERS[@]:1}"; do
    ln -f "$HELPERS_DIR/${HELPERS[0]}" "$HELPERS_DIR/$name"
done
echo "  Signing headless binaries"
for bin in "${HEADLESS[@]}"; do
    sign_exec "$bin"
done
echo "  Signing binary"
sign_exec "$EXEC"

echo "  Signing application bundle: $APP_BUNDLE"
codesign --force --sign - "$APP_BUNDLE"

echo "==> Standalone bundle successfully packaged and signed: $APP_BUNDLE"
