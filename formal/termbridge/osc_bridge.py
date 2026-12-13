"""Authenticated in-band OSC 8402 auto-bridge protocol invariants, checked with z3.

Models the framing, Noise XX handshake gate, anti-replay / AEAD spoofing
resistance, passive non-Term safety, and cleanup lifecycle of Sprint 05
(docs/PROTOCOL.md, docs/PEER_SPEC.md §5, docs/sprints/SPRINT_05_AUTO_BRIDGE_OSC.md):

  B1  Bounded OSC framing & reassembly:
      - Every emitted/accepted OSC sequence is <= 4096 bytes and total
        reassembled message <= 65535 bytes (NOISE_MAX_MESSAGE).
      - Corrupt, oversized, or out-of-order OSC frames are dropped without
        disrupting the user's PTY (pty_alive remains true).
  B2  Noise XX state machine & key-pin gate:
      - Neither `peers/<name>.sock` nor `core.sock` access can exist before
        mutual Noise XX reaches Linked AND peer key matches a StrictModes
        0600 pin AND pin is still present after socket bind.
      - Key_Mismatch always refuses and leaves zero sockets / zero core access.
  B3  Anti-replay & AEAD spoof resistance:
      - Replayed packets (pkt_nonce <= rx_nonce) or failed AEAD tags are
        dropped, never reach mux/core, never advance rx_nonce, and never tear
        down the user's PTY.
  B4  Non-Term & plain-shell safety:
      - `term-core` writes zero OSC bytes to PTY stdin unless a pinned
        ANNOUNCE was observed (plain shells never receive unsolicited OSC).
      - A non-Term terminal drops unknown OSC 8402 without printing garbage.
  B5  Cleanup lifecycle (zero FD/process leak):
      - On PTY exit, session kill, `peer rm`, detach, or keepalive timeout,
        `peers/<name>.sock` is removed, `term-bridge` is reaped, and zero
        bridge FDs remain open.

Every mutant removes one guard and must turn its protected check(s) sat, so a
passing run proves the checker can fail.

usage: python3 -I formal/termbridge/osc_bridge.py [--z3 PATH]
"""

import argparse
import subprocess
import sys


def conj(*xs):
    xs = [x for x in xs if x != "true"]
    if not xs:
        return "true"
    return xs[0] if len(xs) == 1 else "(and %s)" % " ".join(xs)


def imp(a, b):
    return "(=> %s %s)" % (a, b)


