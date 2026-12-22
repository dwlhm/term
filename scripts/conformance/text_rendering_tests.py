"""text/core against unicode-org/text-rendering-tests.

Runs the suite's own checker (check.py's ConformanceChecker: it parses each
testcase, runs the engine, and compares SVGs with svgutil.is_similar,
maxDelta=1.0) with packages/text/core/fonttest as the engine, then checks the
outcome against a locked expectations file.

    text_rendering_tests.py --suite DIR --rev SHA --fonttest BIN \
        --expected TSV --out DIR [--update]

The expectations file names its reasons once, then has one line per test id
of the pinned suite:

    @KEY<TAB>why (a cause, with its source)
    ID<TAB>pass
    ID<TAB>fail<TAB>KEY[,KEY...]
    ID<TAB>excluded<TAB>KEY[,KEY...]

The run fails when a pass fails (regression), when a fail passes (remove the
reason, or --update), when an id is missing from either side, when a fail or
excluded line has no reason, or names an undefined one. Excluded cases still
run and their outcome is listed, but it does not fail the run.

check.py's verdict is kept as it is. Next to it, the runner compares the
expected and observed SVGs again without the root viewBox, with the same
svgutil.is_similar (maxDelta=1.0) on the same elements: the suite defines the
glyphs, their order and positions, but no viewBox rule, and each of its
reference engines draws the viewBox from its own platform metrics. A fail
whose glyphs match is a viewBox-only fail and carries the reason key
viewbox-convention; the run fails when a case with that key has glyphs that
no longer match (a glyph regression), and when a viewBox-only fail lacks the
key. The key is only allowed on fail lines.

--update rewrites pass/fail from this run, keeps every reason and every
excluded line, sets or drops viewbox-convention from this run's glyph
comparison, and leaves any other new fail without a reason, so the next run
fails until someone writes one.
"""

import argparse
import copy
import os
import subprocess
import sys
import xml.etree.ElementTree as etree

ENGINE = "TextCore"
FONTTEST_ID = "{https://github.com/OpenType/fonttest}id"
XLINK_HREF = "{http://www.w3.org/1999/xlink}href"
STATUSES = ("pass", "fail", "excluded")
VIEWBOX_KEY = "viewbox-convention"


def load_expected(path):
    header, reasons, rows, errors = [], {}, {}, []
    with open(path, encoding="utf-8") as f:
        lines = list(enumerate(f, 1))
    for n, raw in lines:
        line = raw.rstrip("\n")
        if line.startswith("@"):
            key, _, text = line[1:].partition("\t")
            if not key or not text.strip() or key in reasons:
                errors.append("%s:%d: a reason needs a new key and a text" % (path, n))
            reasons[key] = text
    for n, raw in lines:
        line = raw.rstrip("\n")
        if line.startswith("#") or line.startswith("@") or not line.strip():
            header.append(line)
            continue
        parts = line.split("\t")
        tid, status = parts[0], parts[1] if len(parts) > 1 else ""
        reason = parts[2].strip() if len(parts) > 2 else ""
        if status not in STATUSES:
            errors.append("%s:%d: status %r is not one of %s" % (path, n, status, STATUSES))
        elif status != "pass" and not reason:
            errors.append("%s:%d: %s %s needs a reason" % (path, n, tid, status))
        elif status == "pass" and reason:
            errors.append("%s:%d: %s pass takes no reason" % (path, n, tid))
        for key in filter(None, reason.split(",")):
            if key not in reasons:
                errors.append("%s:%d: %s names reason %r, which no @ line defines" % (path, n, tid, key))
        if VIEWBOX_KEY in reason.split(",") and status != "fail":
            errors.append("%s:%d: %s: %s is only allowed on a fail line" % (path, n, tid, VIEWBOX_KEY))
        if tid in rows:
            errors.append("%s:%d: %s listed twice" % (path, n, tid))
        rows[tid] = (status, reason)
    return header, reasons, rows, errors


def write_expected(path, header, rows):
    with open(path, "w", encoding="utf-8") as f:
        for line in header:
            f.write(line + "\n")
        for tid, (status, reason) in rows:
            f.write("%s\t%s\t%s\n" % (tid, status, reason) if status != "pass" else "%s\tpass\n" % tid)


def keys_of(reason):
    return [k for k in reason.split(",") if k]


def with_viewbox_key(reason, glyphs_match):
    """reason with viewbox-convention set when glyphs_match, else dropped;
    the other keys keep their order."""
    keys = [k for k in keys_of(reason) if k != VIEWBOX_KEY]
    return ",".join(([VIEWBOX_KEY] if glyphs_match else []) + keys)


def without_viewbox(svg):
    """A copy of svg without the root viewBox attribute."""
    plain = copy.deepcopy(svg)
    plain.attrib.pop("viewBox", None)
    return plain


