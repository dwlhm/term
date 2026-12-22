#!/usr/bin/env python3
"""Build or verify the deterministic Noto Color Emoji (CBDT) test subset.

Source:
  Repo:   https://github.com/googlefonts/noto-emoji
  Tag:    v2026-09-24-unicode18_0 (2D v2.057, Unicode 18.0)
  Commit: e20cbc2bbec1926686be9f9bee7d1d2cfa1fea0e
  File:   2D/fonts/NotoColorEmoji.ttf

Tool:
  fontTools (pyftsubset) pinned by the repo's flake.lock via:
    nix shell --inputs-from <repo_root> nixpkgs#python3Packages.fonttools

Usage:
  python3 packages/text/core/tests/fonts/build_emoji_subset.py [--input PATH]
  python3 packages/text/core/tests/fonts/build_emoji_subset.py --check [--input PATH]
"""

from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

NOTO_EMOJI_REPO = "https://github.com/googlefonts/noto-emoji"
NOTO_EMOJI_TAG = "v2026-09-24-unicode18_0"
NOTO_EMOJI_COMMIT = "e20cbc2bbec1926686be9f9bee7d1d2cfa1fea0e"
NOTO_EMOJI_URL = (
    f"https://raw.githubusercontent.com/googlefonts/noto-emoji/"
    f"{NOTO_EMOJI_COMMIT}/2D/fonts/NotoColorEmoji.ttf"
)
NOTO_EMOJI_SHA256 = (
    "15671215ab769fdc7162a045d56fd7d7e477c51b04e6b3c761d914d8fdd6cc44"
)

# Pinned sample of fully-qualified sequences from Unicode 18.0 emoji-test.txt
# (https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt, Date: 2026-04-30):
#   - Single code point:   1F600 (line 40), 1F680 (line 4321)
#   - VS16:                2764 FE0F (line 222), 2600 FE0F (line 4380)
#   - Keycap:              0031 FE0F 20E3 (line 5130), 0023 FE0F 20E3 (line 5124)
#   - Flag (RI pair):      1F1EE 1F1E9 (line 5370), 1F1EF 1F1F5 (line 5383)
#   - Skin tone modifier:  1F44D 1F3FD (line 439), 1F44B 1F3FB (line 266)
#   - ZWJ family:          1F468 200D 1F469 200D 1F467 200D 1F466 (line 3738)
#   - ZWJ profession:      1F469 200D 1F4BB (line 1346), 1F468 200D 1F680 (line 1430)
SUBSET_CODEPOINTS = [
    "U+1F600",
    "U+1F680",
    "U+2764",
    "U+2600",
    "U+FE0F",
    "U+0031",
    "U+0023",
    "U+20E3",
    "U+1F1EE",
    "U+1F1E9",
    "U+1F1EF",
    "U+1F1F5",
    "U+1F44D",
    "U+1F3FD",
    "U+1F44B",
    "U+1F3FB",
    "U+1F468",
    "U+200D",
    "U+1F469",
    "U+1F467",
    "U+1F466",
    "U+1F4BB",
]

REQUIRED_TABLES = ("CBDT", "CBLC", "GSUB")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_upstream_font(cache_path: Path) -> Path:
    if cache_path.is_file():
        got = sha256_file(cache_path)
        if got == NOTO_EMOJI_SHA256:
            return cache_path
        raise RuntimeError(
            f"Cached font {cache_path} has sha256 {got}, expected {NOTO_EMOJI_SHA256}"
        )

    cache_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = cache_path.with_suffix(".ttf.tmp")
    print(f"Downloading {NOTO_EMOJI_URL} -> {cache_path}", file=sys.stderr)
    urllib.request.urlretrieve(NOTO_EMOJI_URL, tmp_path)
    got = sha256_file(tmp_path)
    if got != NOTO_EMOJI_SHA256:
        tmp_path.unlink(missing_ok=True)
        raise RuntimeError(
            f"Downloaded font sha256 mismatch: got {got}, expected {NOTO_EMOJI_SHA256}"
        )
    os.replace(tmp_path, cache_path)
    return cache_path


def run_fonttools_cmd(repo_root: Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    if shutil.which(args[0]) is not None:
        cmd = args
    else:
        cmd = [
            "nix",
            "shell",
            "--inputs-from",
            str(repo_root),
            "nixpkgs#python3Packages.fonttools",
            "-c",
            *args,
        ]
    return subprocess.run(cmd, check=True, text=True, capture_output=True)


def verify_tables(repo_root: Path, font_path: Path) -> None:
    res = run_fonttools_cmd(repo_root, ["fonttools", "ttx", "-l", str(font_path)])
    present = set()
    for line in res.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 4 and parts[1].startswith("0x"):
            present.add(parts[0])
    missing = [t for t in REQUIRED_TABLES if t not in present]
    if missing:
        raise RuntimeError(f"Subset font missing required tables: {missing} (present: {sorted(present)})")


def build_subset(repo_root: Path, src_font: Path, out_font: Path) -> None:
    unicodes_arg = ",".join(SUBSET_CODEPOINTS)
    run_fonttools_cmd(
        repo_root,
        [
            "pyftsubset",
            str(src_font),
            f"--output-file={out_font}",
            f"--unicodes={unicodes_arg}",
            "--layout-features=*",
            "--name-IDs=*",
            "--notdef-outline",
            "--no-recalc-timestamp",
            "--drop-tables-=CBDT,CBLC,GSUB",
        ],
    )
    verify_tables(repo_root, out_font)


def main() -> int:
    script_dir = Path(__file__).resolve().parent
    repo_root = script_dir.parents[4]
    default_out = script_dir / "NotoColorEmoji-subset.ttf"
    default_cache = repo_root / "build" / "noto-emoji" / "NotoColorEmoji.ttf"

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--input",
        type=Path,
        default=default_cache,
        help="Path to full upstream NotoColorEmoji.ttf (downloaded if absent)",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=default_out,
        help="Path to subset output font",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Rebuild into a temp file and verify byte-for-byte match with --output",
    )
    args = parser.parse_args()

    src_font = ensure_upstream_font(args.input)

    if args.check:
        if not args.output.is_file():
            print(f"ERROR: committed subset missing: {args.output}", file=sys.stderr)
            return 1
        with tempfile.TemporaryDirectory(prefix="noto-emoji-check-") as td:
            rebuilt = Path(td) / "NotoColorEmoji-subset.ttf"
            build_subset(repo_root, src_font, rebuilt)
            got_bytes = rebuilt.read_bytes()
            want_bytes = args.output.read_bytes()
            if got_bytes != want_bytes:
                print(
                    f"ERROR: {args.output} ({len(want_bytes)} bytes, sha256={hashlib.sha256(want_bytes).hexdigest()}) "
                    f"does not match freshly built subset ({len(got_bytes)} bytes, sha256={hashlib.sha256(got_bytes).hexdigest()})",
                    file=sys.stderr,
                )
                return 1
            print(
                f"OK: {args.output} matches reproducible subset "
                f"({len(want_bytes)} bytes, sha256={hashlib.sha256(want_bytes).hexdigest()})"
            )
            return 0

    build_subset(repo_root, src_font, args.output)
    size = args.output.stat().st_size
    print(f"Wrote {args.output} ({size} bytes, sha256={sha256_file(args.output)})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