def build_smt(mutant=None):
    lines = ["(set-logic ALL)"]

    def check(name, decls, pre, prop):
        lines.append("(push)")
        lines.extend(decls)
        if pre:
            lines.append("(assert %s)" % pre)
        lines.append("(assert (not %s))" % prop)
        lines.append('(echo "%s")' % name)
        lines.append("(check-sat)")
        lines.append("(pop)")

    # --- B1: Bounded OSC framing & reassembly, PTY survives bad OSC ---
    osc_bound = "true" if mutant == "no-osc-bound" else "(<= osc_bytes 4096)"
    msg_bound = "true" if mutant == "no-msg-bound" else "(<= reasm_bytes 65535)"
    order_guard = "true" if mutant == "allow-out-of-order" else "in_order"
    b64_guard = "true" if mutant == "allow-bad-b64" else "valid_b64"
    frame_accepted = conj(osc_bound, msg_bound, order_guard, b64_guard, "valid_ver")
    pty_alive_after = "frame_accepted_var" if mutant == "bad-osc-kills-pty" else "pty_alive_before"

    check(
        "B1a",
        [
            "(declare-const osc_bytes Int)",
            "(declare-const reasm_bytes Int)",
            "(declare-const in_order Bool)",
            "(declare-const valid_b64 Bool)",
            "(declare-const valid_ver Bool)",
        ],
        None,
        imp(
            frame_accepted,
            conj("(<= osc_bytes 4096)", "(<= reasm_bytes 65535)", "in_order", "valid_b64", "valid_ver"),
        ),
    )
    check(
        "B1b",
        [
            "(declare-const pty_alive_before Bool)",
            "(declare-const frame_accepted_var Bool)",
        ],
        conj("pty_alive_before", "(not frame_accepted_var)"),
        pty_alive_after,
    )

    # --- B2: Noise XX state machine & key-pin gate ---
    # Phase: 0 = Idle, 1 = Handshake, 2 = Linked
    hs_done = "true" if mutant == "socket-before-linked" else "(= phase 2)"
    key_guard = "true" if mutant == "ignore-key-mismatch" else "key_matches_pin"
    pin_still = "true" if mutant == "skip-recheck-pin" else "still_pinned"
    strict_pin = "true" if mutant == "allow-unsafe-pin" else "pin_strict_0600"
    socket_bound = conj(hs_done, key_guard, pin_still, strict_pin)
    core_reachable = "true" if mutant == "core-without-socket" else socket_bound

    check(
        "B2",
        [
            "(declare-const phase Int)",
            "(declare-const key_matches_pin Bool)",
            "(declare-const still_pinned Bool)",
            "(declare-const pin_strict_0600 Bool)",
        ],
        None,
        conj(
            imp(socket_bound, conj("(= phase 2)", "key_matches_pin", "still_pinned", "pin_strict_0600")),
            imp(core_reachable, socket_bound),
            imp("(not key_matches_pin)", conj("(not %s)" % socket_bound, "(not %s)" % core_reachable)),
        ),
    )

    # --- B3: Anti-replay & AEAD spoof resistance ---
    nonce_guard = "true" if mutant == "allow-replay" else "(> pkt_nonce rx_nonce)"
    aead_guard = "true" if mutant == "skip-aead" else "aead_ok"
    delivered_to_mux = conj("(= phase 2)", nonce_guard, aead_guard)
    rx_nonce_after = (
        "(+ rx_nonce 1)"
        if mutant == "advance-nonce-on-fail"
        else "(ite %s pkt_nonce rx_nonce)" % delivered_to_mux
    )
    pty_alive_b3 = "aead_ok" if mutant == "aead-fail-kills-pty" else "pty_alive"

    check(
        "B3a",
        [
            "(declare-const phase Int)",
            "(declare-const pkt_nonce Int)",
            "(declare-const rx_nonce Int)",
            "(declare-const aead_ok Bool)",
        ],
        None,
        imp(delivered_to_mux, conj("(= phase 2)", "(> pkt_nonce rx_nonce)", "aead_ok")),
    )
    check(
        "B3b",
        [
            "(declare-const phase Int)",
            "(declare-const pkt_nonce Int)",
            "(declare-const rx_nonce Int)",
            "(declare-const aead_ok Bool)",
            "(declare-const pty_alive Bool)",
        ],
        conj("(= phase 2)", "(not aead_ok)", "pty_alive"),
        conj("(not %s)" % delivered_to_mux, "(= %s rx_nonce)" % rx_nonce_after, pty_alive_b3),
    )

    # --- B4: Passive host & non-Term safety ---
    announce_guard = "true" if mutant == "host-sends-unsolicited" else "saw_pinned_announce"
    cooldown_guard = "true" if mutant == "no-cooldown" else "(not in_cooldown)"
    host_writes_osc = conj(announce_guard, cooldown_guard)
    non_term_screen_dirty = "true" if mutant == "non-term-prints-garbage" else "false"

    check(
        "B4",
        [
            "(declare-const saw_pinned_announce Bool)",
            "(declare-const in_cooldown Bool)",
        ],
        None,
        conj(
            imp("(not saw_pinned_announce)", "(not %s)" % host_writes_osc),
            imp("in_cooldown", "(not %s)" % host_writes_osc),
            "(not %s)" % non_term_screen_dirty,
        ),
    )

    # --- B5: Cleanup lifecycle (zero socket / process / FD leak) ---
    ended = "(or pty_exited session_killed peer_removed detached keepalive_timeout)"
    sock_after = "true" if mutant == "leak-socket" else "(ite %s false sock_before)" % ended
    proc_after = "true" if mutant == "leak-process" else "(ite %s false proc_before)" % ended
    fds_after = "open_fds_before" if mutant == "leak-fd" else "(ite %s 0 open_fds_before)" % ended

    check(
        "B5",
        [
            "(declare-const pty_exited Bool)",
            "(declare-const session_killed Bool)",
            "(declare-const peer_removed Bool)",
            "(declare-const detached Bool)",
            "(declare-const keepalive_timeout Bool)",
            "(declare-const sock_before Bool)",
            "(declare-const proc_before Bool)",
            "(declare-const open_fds_before Int)",
        ],
        conj(ended, "sock_before", "proc_before", "(> open_fds_before 0)"),
        conj("(not %s)" % sock_after, "(not %s)" % proc_after, "(= %s 0)" % fds_after),
    )

    return "\n".join(lines) + "\n"


CHECKS = ("B1a", "B1b", "B2", "B3a", "B3b", "B4", "B5")

MUTANTS = {
    "no-osc-bound": ("B1a",),
    "no-msg-bound": ("B1a",),
    "allow-out-of-order": ("B1a",),
    "allow-bad-b64": ("B1a",),
    "bad-osc-kills-pty": ("B1b",),
    "socket-before-linked": ("B2",),
    "ignore-key-mismatch": ("B2",),
    "skip-recheck-pin": ("B2",),
    "allow-unsafe-pin": ("B2",),
    "core-without-socket": ("B2",),
    "allow-replay": ("B3a",),
    "skip-aead": ("B3a", "B3b"),
    "advance-nonce-on-fail": ("B3b",),
    "aead-fail-kills-pty": ("B3b",),
    "host-sends-unsolicited": ("B4",),
    "no-cooldown": ("B4",),
    "non-term-prints-garbage": ("B4",),
    "leak-socket": ("B5",),
    "leak-process": ("B5",),
    "leak-fd": ("B5",),
}


def run_z3(z3_bin, smt):
    r = subprocess.run([z3_bin, "-in"], input=smt, capture_output=True, text=True, check=False)
    if r.returncode != 0:
        sys.exit(f"z3 failed ({r.returncode}): {r.stderr.strip() or r.stdout.strip()}")
    out = [l.strip() for l in r.stdout.splitlines() if l.strip()]
    res = {}
    for i in range(0, len(out), 2):
        res[out[i]] = out[i + 1]
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--z3", default="z3")
    ap.add_argument("--emit", action="store_true")
    args = ap.parse_args()

    if args.emit:
        sys.stdout.write(build_smt())
        return 0

    base = run_z3(args.z3, build_smt())
    ok = True
    for c in CHECKS:
        got = base.get(c)
        print(f"osc_bridge {c:3s}: {got} (want unsat)")
        if got != "unsat":
            ok = False

    for m, expected in MUTANTS.items():
        res = run_z3(args.z3, build_smt(m))
        broken = [c for c in expected if res.get(c) == "sat"]
        passed = len(broken) == len(expected)
        print(
            f"mutant {m:24s}: {'caught' if passed else 'MISSED'} "
            f"({', '.join(f'{c}={res.get(c)}' for c in expected)})"
        )
        if not passed:
            ok = False

    print("ok" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
