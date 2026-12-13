"""Peer helper (`term-bridge`) & `termctl peer` security policy invariants, checked with z3.

Models the security & lifecycle invariants of `termctl peer` and internal helper
`term-bridge` (docs/PEER_SPEC.md, docs/sprints/SPRINT_04_PEER_HELPER.md):
  P1  Owner-only local: peer mutations (add/revoke/rm) succeed only when
      caller_uid == owner_uid and not routed through --peer.
  P2  Default-deny & OS auth asymmetry (peer add):
      - With `allow`: writes pin + grant only when valid, StrictModes 0600 safe,
        and OS auth succeeded; failed auth writes neither pin nor grant.
      - Without `allow`: writes pin only without OS auth, and effective inbound
        grant is default-deny (0).
  P3  Atomicity / rollback (peer add with allow): if writing the grant fails
      after writing the pin, the pin is rolled back so no half-applied state
      (new pin without grant) escapes.
  P4  Instant revoke vs rm (no OS auth):
      - `peer revoke`: succeeds even when OS auth is false/unavailable, clears
        grant & disconnects active remote clients, and PRESERVES the pin.
      - `peer rm`: succeeds without OS auth, clears pin, clears grant, ends live
        bridge, and disconnects active remote clients.
  P5  StrictModes 0600 fail-closed: any pin that is a symlink, has group/other
      permission bits (0o077), or is not owned by owner_uid is unusable.
  P6  Key uniqueness & anti-self-pin: a peer key cannot duplicate another peer's
      pin and cannot equal this node's own identity public key.

Every mutant removes one guard and must turn its protected check(s) sat, so a
passing run proves the checker can fail.

usage: python3 -I formal/termbridge/peer_policy.py [--z3 PATH]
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

    # --- P1: Owner-only local ---
    uid_guard = "true" if mutant == "no-uid-check" else "(= caller_uid owner_uid)"
    peer_guard = "true" if mutant == "allow-via-peer" else "(not via_peer)"
    owner_ok = conj(uid_guard, peer_guard)
    check(
        "P1",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const via_peer Bool)",
        ],
        None,
        imp(owner_ok, conj("(= caller_uid owner_uid)", "(not via_peer)")),
    )

    # --- P2: Default-deny & OS auth asymmetry on peer add ---
    auth_guard = "true" if mutant == "allow-without-auth" else "auth_ok"
    safe_store = (
        "true"
        if mutant == "unsafe-store-write"
        else conj("(not is_symlink)", "(not loose_perm)", "(= store_uid owner_uid)")
    )
    add_with_allow_ok = conj(owner_ok, "valid_key", "has_allow", "valid_allow", safe_store, auth_guard)
    add_pin_only_ok = conj(owner_ok, "valid_key", "(not has_allow)", safe_store)
    wrote_grant = (
        conj(owner_ok, "valid_key", safe_store)
        if mutant == "pin-only-writes-grant"
        else add_with_allow_ok
    )
    wrote_pin = "(or %s %s)" % (add_with_allow_ok, add_pin_only_ok)
    check(
        "P2a",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const store_uid Int)",
            "(declare-const via_peer Bool)",
            "(declare-const valid_key Bool)",
            "(declare-const has_allow Bool)",
            "(declare-const valid_allow Bool)",
            "(declare-const is_symlink Bool)",
            "(declare-const loose_perm Bool)",
            "(declare-const auth_ok Bool)",
        ],
        None,
        conj(
            # Any grant write requires has_allow AND auth_ok AND safe_store
            imp(wrote_grant, conj("has_allow", "auth_ok", "(not is_symlink)", "(not loose_perm)", "(= store_uid owner_uid)")),
            # If has_allow and auth failed, neither pin nor grant is written
            imp(conj("has_allow", "(not auth_ok)"), conj("(not %s)" % wrote_pin, "(not %s)" % wrote_grant)),
        ),
    )
    check(
        "P2b",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const store_uid Int)",
            "(declare-const via_peer Bool)",
            "(declare-const valid_key Bool)",
            "(declare-const has_allow Bool)",
            "(declare-const valid_allow Bool)",
            "(declare-const is_symlink Bool)",
            "(declare-const loose_perm Bool)",
            "(declare-const auth_ok Bool)",
        ],
        conj(
            "(= caller_uid owner_uid)",
            "(not via_peer)",
            "valid_key",
            "(not has_allow)",
            "(not is_symlink)",
            "(not loose_perm)",
            "(= store_uid owner_uid)",
            "(not auth_ok)",
        ),
        # Pin-only add succeeds without OS auth and writes no grant (default-deny)
        conj(add_pin_only_ok, "(not %s)" % wrote_grant),
    )

    # --- P3: Atomicity / rollback on peer add with allow ---
    pin_after = (
        "pin_write_ok"
        if mutant == "no-rollback"
        else "(ite (and pin_write_ok grant_write_ok) true pin_before)"
    )
    grant_after = "(ite (and pin_write_ok grant_write_ok) true grant_before)"
    check(
        "P3",
        [
            "(declare-const pin_before Bool)",
            "(declare-const grant_before Bool)",
            "(declare-const pin_write_ok Bool)",
            "(declare-const grant_write_ok Bool)",
        ],
        "(and (not pin_before) (not grant_before) pin_write_ok (not grant_write_ok))",
        conj("(not %s)" % pin_after, "(not %s)" % grant_after),
    )

    # --- P4: Instant revoke vs rm (without OS auth) ---
    revoke_ok = (
        conj(owner_ok, "peer_known", "auth_ok")
        if mutant == "revoke-needs-auth"
        else conj(owner_ok, "peer_known")
    )
    revoke_pin_after = "false" if mutant == "revoke-deletes-pin" else "pin_before"
    revoke_grant_after = "grant_before" if mutant == "revoke-keeps-grant" else "false"
    revoke_clients_after = "active_clients" if mutant == "revoke-keeps-clients" else "0"
    check(
        "P4a",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const via_peer Bool)",
            "(declare-const peer_known Bool)",
            "(declare-const pin_before Bool)",
            "(declare-const grant_before Bool)",
            "(declare-const active_clients Int)",
            "(declare-const auth_ok Bool)",
        ],
        conj(
            "(= caller_uid owner_uid)",
            "(not via_peer)",
            "peer_known",
            "pin_before",
            "grant_before",
            "(> active_clients 0)",
            "(not auth_ok)",
        ),
        conj(
            revoke_ok,
            "(= %s pin_before)" % revoke_pin_after,
            "(not %s)" % revoke_grant_after,
            "(= %s 0)" % revoke_clients_after,
        ),
    )

    rm_ok = (
        conj(owner_ok, "peer_known", "auth_ok")
        if mutant == "rm-needs-auth"
        else conj(owner_ok, "peer_known")
    )
    rm_pin_after = "pin_before" if mutant == "rm-keeps-pin" else "false"
    rm_grant_after = "grant_before" if mutant == "rm-keeps-grant" else "false"
    rm_bridge_after = "bridge_live" if mutant == "rm-keeps-bridge" else "false"
    rm_clients_after = "0"
    check(
        "P4b",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const via_peer Bool)",
            "(declare-const peer_known Bool)",
            "(declare-const pin_before Bool)",
            "(declare-const grant_before Bool)",
            "(declare-const bridge_live Bool)",
            "(declare-const auth_ok Bool)",
        ],
        conj(
            "(= caller_uid owner_uid)",
            "(not via_peer)",
            "peer_known",
            "pin_before",
            "grant_before",
            "bridge_live",
            "(not auth_ok)",
        ),
        conj(
            rm_ok,
            "(not %s)" % rm_pin_after,
            "(not %s)" % rm_grant_after,
            "(not %s)" % rm_bridge_after,
            "(= %s 0)" % rm_clients_after,
        ),
    )

    # --- P5: StrictModes 0600 fail-closed ---
    sym_guard = "true" if mutant == "accept-symlink" else "(not is_symlink)"
    perm_guard = "true" if mutant == "accept-loose-perm" else "(= foreign_bits 0)"
    uid_file_guard = "true" if mutant == "accept-other-uid" else "(= file_uid owner_uid)"
    pin_usable = conj("is_regular", sym_guard, perm_guard, uid_file_guard, "valid_key")
    check(
        "P5",
        [
            "(declare-const is_regular Bool)",
            "(declare-const is_symlink Bool)",
            "(declare-const foreign_bits Int)",
            "(declare-const file_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const valid_key Bool)",
        ],
        None,
        imp(pin_usable, conj("is_regular", "(not is_symlink)", "(= foreign_bits 0)", "(= file_uid owner_uid)", "valid_key")),
    )

    # --- P6: Key uniqueness & anti-self-pin ---
    dup_guard = "true" if mutant == "allow-dup-key" else "(not key_used_by_other)"
    self_guard = "true" if mutant == "allow-self-key" else "(not (= new_key own_key))"
    pin_accepted = conj(dup_guard, self_guard)
    check(
        "P6",
        [
            "(declare-const new_key Int)",
            "(declare-const own_key Int)",
            "(declare-const key_used_by_other Bool)",
        ],
        None,
        imp(pin_accepted, conj("(not key_used_by_other)", "(not (= new_key own_key))")),
    )

    return "\n".join(lines) + "\n"


CHECKS = ("P1", "P2a", "P2b", "P3", "P4a", "P4b", "P5", "P6")

MUTANTS = {
    "no-uid-check": ("P1",),
    "allow-via-peer": ("P1",),
    "allow-without-auth": ("P2a",),
    "unsafe-store-write": ("P2a",),
    "pin-only-writes-grant": ("P2a", "P2b"),
    "no-rollback": ("P3",),
    "revoke-needs-auth": ("P4a",),
    "revoke-deletes-pin": ("P4a",),
    "revoke-keeps-grant": ("P4a",),
    "revoke-keeps-clients": ("P4a",),
    "rm-needs-auth": ("P4b",),
    "rm-keeps-pin": ("P4b",),
    "rm-keeps-grant": ("P4b",),
    "rm-keeps-bridge": ("P4b",),
    "accept-symlink": ("P5",),
    "accept-loose-perm": ("P5",),
    "accept-other-uid": ("P5",),
    "allow-dup-key": ("P6",),
    "allow-self-key": ("P6",),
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
        print(f"peer {c:3s}: {got} (want unsat)")
        if got != "unsat":
            ok = False

    for m, expected in MUTANTS.items():
        res = run_z3(args.z3, build_smt(m))
        broken = [c for c in expected if res.get(c) == "sat"]
        passed = len(broken) == len(expected)
        print(f"mutant {m:22s}: {'caught' if passed else 'MISSED'} ({', '.join(f'{c}={res.get(c)}' for c in expected)})")
        if not passed:
            ok = False

    print("ok" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
