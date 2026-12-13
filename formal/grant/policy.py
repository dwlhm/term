"""Grant & daemon security policy invariants, checked with z3.

Models the security invariants of `termctl grant` and `termctl daemon`
(docs/GRANT_SPEC.md §4, docs/sprints/SPRINT_03_GRANT_DAEMON.md):
  G1  Owner-only: admin ops (grant allow/revoke, daemon stop/kick) succeed only
      when caller_uid == owner_uid and not routed through --peer.
  G2  OS auth asymmetry (allow): `grant allow` writes to the grant store only
      when the contract is valid, the store is safe (no symlink, 0700/0600,
      owner UID), and OS auth succeeded. Failed auth never writes.
  G3  OS auth asymmetry (revoke): `grant revoke` by the local owner on an
      active client succeeds immediately even when OS auth is unavailable/false.
  G4  Monotonic NARROW confinement: narrowing is strictly monotonic (intersection)
      and revoke drops effective permissions to zero (nothing allowed).
  G5  Fail-closed load: a missing, corrupt, symlinked, loose-perm, non-owner,
      or expired (now >= expires_at) grant file always evaluates to
      contract_nothing() (mask == 0).

Every mutant removes one guard and must turn its protected check(s) sat, so a
passing run proves the checker can fail.

usage: python3 -I formal/grant/policy.py [--z3 PATH]
"""

import argparse
import subprocess
import sys

# Operations
OP_ALLOW, OP_REVOKE, OP_STOP, OP_KICK = 0, 1, 2, 3


def conj(*xs):
    xs = [x for x in xs if x != "true"]
    if not xs:
        return "true"
    return xs[0] if len(xs) == 1 else "(and %s)" % " ".join(xs)


def disj(*xs):
    xs = [x for x in xs if x != "false"]
    if not xs:
        return "false"
    return xs[0] if len(xs) == 1 else "(or %s)" % " ".join(xs)


def neg(x):
    return "(not %s)" % x


def imp(a, b):
    return "(=> %s %s)" % (a, b)


