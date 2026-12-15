#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TAG="${1:-${TERM_RELEASE_TAG:-$(git describe --tags --always)}}"
CHECKSUM_FILE="${2:-SHA256SUMS.txt}"
OUTPUT_FILE="${3:-$REPO_ROOT/bin/RELEASE_BODY.md}"

mkdir -p "$(dirname "$OUTPUT_FILE")"

# 1. Determine previous tag for commit range: the newest older tag that has a
# published GitHub Release (a tag whose release run never finished, like v0.5.0,
# must not hide its commits). TERM_PREV_TAG overrides; without gh, the previous tag.
PREV_TAG="${TERM_PREV_TAG:-}"
if [ -z "$PREV_TAG" ] && command -v gh >/dev/null 2>&1; then
    PUBLISHED="$(gh release list --limit 200 --json tagName --jq '.[].tagName' 2>/dev/null || true)"
    if [ -n "$PUBLISHED" ]; then
        for t in $(git tag -l "v*" --merged "$TAG" | grep -vx "$TAG" | sort -rV); do
            if printf '%s\n' "$PUBLISHED" | grep -qx "$t"; then
                PREV_TAG="$t"
                break
            fi
        done
    fi
fi
if [ -z "$PREV_TAG" ]; then
    PREV_TAG="$(git describe --tags --abbrev=0 "${TAG}^" 2>/dev/null || echo "")"
fi

# 2. Extract tag notes from RELEASE_NOTES.md if present
SECTION_NOTES=""
if [ -f "$REPO_ROOT/RELEASE_NOTES.md" ]; then
    # Look for matching header e.g. '# Release Notes - Term <TAG>'
    MATCH_HEADER="$(grep -E "^# Release Notes - Term ${TAG}" "$REPO_ROOT/RELEASE_NOTES.md" || true)"
    if [ -n "$MATCH_HEADER" ]; then
        SECTION_NOTES="$(awk -v header="$MATCH_HEADER" '
            $0 == header { flag=1; next }
            flag && /^# Release Notes - Term/ { flag=0 }
            flag { print }
        ' "$REPO_ROOT/RELEASE_NOTES.md" | sed -e '1{/^$/d;}' -e '${/^$/d;}')"
    fi
fi

# 3. Format SHA256 Checksums Table
CHECKSUMS_TABLE=""
if [ -f "$CHECKSUM_FILE" ]; then
    CHECKSUMS_TABLE="| File | SHA-256 Checksum |"$'\n'"|:---|:---|"
    while IFS= read -r line || [ -n "$line" ]; do
        [ -z "$line" ] && continue
        HASH="$(echo "$line" | awk '{print $1}')"
        FILE="$(echo "$line" | awk '{$1=""; print $0}' | sed 's/^[ \t]*//')"
        FILE_NAME="$(basename "$FILE")"
        CHECKSUMS_TABLE="${CHECKSUMS_TABLE}"$'\n'"| \`${FILE_NAME}\` | \`${HASH}\` |"
    done < "$CHECKSUM_FILE"
else
    CHECKSUMS_TABLE="*Checksum file not generated.*"
fi

# 4. Generate Commit Log
CHANGELOG=""
if [ -n "$PREV_TAG" ]; then
    CHANGELOG="$(git log "${PREV_TAG}..${TAG}" --oneline --no-merges 2>/dev/null || git log "${PREV_TAG}..HEAD" --oneline --no-merges 2>/dev/null || true)"
fi

if [ -z "$CHANGELOG" ]; then
    CHANGELOG="$(git log -n 25 --oneline --no-merges 2>/dev/null || echo "No commit history found.")"
fi

FORMATTED_COMMITS=""
while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    FORMATTED_COMMITS="${FORMATTED_COMMITS}- ${line}"$'\n'
done <<< "$CHANGELOG"

# 5. Assemble final Release Body
cat <<EOF > "$OUTPUT_FILE"
# ⚡ Term ${TAG}

<div align="center">
  <p><strong>Headless distributed session engine &amp; GPU-accelerated terminal emulator built in Odin and Rust.</strong></p>

  [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
  [![Platform: macOS & Linux](https://img.shields.io/badge/Platform-macOS%20%7C%20Linux%20Headless-brightgreen.svg)]()
  [![Odin: dev-2026-10](https://img.shields.io/badge/Odin-dev--2026--10-purple.svg)](https://odin-lang.org)
</div>

---

EOF

if [ -n "$SECTION_NOTES" ]; then
    cat <<EOF >> "$OUTPUT_FILE"
## 🌟 Release Summary

${SECTION_NOTES}

---

EOF
fi

cat <<EOF >> "$OUTPUT_FILE"
## 📦 Downloads & Installation

### Linux Server / Headless (\`x86_64\` & \`aarch64\`)
No GUI libraries or Nix required. Download the tarball matching \`uname -m\`:
\`\`\`bash
ARCH=\$(uname -m)
VER="${TAG#v}"
curl -fsSLO "https://github.com/dwlhm/term/releases/download/${TAG}/term-headless-\${VER}-linux-\${ARCH}.tar.gz"
tar -xzf "term-headless-\${VER}-linux-\${ARCH}.tar.gz"
cd "term-headless-\${VER}-linux-\${ARCH}"
./install.sh --headless --prefix "\$HOME/.local"   # or: sudo ./install.sh --headless
\`\`\`

### macOS (Apple Silicon)
- **Disk Image (\`.dmg\`) — Recommended**: Download **\`Term.dmg\`**, open it, and drag **\`Term.app\`** into **\`/Applications\`**.
- **Portable Archive (\`.zip\` / \`.tar.gz\`)**: Download **\`Term-portable.zip\`** or **\`term-macos-arm64.tar.gz\`**, extract, and move \`Term.app\` into \`/Applications\`.

> [!TIP]
> **macOS Gatekeeper Note (Ad-Hoc Signing)**:
> As a standalone open-source binary, Term uses ad-hoc codesigning. If macOS displays an *"unidentified developer"* prompt upon first launch, right-click \`Term.app\` and choose **Open**, or run:
> \`\`\`bash
> xattr -d com.apple.quarantine /Applications/Term.app
> \`\`\`

---

## 🔐 Checksums & Package Integrity

${CHECKSUMS_TABLE}

---

## 📋 Full Changelog

<details>
<summary>Click to view commits in this release</summary>

${FORMATTED_COMMITS}
</details>
EOF

chmod +x "$OUTPUT_FILE" 2>/dev/null || true
echo "==> Generated release body successfully at: $OUTPUT_FILE"
