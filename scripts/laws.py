#!/usr/bin/env python3
"""make laws: done/total per spec tab from docs/laws.tsv.

A law is done when its test still exists and a commit shows that test
failing on code that broke the law (the `red` column). Exit 1 when a listed
test is gone (the registry is stale). Prints one line per tab, then the
gaps; nothing else, so a progress recap costs a few lines.
"""
import pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
REGISTRY = ROOT / "docs" / "laws.tsv"


def test_exists(test):
    where, _, name = test.partition("::")
    if where == "make":
        return re.search(rf"^{re.escape(name)}:", (ROOT / "Makefile").read_text(), re.M) is not None
    if (ROOT / where / "Cargo.toml").exists():  # a Rust crate: a test fn in any of its files
        pat = re.compile(rf"\bfn {re.escape(name)}\(")
        return any(pat.search(f.read_text()) for f in (ROOT / where).rglob("*.rs"))
    pat = re.compile(rf"^{re.escape(name)} :: proc", re.M)
    return any(pat.search(f.read_text()) for f in (ROOT / where).glob("*.odin"))


def main():
    tabs, gaps, stale = {}, [], []
    for line in REGISTRY.read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t") + ["", "", "", ""]
        tab, law, test, red, note = cols[:5]
        done, total = tabs.setdefault(tab, [0, 0])
        if law == "-":
            gaps.append(f"{tab}: {note}")
            continue
        tabs[tab][1] += 1
        if test != "-" and not test_exists(test):
            stale.append(f"{tab} {law}: {test} not found")
            continue
        if test != "-" and red != "-":
            tabs[tab][0] += 1
        else:
            why = "no test" if test == "-" else "not seen red"
            gaps.append(f"{tab} {law}: {why}" + (f" ({note})" if note else ""))
    for tab, (done, total) in tabs.items():
        pct = f"{100 * done // total}%" if total else "no laws"
        print(f"{tab:13} {done}/{total} {pct}")
    for g in gaps:
        print("  gap  " + g)
    for s in stale:
        print("  STALE " + s)
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main())