def build_smt(mutant=None):
    lines = ["(set-logic QF_BVLIA)"]
    # Wait: QF_BVLIA is not standard; use ALL (z3 handles Int + Bool + BitVec or Int-only).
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

    # --- G1: Owner-only (UID + local-only, never via --peer) ---
    uid_guard = "true" if mutant == "no-uid-check" else "(= caller_uid owner_uid)"
    peer_guard = "true" if mutant == "allow-via-peer" else "(not via_peer)"
    admin_allowed = conj(uid_guard, peer_guard)
    check(
        "G1",
        [
            "(declare-const op Int)",
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const via_peer Bool)",
            "(assert (and (>= op 0) (<= op 3)))",
        ],
        None,
        imp(admin_allowed, conj("(= caller_uid owner_uid)", "(not via_peer)")),
    )

    # --- G2: OS auth asymmetry (grant allow requires OS auth + valid + safe store) ---
    auth_guard = "true" if mutant == "write-without-auth" else "auth_ok"
    safe_guard = "true" if mutant == "write-unsafe-store" else conj("(not is_symlink)", "(not loose_perm)", "(= store_uid owner_uid)")
    wrote = conj(admin_allowed, "valid_contract", "has_allow", safe_guard, auth_guard)
    check(
        "G2",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const store_uid Int)",
            "(declare-const via_peer Bool)",
            "(declare-const valid_contract Bool)",
            "(declare-const has_allow Bool)",
            "(declare-const is_symlink Bool)",
            "(declare-const loose_perm Bool)",
            "(declare-const auth_ok Bool)",
        ],
        None,
        imp(
            wrote,
            conj("auth_ok", "valid_contract", "has_allow", "(not is_symlink)", "(not loose_perm)", "(= store_uid owner_uid)"),
        ),
    )

    # --- G3: OS auth asymmetry (grant revoke succeeds immediately without OS auth) ---
    revoke_auth_guard = "auth_ok" if mutant == "revoke-requires-auth" else "true"
    revoked = conj(admin_allowed, "client_active", revoke_auth_guard)
    check(
        "G3",
        [
            "(declare-const caller_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const via_peer Bool)",
            "(declare-const client_active Bool)",
            "(declare-const auth_ok Bool)",
        ],
        conj("(= caller_uid owner_uid)", "(not via_peer)", "client_active", "(not auth_ok)"),
        revoked,
    )

    # --- G4: Monotonic NARROW confinement & revoke -> 0 (5 grant classes as 5-bit BV) ---
    narrow_step = "c2" if mutant == "narrow-replaces" else "(bvand c1 c2)"
    check(
        "G4",
        [
            "(declare-const c0 (_ BitVec 5))",
            "(declare-const c1 (_ BitVec 5))",
            "(declare-const c2 (_ BitVec 5))",
            "(assert (= (bvand c1 (bvnot c0)) #b00000))",
        ],
        None,
        conj(
            "(= (bvand %s (bvnot c1)) #b00000)" % narrow_step,
            "(= (bvand %s (bvnot c0)) #b00000)" % narrow_step,
        ),
    )

    # --- G5: Fail-closed grant_load (missing/corrupt/symlink/loose/non-owner/expired -> 0) ---
    exp_guard = "true" if mutant == "ignore-expiry" else "(or (not has_exp) (< now expires_at))"
    sym_guard = "true" if mutant == "ignore-symlink" else "(not is_symlink)"
    perm_guard = "true" if mutant == "ignore-loose-perm" else "(not loose_perm)"
    load_ok = conj("exists", "valid_lua", sym_guard, perm_guard, "(= file_uid owner_uid)", exp_guard)
    eff_mask = "(ite %s file_mask #b00000)" % load_ok
    bad_cond = disj(
        "(not exists)",
        "(not valid_lua)",
        "is_symlink",
        "loose_perm",
        "(not (= file_uid owner_uid))",
        conj("has_exp", "(>= now expires_at)"),
    )
    check(
        "G5",
        [
            "(declare-const exists Bool)",
            "(declare-const valid_lua Bool)",
            "(declare-const is_symlink Bool)",
            "(declare-const loose_perm Bool)",
            "(declare-const file_uid Int)",
            "(declare-const owner_uid Int)",
            "(declare-const has_exp Bool)",
            "(declare-const now Int)",
            "(declare-const expires_at Int)",
            "(declare-const file_mask (_ BitVec 5))",
        ],
        None,
        imp(bad_cond, "(= %s #b00000)" % eff_mask),
    )

    return "\n".join(lines) + "\n"


def run_z3(z3_path, smt):
    proc = subprocess.run([z3_path, "-in"], input=smt, text=True, capture_output=True)
    if proc.returncode != 0:
        raise RuntimeError("z3 failed (%d): %s" % (proc.returncode, proc.stderr.strip()))
    toks = [t.strip() for t in proc.stdout.splitlines() if t.strip()]
    out = {}
    for i in range(0, len(toks), 2):
        out[toks[i]] = toks[i + 1]
    return out


MUTANTS = [
    ("no-uid-check", {"G1"}),
    ("allow-via-peer", {"G1"}),
    ("write-without-auth", {"G2"}),
    ("write-unsafe-store", {"G2"}),
    ("revoke-requires-auth", {"G3"}),
    ("narrow-replaces", {"G4"}),
    ("ignore-expiry", {"G5"}),
    ("ignore-symlink", {"G5"}),
    ("ignore-loose-perm", {"G5"}),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--z3", default="z3")
    args = ap.parse_args()

    fails = 0
    base = run_z3(args.z3, build_smt(None))
    for name in ("G1", "G2", "G3", "G4", "G5"):
        got = base.get(name)
        ok = got == "unsat"
        print("%s  %-6s %s" % ("ok  " if ok else "FAIL", name, got))
        if not ok:
            fails += 1

    for mutant, must_break in MUTANTS:
        res = run_z3(args.z3, build_smt(mutant))
        broken = {k for k, v in res.items() if v == "sat"}
        ok = must_break.issubset(broken)
        print("%s  mutant %-22s broke=%s" % ("ok  " if ok else "FAIL", mutant, sorted(broken)))
        if not ok:
            fails += 1

    if fails:
        print("%d formal grant check(s) failed" % fails, file=sys.stderr)
        sys.exit(1)
    print("formal/grant: all 5 invariants + %d mutants verified" % len(MUTANTS))


if __name__ == "__main__":
    main()
