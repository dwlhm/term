#!/usr/bin/env python3
"""Build or verify the crafted line-metrics test fonts of packages/text/core.

No real font found for these cases (checked with fontTools in TC6): a face
whose hhea ascender and descender are both zero, and a variable font whose
MVAR varies the line metrics (the MVAR tables in the suite's fonts carry only
stro/xhgt or hcrn/hcrs/sbxo/spxo). So this script draws them from nothing:
every outline and number below is written here, no third-party font data is
used.

  MetricsZeroHhea.ttf  hhea 0/0/0, OS/2 bit 7 clear, sTypo 800/-200/100,
                       usWin 900/300: the hhea-zero fallback picks sTypo*.
  MetricsZeroTypo.ttf  hhea 0/0/0, OS/2 bit 7 clear, sTypo 0/0/0,
                       usWin 900/300: the fallback goes on to usWin*.
  MetricsMVAR.ttf      variable, one axis wght 100..400..900, named instances
                       Light (100), Regular (400), Bold (900); masters differ
                       in sTypo* and usWin* only, so varLib writes MVAR
                       hasc/hdsc/hlgp/hcla/hcld; hhea 950/-250/0 in all masters;
                       glyph A grows from 300 (wght 100) over 500 to 700 units
                       wide (wght 900), advance 400/600/800.

Every font has units per em 1000 and the glyphs .notdef, space and A.

Tool: fontTools, pinned by the repo's flake.lock:
    nix shell --inputs-from <repo_root> nixpkgs#python3Packages.fonttools

Usage:
  build_metrics_fonts.py [--check]
"""

from __future__ import annotations

import argparse
import hashlib
import io
import sys
from pathlib import Path

from fontTools.designspaceLib import AxisDescriptor, DesignSpaceDocument, InstanceDescriptor, SourceDescriptor
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont
from fontTools import varLib

HERE = Path(__file__).resolve().parent
UPEM = 1000
USE_TYPO_METRICS = 1 << 7
REGULAR = 1 << 6
# Fixed so the output is byte-for-byte the same on every run.
TIMESTAMP = 0x00000000E0000000  # head.created/modified, seconds since 1904


def rect(width: int, height: int):
    pen = TTGlyphPen(None)
    pen.moveTo((50, 0))
    pen.lineTo((50, height))
    pen.lineTo((50 + width, height))
    pen.lineTo((50 + width, 0))
    pen.closePath()
    return pen.glyph()


def static_font(family: str, hhea, typo, win, a_width: int, advance: int) -> TTFont:
    fb = FontBuilder(UPEM, isTTF=True)
    order = [".notdef", "space", "A"]
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({0x20: "space", 0x41: "A"})
    fb.setupGlyf({".notdef": rect(400, 600), "space": TTGlyphPen(None).glyph(), "A": rect(a_width, 700)})
    fb.setupHorizontalMetrics({".notdef": (500, 50), "space": (250, 0), "A": (advance, 50)})
    fb.setupHorizontalHeader(ascent=hhea[0], descent=hhea[1], lineGap=hhea[2])
    fb.setupNameTable({
        "copyright": "Crafted test font of the term repository (packages/text/core/tests/fonts/build_metrics_fonts.py)",
        "familyName": family,
        "styleName": "Regular",
        "uniqueFontIdentifier": family + "-Regular",
        "fullName": family + " Regular",
        "psName": family + "-Regular",
        "version": "Version 1.000",
    })
    fb.setupOS2(
        sTypoAscender=typo[0], sTypoDescender=typo[1], sTypoLineGap=typo[2],
        usWinAscent=win[0], usWinDescent=win[1],
        fsSelection=REGULAR, achVendID="NONE", version=4,
    )
    fb.setupPost()
    fb.setupHead(unitsPerEm=UPEM, created=TIMESTAMP, modified=TIMESTAMP)
    return fb.font


def mvar_font() -> TTFont:
    # (wght, sTypo asc/desc/gap, usWin asc/desc, A width, A advance)
    masters = [
        (100, (760, -180, 80), (960, 280), 300, 400),
        (400, (800, -200, 100), (1000, 300), 500, 600),
        (900, (900, -260, 140), (1100, 350), 700, 800),
    ]
    doc = DesignSpaceDocument()
    axis = AxisDescriptor()
    axis.tag, axis.name, axis.minimum, axis.default, axis.maximum = "wght", "Weight", 100, 400, 900
    doc.addAxis(axis)
    for wght, typo, win, a_width, advance in masters:
        src = SourceDescriptor()
        src.font = static_font("MetricsMVAR", (950, -250, 0), typo, win, a_width, advance)
        src.location = {"Weight": wght}
        src.styleName = "w%d" % wght
        doc.addSource(src)
    for wght, name in ((100, "Light"), (400, "Regular"), (900, "Bold")):
        inst = InstanceDescriptor()
        inst.familyName, inst.styleName = "MetricsMVAR", name
        inst.location = {"Weight": wght}
        doc.addInstance(inst)
    vf, _, _ = varLib.build(doc)
    return vf


def serialize(font: TTFont) -> bytes:
    buf = io.BytesIO()
    font.save(buf, reorderTables=True)
    return buf.getvalue()


def build() -> dict[str, bytes]:
    out = {
        "MetricsZeroHhea.ttf": serialize(static_font("MetricsZeroHhea", (0, 0, 0), (800, -200, 100), (900, 300), 500, 600)),
        "MetricsZeroTypo.ttf": serialize(static_font("MetricsZeroTypo", (0, 0, 0), (0, 0, 0), (900, 300), 500, 600)),
        "MetricsMVAR.ttf": serialize(mvar_font()),
    }
    mvar = TTFont(io.BytesIO(out["MetricsMVAR.ttf"]))
    tags = sorted(r.ValueTag for r in mvar["MVAR"].table.ValueRecord)
    if tags != ["hasc", "hcla", "hcld", "hdsc", "hlgp"]:
        sys.exit("MetricsMVAR.ttf: MVAR tags %s, want hasc hcla hcld hdsc hlgp" % tags)
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="fail if a committed font differs from a fresh build")
    args = ap.parse_args()
    fonts = build()
    differ = False
    for name, data in fonts.items():
        path = HERE / name
        if args.check:
            have = path.read_bytes() if path.exists() else b""
            same = have == data
            differ |= not same
            print("%s %s sha256 %s" % ("ok  " if same else "DIFF", name, hashlib.sha256(data).hexdigest()))
        else:
            path.write_bytes(data)
            print("wrote %s (%d bytes, sha256 %s)" % (name, len(data), hashlib.sha256(data).hexdigest()))
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
