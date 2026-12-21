"""Mutant verification for packages/keymap.

Removes each resolution rule one at a time via `-define:KEYMAP_MUTANT=<name>`
and verifies that the law test suite rejects every mutant (non-zero exit code).

Usage (inside nix develop):
    python3 -I packages/keymap/check_mutants.py
or via Makefile:
    make test-keymap-mutants
"""

import os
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


def run_odin_test(mutant: str, tmpdir: str) -> tuple[int, str]:
    cmd = [
        "odin",
        "test",
        "packages/keymap/tests",
        "-strict-style",
        "-define:ODIN_TEST_THREADS=1",
        f"-define:KEYMAP_MUTANT={mutant}",
    ]
    env = os.environ.copy()
    env["TMPDIR"] = tmpdir
    proc = subprocess.run(cmd, capture_output=True, text=True, env=env)
    return proc.returncode, proc.stdout + proc.stderr


def main() -> int:
    failed = []
    with tempfile.TemporaryDirectory(prefix="keymap-mutants-") as tmpdir:
        for name, desc in MUTANTS:
            rc, out = run_odin_test(name, tmpdir)
            if rc == 0:
                print(f"SURVIVED: {name} ({desc}) — tests unexpectedly passed!")
                failed.append(name)
            else:
                # Extract first failing test line for concise reporting.
                failing_lines = [
                    line.strip()
                    for line in out.splitlines()
                    if "[ERROR]" in line or "FAIL" in line
                ]
                summary = failing_lines[0] if failing_lines else f"exit {rc}"
                print(f"KILLED:   {name:10s} ({desc}) -> {summary}")
    if failed:
        print(f"\nERROR: {len(failed)} mutant(s) survived: {', '.join(failed)}")
        return 1
    print(f"\nOK: all {len(MUTANTS)} mutants killed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
