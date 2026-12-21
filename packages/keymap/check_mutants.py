"""Mutant verification for packages/keymap.

Removes each resolution rule one at a time via `-define:KEYMAP_MUTANT=<name>`
and verifies that the law test suite compiles cleanly, executes, and rejects
every mutant with a test failure (compile errors are reported as BROKEN).

Usage (inside nix develop):
    python3 -I packages/keymap/check_mutants.py
or via Makefile:
    make test-keymap-mutants
"""

import os
import re
import subprocess
import sys
import tempfile

MUTANTS = [
    ("no_depth", "L2: depth precedence"),
    ("no_source", "L2: source precedence"),
    ("no_order", "L2: declaration order tie-breaker"),
    ("no_disable", "L3: Disable suppression and Unbound"),
    ("no_unbind", "L3: Unbind(c) targeted removal"),
    ("no_repeat", "L8: repeat flag and pending repeat guard"),
    ("no_prefix", "L4: prefix Pending transition"),
]

# Odin's test runner prints e.g.:
#   "Finished 24 tests in 145ms. 3 tests failed." or "1 test failed."
TEST_FAILED_RE = re.compile(r"Finished \d+ tests? in .*\b([1-9]\d*) tests? failed\.")
COMPILE_ERROR_RE = re.compile(r"\.(odin)\(\d+:\d+\)\s+(Syntax |Type |)Error:")


def run_odin_test(mutant: str, tmpdir: str) -> tuple[int, str]:
    out_bin = os.path.join(tmpdir, f"keymap-{mutant}")
    cmd = [
        "odin",
        "test",
        "packages/keymap",
        "-strict-style",
        "-define:ODIN_TEST_THREADS=1",
        f"-define:KEYMAP_MUTANT={mutant}",
        f"-out:{out_bin}",
    ]
    env = os.environ.copy()
    env["TMPDIR"] = tmpdir
    proc = subprocess.run(cmd, capture_output=True, text=True, env=env)
    return proc.returncode, proc.stdout + proc.stderr


def main() -> int:
    bad = []
    with tempfile.TemporaryDirectory(prefix="keymap-mutants-") as tmpdir:
        for name, desc in MUTANTS:
            rc, out = run_odin_test(name, tmpdir)
            if rc == 0:
                print(f"SURVIVED: {name:10s} ({desc}) — tests unexpectedly passed!")
                bad.append(name)
                continue

            has_compile_err = COMPILE_ERROR_RE.search(out) is not None
            m = TEST_FAILED_RE.search(out)
            if has_compile_err or m is None:
                first_line = next((l.strip() for l in out.splitlines() if l.strip()), f"exit {rc}")
                print(f"BROKEN:   {name:10s} ({desc}) — did not reach test failure: {first_line}")
                bad.append(name)
                continue

            fail_count = m.group(1)
            failing_lines = [
                line.strip()
                for line in out.splitlines()
                if "[ERROR]" in line
            ]
            summary = failing_lines[0] if failing_lines else f"{fail_count} test(s) failed"
            print(f"KILLED:   {name:10s} ({desc}) [{fail_count} failed] -> {summary}")
    if bad:
        print(f"\nERROR: {len(bad)} mutant(s) survived or broke: {', '.join(bad)}")
        return 1
    print(f"\nOK: all {len(MUTANTS)} mutants compiled and killed by tests.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
