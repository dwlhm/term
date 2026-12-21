#!/usr/bin/env python3
"""Run headless editor_demo scripts and compare stdout against golden .expected files."""

import difflib
import os
import subprocess
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <editor_demo_bin>", file=sys.stderr)
        return 2

    demo_bin = sys.argv[1]
    base_dir = os.path.dirname(os.path.abspath(__file__))
    scripts_dir = os.path.join(base_dir, "scripts")

    cases = [
        {
            "name": "basic (mac)",
            "args": [
                "--platform", "mac",
                "--script", os.path.join(scripts_dir, "basic.script"),
            ],
            "expected": os.path.join(scripts_dir, "basic.expected"),
        },
        {
            "name": "user_overrides (linux)",
            "args": [
                "--platform", "linux",
                "--user", os.path.join(base_dir, "user_keymap.json"),
                "--script", os.path.join(scripts_dir, "user_overrides.script"),
            ],
            "expected": os.path.join(scripts_dir, "user_overrides.expected"),
        },
        {
            "name": "unknown_command (mac)",
            "args": [
                "--platform", "mac",
                "--user", os.path.join(scripts_dir, "unknown_command.user.json"),
                "--script", os.path.join(scripts_dir, "unknown_command.script"),
            ],
            "expected": os.path.join(scripts_dir, "unknown_command.expected"),
        },
        {
            "name": "unknown_scope_build (mac)",
            "args": [
                "--platform", "mac",
                "--unchecked-user",
                "--user", os.path.join(scripts_dir, "unknown_scope_build.user.json"),
                "--script", os.path.join(scripts_dir, "unknown_scope_build.script"),
            ],
            "expected": os.path.join(scripts_dir, "unknown_scope_build.expected"),
            "expect_exit": 1,
        },
    ]

    failed = 0
    for case in cases:
        proc = subprocess.run(
            [demo_bin] + case["args"],
            text=True,
            capture_output=True,
        )
        expect_exit = case.get("expect_exit", 0)
        if proc.returncode != expect_exit:
            print(f"FAIL {case['name']}: exit code {proc.returncode} (expected {expect_exit})")
            if proc.stderr:
                print(proc.stderr, end="")
            failed += 1
            continue

        with open(case["expected"], "r", encoding="utf-8") as f:
            expected = f.read()

        if proc.stdout != expected:
            print(f"FAIL {case['name']}: output mismatch")
            diff = difflib.unified_diff(
                expected.splitlines(keepends=True),
                proc.stdout.splitlines(keepends=True),
                fromfile=case["expected"],
                tofile="actual",
            )
            sys.stdout.writelines(diff)
            failed += 1
        else:
            print(f"PASS {case['name']}")

    if failed:
        print(f"{failed}/{len(cases)} example scripts failed")
        return 1
    print(f"OK: all {len(cases)} keymap example scripts passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