def freestack_report(suite):
    """The suite's published reports/FreeStack.html: per id, the verdict it
    shows and the observed SVG it holds (ids prefixed "OBSERVED/", as
    check.py's add_prefix_to_svg_ids writes them)."""
    doc = etree.parse(os.path.join(suite, "reports", "FreeStack.html")).getroot()
    verdicts, observed = {}, {}
    for e in doc.iter():
        cls = e.attrib.get("class")
        if cls in ("conformance-pass", "conformance-fail") and FONTTEST_ID in e.attrib:
            verdicts[e.attrib[FONTTEST_ID]] = cls == "conformance-pass"
        elif cls == "observed" and FONTTEST_ID in e.attrib:
            svg = e.find("svg")
            if svg is not None:
                observed[e.attrib[FONTTEST_ID]] = svg
    version = doc.find(".//*[@id='EngineVersion']")
    date = doc.find(".//*[@id='Date']")
    return verdicts, observed, (version.text if version is not None else "?"), (date.text if date is not None else "?")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", required=True)
    ap.add_argument("--rev", required=True, help="pinned suite commit")
    ap.add_argument("--fonttest", required=True)
    ap.add_argument("--expected", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--update", action="store_true")
    args = ap.parse_args()

    suite = os.path.abspath(args.suite)
    fonttest = os.path.abspath(args.fonttest)
    expected_path = os.path.abspath(args.expected)
    out = os.path.abspath(args.out)
    head = subprocess.check_output(["git", "-C", suite, "rev-parse", "HEAD"], text=True).strip()
    if head != args.rev:
        sys.exit("text-rendering-tests: %s is at %s, expected %s (make text-rendering-tests)" % (suite, head, args.rev))
    if not os.access(fonttest, os.X_OK):
        sys.exit("text-rendering-tests: missing engine %s" % fonttest)
    header, reasons, expected, errors = load_expected(expected_path)
    if errors and not args.update:
        sys.exit("\n".join(errors))

    # check.py opens fonts/ and testcases/ relative to the suite root.
    sys.path.insert(0, suite)
    os.chdir(suite)
    import check  # the suite's own checker, from --suite
    import svgutil

    class TextCoreChecker(check.ConformanceChecker):
        def __init__(self):
            super().__init__(ENGINE)
            self.command = fonttest

        def get_version(self):
            return subprocess.check_output([self.command, "--engine=" + ENGINE, "--version"]).decode("utf-8")

    etree.register_namespace("svg", "http://www.w3.org/2000/svg")
    etree.register_namespace("xlink", "http://www.w3.org/1999/xlink")
    checker = TextCoreChecker()
    # The same file order and filter as check.py main().
    for filename in sorted(os.listdir("testcases"), key=check.sortkey):
        if filename == "index.html" or not filename.endswith(".html"):
            continue
        checker.check(os.path.join("testcases", filename))
    actual = {tid: checker.conformance[tid] for tid in checker.observed}
    ids = sorted(actual, key=check.sortkey)

    # FreeStack's published output, judged again by this check.py (the report
    # may predate it), and compared with text/core's output token by token.
    fs_published, fs_observed, fs_version, fs_date = freestack_report(suite)
    expected_svg = {}
    for filename in checker.reports:
        for e in checker.reports[filename].findall(".//*[@class='expected']"):
            expected_svg[e.attrib[check.FONTTEST_ID]] = e.find("svg")
    # The second comparison: glyphs only. check.py prefixed the observed ids
    # with "OBSERVED/" after judging (add_prefix_to_svg_ids); undo that on a
    # copy so the symbol ids and hrefs compare as check.py compared them.
    glyphs_match = {}
    for tid in ids:
        observed = checker.observed[tid]
        if tid not in expected_svg or observed.tag != "svg":
            continue  # expected-no-crash case, or the engine did not render
        plain = copy.deepcopy(observed)
        for sym in plain.iter("symbol"):
            sym.attrib["id"] = sym.attrib["id"].replace("OBSERVED/", "", 1)
        for use in plain.iter("use"):
            use.attrib[XLINK_HREF] = use.attrib[XLINK_HREF].replace("#OBSERVED/", "#", 1)
        glyphs_match[tid] = svgutil.is_similar(without_viewbox(expected_svg[tid]), without_viewbox(plain), maxDelta=1.0)

    fs_rejudged, same_svg = {}, {}
    for tid, svg in fs_observed.items():
        checker.normalize_svg(svg)
        if tid in expected_svg:
            plain = copy.deepcopy(svg)
            for sym in plain.iter("symbol"):
                sym.attrib["id"] = sym.attrib["id"].replace("OBSERVED/", "", 1)
            for use in plain.iter("use"):
                use.attrib[XLINK_HREF] = use.attrib[XLINK_HREF].replace("#OBSERVED/", "#", 1)
            fs_rejudged[tid] = svgutil.is_similar(expected_svg[tid], plain, maxDelta=1.0)
        if tid in actual and checker.observed[tid].tag == "svg":
            ours = checker.observed[tid]
            same_svg[tid] = svgutil.is_similar(svg, ours, maxDelta=0.0) and svgutil.is_similar(ours, svg, maxDelta=0.0)

    os.makedirs(out, exist_ok=True)
    checker.write_report(os.path.join(out, "report.html"))

    if args.update:
        rows = []
        for tid in ids:
            status, reason = expected.get(tid, ("", ""))
            if status == "excluded":
                rows.append((tid, ("excluded", reason)))
            elif actual[tid]:
                rows.append((tid, ("pass", "")))
            else:
                rows.append((tid, ("fail", with_viewbox_key(reason if status == "fail" else "", glyphs_match.get(tid, False)))))
        write_expected(expected_path, header, rows)
        print("text-rendering-tests: wrote %d ids to %s" % (len(rows), expected_path))
        return 0

    regressions, fixed, glyph_regressions, viewbox_unmarked = [], [], [], []
    missing = sorted(set(ids) - set(expected), key=check.sortkey)
    stale = sorted(set(expected) - set(ids), key=check.sortkey)
    counts = {"pass": 0, "fail": 0, "excluded": 0}
    excluded_lines, verdict_diff, svg_diff = [], [], []
    compared = 0
    for tid in ids:
        if tid not in expected:
            continue
        status, reason = expected[tid]
        ok = actual[tid]
        counts[status] += 1
        if status == "excluded":
            excluded_lines.append("  %s (%s): %s" % (tid, "passes" if ok else "fails", reason))
            continue
        if status == "pass" and not ok:
            regressions.append(tid)
        if status == "fail" and ok:
            fixed.append(tid)
        if status == "fail" and not ok:
            marked = VIEWBOX_KEY in keys_of(reason)
            if marked and not glyphs_match.get(tid, False):
                glyph_regressions.append(tid)
            if not marked and glyphs_match.get(tid, False):
                viewbox_unmarked.append(tid)
        if tid in same_svg:
            compared += 1
            if not same_svg[tid]:
                svg_diff.append("  %s: text/core %s; %s" % (tid, "pass" if ok else "fail", reason or "pass"))
        fs_ok = fs_rejudged.get(tid, fs_published.get(tid))
        if fs_ok is not None and fs_ok != ok:
            verdict_diff.append("  %s: text/core %s, FreeStack %s" % (tid, "pass" if ok else "fail", "pass" if fs_ok else "fail"))
    rejudge_changed = sorted((t for t in fs_rejudged if t in fs_published and fs_rejudged[t] != fs_published[t]), key=check.sortkey)
    not_in_freestack = [tid for tid in ids if tid not in fs_published]

    lines = [
        "text-rendering-tests %s, engine %s (%s)" % (args.rev, ENGINE, checker.get_version().strip()),
        "cases: %d; pass %d, fail %d (expected; %s: %d, glyph fails: %d), excluded %d" % (
            len(ids), counts["pass"], counts["fail"], VIEWBOX_KEY,
            sum(1 for st, r in expected.values() if st == "fail" and VIEWBOX_KEY in keys_of(r)),
            sum(1 for st, r in expected.values() if st == "fail" and VIEWBOX_KEY not in keys_of(r)),
            counts["excluded"]),
        "published FreeStack report: %s, %s" % (fs_version, fs_date),
        "  its verdict changes when this check.py judges its SVGs: %s" % (", ".join(
            "%s (%s -> %s)" % (t, "pass" if fs_published[t] else "fail", "pass" if fs_rejudged[t] else "fail")
            for t in rejudge_changed) or "none"),
        "  not in the report: %s" % (", ".join(not_in_freestack) or "none"),
        "verdict differs from FreeStack (re-judged), non-excluded cases: %d" % len(verdict_diff),
    ] + verdict_diff + [
        "output differs from FreeStack's SVG (maxDelta 0) in %d of %d compared non-excluded cases:" % (len(svg_diff), compared),
    ] + svg_diff + [
        "excluded (outcome shown, not checked):",
    ] + excluded_lines + [
        "reasons (cases):",
    ] + ["  %s (%d): %s" % (key, sum(1 for st, r in expected.values() if key in keys_of(r)), text)
         for key, text in reasons.items()] + [
        "report: %s" % os.path.join(out, "report.html"),
    ]
    failed = False
    if missing or stale:
        lines.append("ids not in %s: %s" % (expected_path, ", ".join(missing) or "none"))
        lines.append("ids in %s but not in the suite: %s" % (expected_path, ", ".join(stale) or "none"))
        failed = True
    if regressions:
        lines.append("REGRESSIONS (expected pass, failed): " + ", ".join(regressions))
        failed = True
    if fixed:
        lines.append("now passing, update %s: %s" % (expected_path, ", ".join(fixed)))
        failed = True
    if glyph_regressions:
        lines.append("GLYPH REGRESSIONS (%s, glyphs no longer match): %s" % (VIEWBOX_KEY, ", ".join(glyph_regressions)))
        failed = True
    if viewbox_unmarked:
        lines.append("glyphs match, only the viewBox differs; add %s (or --update): %s" % (VIEWBOX_KEY, ", ".join(viewbox_unmarked)))
        failed = True
    lines.append("text-rendering-tests: %s" % ("FAIL" if failed else "OK"))
    summary = "\n".join(lines) + "\n"
    with open(os.path.join(out, "summary.txt"), "w", encoding="utf-8") as f:
        f.write(summary)
    sys.stdout.write(summary)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
