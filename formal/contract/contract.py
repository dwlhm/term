"""Contract narrowing, checked with z3.

A hand transliteration of src/features/session_proto/contract_within.odin
(within, remaining) and contract_intersect.odin (allows, exp_inter) into
SMT-LIB. Change it together with those files.

Each check asserts the negation of a property: unsat = the property holds
(target lists bounded to N entries), sat = a counterexample. Two checks are
expected to be sat and say so: P1n (the decoder's duration >= 0 check carries
the proof) and P5 (the 1 ns floor of contract_remaining at the narrow's tick).

Every mutant removes one guard of the code and must turn named checks sat, so
a run shows the checker can fail.

usage: python3 -I formal/contract/contract.py [--z3 PATH] [--emit]
exit 0 when every check, mutants included, answers as expected.
"""

import argparse
import subprocess
import sys

N = 3  # target list length the proof covers (the code allows NARROW_MAX_SESSIONS = 64)
U32 = 2**32 - 1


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


class Model:
    def __init__(self, mutant=None):
        self.mutant = mutant
        self.decls = []
        self.out = []

    # ---------- declarations ----------
    def int_(self, n, lo=None, hi=None):
        self.decls.append("(declare-const %s Int)" % n)
        c = []
        if lo is not None:
            c.append("(>= %s %d)" % (n, lo))
        if hi is not None:
            c.append("(<= %s %d)" % (n, hi))
        return c

    def bool_(self, n):
        self.decls.append("(declare-const %s Bool)" % n)
        return []

    # ---------- Expiry_Field: use_limit 0 Missing..3 Unlimited, duration, local_only ----------
    def exp_vars(self, p, nonneg_dur=True):
        return self.int_(p + "_u", 0, 3) + self.int_(p + "_d", 0 if nonneg_dur else None) + self.bool_(p + "_lo")

    @staticmethod
    def use_allows(p, use):
        u = p + "_u"
        return disj(conj("(= %s 1)" % u, "(= %s 0)" % use), conj("(= %s 2)" % u, "(<= %s 1)" % use), "(= %s 3)" % u)

    @staticmethod
    def dead_allows(p, remote, now):
        return conj(neg(conj(p + "_lo", remote)), neg(conj("(> %s_d 0)" % p, "(>= %s %s_d)" % (now, p))))

    def exp_allows(self, p, remote, now, use):
        return conj("(not (= %s_u 0))" % p, self.use_allows(p, use), self.dead_allows(p, remote, now))

    @staticmethod
    def exp_inert(p):
        return disj("(= %s_u 0)" % p, p + "_lo")

    def dur_ok(self, i, o):
        if self.mutant == "exp-duration":
            return "true"
        return imp("(> %s_d 0)" % o, conj("(not (= %s_d 0))" % i, "(<= %s_d %s_d)" % (i, o)))

    def exp_within_local(self, i, o):
        return conj(
            "(not (= %s_u 0))" % i, "(not (= %s_u 0))" % o, "(<= %s_u %s_u)" % (i, o),
            self.dur_ok(i, o), imp(o + "_lo", i + "_lo"),
        )

    def exp_within_remote(self, i, o):
        return disj(self.exp_inert(i), conj(neg(self.exp_inert(o)), "(<= %s_u %s_u)" % (i, o), self.dur_ok(i, o)))

    def exp_within(self, i, o, remote):
        return "(ite %s %s %s)" % (remote, self.exp_within_remote(i, o), self.exp_within_local(i, o))

    # ---------- Sessions_Field: any, own, targets, owned_targets (name 0 = none) ----------
    def sess_vars(self, p):
        c = self.bool_(p + "_any") + self.bool_(p + "_own") + self.int_(p + "_nt", 0, N) + self.int_(p + "_no", 0, N)
        for k in range(N):
            c += self.int_("%s_tid%d" % (p, k), 0, U32) + self.int_("%s_tnm%d" % (p, k), 0)
            c += self.int_("%s_oid%d" % (p, k), 0, U32) + self.int_("%s_onm%d" % (p, k), 0)
        return c

    @staticmethod
    def tmatch(tid, tnm, rid, rnm):
        return conj(
            imp("(> %s 0)" % tid, conj("(not (= %s 0))" % rid, "(= %s %s)" % (rid, tid))),
            imp("(not (= %s 0))" % tnm, conj("(not (= %s 0))" % rnm, "(= %s %s)" % (rnm, tnm))),
        )

    @staticmethod
    def sess_empty(p):
        return conj(neg(p + "_any"), neg(p + "_own"), "(= %s_nt 0)" % p, "(= %s_no 0)" % p)

    def sess_allows(self, p, rid, rnm, rown):
        t = [conj("(> %s_nt %d)" % (p, k), self.tmatch("%s_tid%d" % (p, k), "%s_tnm%d" % (p, k), rid, rnm)) for k in range(N)]
        o = [conj("(> %s_no %d)" % (p, k), self.tmatch("%s_oid%d" % (p, k), "%s_onm%d" % (p, k), rid, rnm)) for k in range(N)]
        return disj(p + "_any", conj(p + "_own", rown), *t, conj(rown, disj(*o)))

    def target_in(self, p, kind, tid, tnm):
        n = "%s_n%s" % (p, kind)
        return disj(*[
            conj("(> %s %d)" % (n, k), self.tmatch("%s_%sid%d" % (p, kind, k), "%s_%snm%d" % (p, kind, k), tid, tnm))
            for k in range(N)
        ])

    def target_all(self, p, tid, tnm):
        return disj(p + "_any", p + "_own", self.target_in(p, "t", tid, tnm), self.target_in(p, "o", tid, tnm))

    def sess_within(self, i, o):
        targets = conj(*[
            imp("(> %s_nt %d)" % (i, k), conj(
                disj(o + "_any", self.target_in(o, "t", "%s_tid%d" % (i, k), "%s_tnm%d" % (i, k))),
                self.target_all(o, "%s_tid%d" % (i, k), "%s_tnm%d" % (i, k)),
            ))
            for k in range(N)
        ])
        owned = conj(*[
            imp("(> %s_no %d)" % (i, k), self.target_all(o, "%s_oid%d" % (i, k), "%s_onm%d" % (i, k)))
            for k in range(N)
        ])
        any_ok = "true" if self.mutant == "sess-any" else neg(conj(i + "_any", neg(o + "_any")))
        body = conj(any_ok, neg(conj(disj(i + "_any", i + "_own"), neg(disj(o + "_any", o + "_own")))), targets, owned)
        return "(ite %s true (ite %s false %s))" % (self.sess_empty(i), self.sess_empty(o), body)

    # ---------- Entry(Sess_Rule) and Entry(Spawn_Rule) ----------
    def entry_vars(self, p):
        return self.bool_(p + "_om") + self.sess_vars(p + "s") + self.exp_vars(p + "e")

    def entry_allows(self, p, rid, rnm, rown, remote, now, use):
        om_ok = "true" if self.mutant == "define-default-allow" else neg(p + "_om")
        return conj(om_ok, self.sess_allows(p + "s", rid, rnm, rown), self.exp_allows(p + "e", remote, now, use))

    def entry_within(self, i, o, remote):
        return "(ite %s true (ite %s true (ite %s false %s)))" % (
            i + "_om", conj(remote, disj(self.sess_empty(i + "s"), self.exp_inert(i + "e"))), o + "_om",
            conj(self.sess_within(i + "s", o + "s"), self.exp_within(i + "e", o + "e", remote)),
        )

    def spawn_vars(self, p):
        return self.bool_(p + "_om") + self.bool_(p + "_mp") + self.int_(p + "_ml", 0, U32) + self.exp_vars(p + "e")

    @staticmethod
    def max_allows(p, used):
        return conj(p + "_mp", "(not (= %s_ml 0))" % p, "(< %s %s_ml)" % (used, p))

    @staticmethod
    def max_empty(p):
        return disj(neg(p + "_mp"), "(= %s_ml 0)" % p)

    def spawn_allows(self, p, used, remote, now, use):
        om_ok = "true" if self.mutant == "define-default-allow" else neg(p + "_om")
        return conj(om_ok, self.max_allows(p, used), self.exp_allows(p + "e", remote, now, use))

    def spawn_within(self, i, o, remote):
        mx = "(ite %s %s (not %s))" % (i + "_mp", conj(o + "_mp", "(<= %s_ml %s_ml)" % (i, o)), o + "_mp")
        return "(ite %s true (ite %s true (ite %s false %s)))" % (
            i + "_om", conj(remote, disj(self.max_empty(i), self.exp_inert(i + "e"))), o + "_om",
            conj(mx, self.exp_within(i + "e", o + "e", remote)),
        )

    # ---------- the script ----------
    def check(self, label, cons, goal_negated, expect):
        self.out.append("(push 1)")
        self.out.append('(echo "== %s (expect %s)")' % (label, expect))
        for c in cons:
            self.out.append("(assert %s)" % c)
        self.out.append("(assert %s)" % goal_negated)
        self.out.append("(check-sat)")
        self.out.append("(pop 1)")

    def script(self):
        base = self.int_("rid", 0, U32) + self.int_("rnm", 0) + self.bool_("rown") + self.int_("now", 0)
        base += self.int_("use", 0, 2) + self.int_("used", 0, U32) + self.bool_("remote")
        base += self.exp_vars("ei") + self.exp_vars("eo")
        base += self.entry_vars("ni") + self.entry_vars("no")
        base += self.spawn_vars("si") + self.spawn_vars("so")
        negative = self.exp_vars("xi", nonneg_dur=False) + self.exp_vars("xo", nonneg_dur=False)
        base += self.int_("elapsed", 0) + self.int_("d", 0)

        self.check("P1 exp_within sound, Local and Remote, duration >= 0", [], conj(
            self.exp_within("ei", "eo", "remote"), self.exp_allows("ei", "remote", "now", "use"),
            neg(self.exp_allows("eo", "remote", "now", "use"))), "unsat")
        self.check("P1n exp_within without the decoder's duration >= 0 check", negative, conj(
            self.exp_within("xi", "xo", "remote"), self.exp_allows("xi", "remote", "now", "use"),
            neg(self.exp_allows("xo", "remote", "now", "use"))), "sat")
        self.check("P2 sess_within sound (N=%d)" % N, [], conj(
            self.sess_within("nis", "nos"), self.sess_allows("nis", "rid", "rnm", "rown"),
            neg(self.sess_allows("nos", "rid", "rnm", "rown"))), "unsat")
        self.check("P3 sess_entry_within sound (N=%d)" % N, [], conj(
            self.entry_within("ni", "no", "remote"),
            self.entry_allows("ni", "rid", "rnm", "rown", "remote", "now", "use"),
            neg(self.entry_allows("no", "rid", "rnm", "rown", "remote", "now", "use"))), "unsat")
        self.check("P4 spawn_within sound", [], conj(
            self.spawn_within("si", "so", "remote"), self.spawn_allows("si", "used", "remote", "now", "use"),
            neg(self.spawn_allows("so", "used", "remote", "now", "use"))), "unsat")

        # P5: outer granted at 0, narrowed at `elapsed` against contract_remaining
        # (max(dur - elapsed, 1) when dur > 0); the inner request comes d after
        # the narrow, which resets granted_at, so the outer would be at elapsed + d.
        self.out.append("(declare-const eo_rem Int)")
        self.out.append("(assert (= eo_rem (ite (> eo_d 0) (ite (> (- eo_d elapsed) 1) (- eo_d elapsed) 1) eo_d)))")

        def within_remaining(i, remote):
            dur = imp("(> eo_rem 0)", conj("(not (= %s_d 0))" % i, "(<= %s_d eo_rem)" % i))
            local = conj("(not (= %s_u 0))" % i, "(not (= eo_u 0))", "(<= %s_u eo_u)" % i, dur, imp("eo_lo", i + "_lo"))
            rem = disj(self.exp_inert(i), conj(neg(self.exp_inert("eo")), "(<= %s_u eo_u)" % i, dur))
            return "(ite %s %s %s)" % (remote, rem, local)

        late = conj(within_remaining("ei", "remote"), self.exp_allows("ei", "remote", "d", "use"),
                    neg(self.exp_allows("eo", "remote", "(+ elapsed d)", "use")))
        self.check("P5 narrow over time, request at the narrow's tick (1 ns floor)", [], late, "sat")
        self.check("P5b narrow over time, request after the narrow's tick", ["(>= d 1)"], late, "unsat")

        # P6: exp_inter under Remote never keeps a live local_only expiry, so a
        # Local holder of the result answers as a Remote one does.
        self.out.append("(declare-const x_u Int)(declare-const x_d Int)(declare-const x_lo Bool)")
        self.out.append(
            "(assert (let ((miss (or (= ei_u 0) (= eo_u 0))) (loc (or ei_lo eo_lo))) (and "
            "(= x_u (ite (or miss loc) 0 (ite (< ei_u eo_u) ei_u eo_u))) "
            "(= x_d (ite (or miss loc) 0 (ite (and (> ei_d 0) (> eo_d 0)) (ite (< ei_d eo_d) ei_d eo_d) "
            "(ite (> ei_d 0) ei_d (ite (> eo_d 0) eo_d 0))))) "
            "(= x_lo (ite (or miss loc) false loc)))))"
        )
        self.check("P6 exp_inter under Remote answers alike for Local and Remote", [], "(not (= %s %s))" % (
            self.exp_allows("x", "false", "now", "use"), self.exp_allows("x", "true", "now", "use")), "unsat")

        # P7: term.define without allow (contract_nothing: all entries omitted)
        # is the bottom element: never allows any request and is always within any outer.
        self.check(
            "P7 term.define default-deny bottom element (Local and Remote)",
            ["ni_om", "si_om"],
            disj(
                self.entry_allows("ni", "rid", "rnm", "rown", "remote", "now", "use"),
                self.spawn_allows("si", "used", "remote", "now", "use"),
                neg(self.entry_within("ni", "no", "remote")),
                neg(self.spawn_within("si", "so", "remote")),
            ),
            "unsat",
        )

        # P8: self-confining term.define (Local intersection of outer and self allow):
        # exp_inter(ei, eo) under Local never widens either outer or self.
        self.out.append("(declare-const xl_u Int)(declare-const xl_d Int)(declare-const xl_lo Bool)")
        self.out.append(
            "(assert (let ((miss (or (= ei_u 0) (= eo_u 0)))) (and "
            "(= xl_u (ite miss 0 (ite (< ei_u eo_u) ei_u eo_u))) "
            "(= xl_d (ite miss 0 (ite (and (> ei_d 0) (> eo_d 0)) (ite (< ei_d eo_d) ei_d eo_d) "
            "(ite (> ei_d 0) ei_d (ite (> eo_d 0) eo_d 0))))) "
            "(= xl_lo (ite miss false (or ei_lo eo_lo))))))"
        )
        self.check(
            "P8 self-confining term.define Local intersection narrows both outer and self",
            [],
            conj(
                self.exp_allows("xl", "false", "now", "use"),
                disj(
                    neg(self.exp_allows("ei", "false", "now", "use")),
                    neg(self.exp_allows("eo", "false", "now", "use")),
                ),
            ),
            "unsat",
        )

        head = ["(set-logic ALL)"] + self.decls + ["(assert %s)" % c for c in base]
        return "\n".join(head + self.out) + "\n"


# What each mutant must turn sat; the rest must answer as without it.
MUTANTS = {
    "sess-any": {"P2", "P3"},
    "exp-duration": {"P1", "P3", "P4"},  # entries and spawn check their expiry with exp_within
    "define-default-allow": {"P3", "P4", "P7"},
}


def run(z3, mutant):
    text = Model(mutant).script()
    try:
        res = subprocess.run([z3, "-in", "-T:240"], input=text, capture_output=True, text=True, check=False)
    except FileNotFoundError:
        return [], 127, "z3 not found at %r: add z3 to the devshell or pass --z3" % z3
    lines = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
    answers = []
    for i, ln in enumerate(lines):
        if ln.startswith("== ") and i + 1 < len(lines):
            label = ln[3:ln.rindex(" (expect ")]
            expect = ln[ln.rindex("(expect ") + 8:-1]
            answers.append((label, expect, lines[i + 1]))
    return answers, res.returncode, res.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--z3", default="z3")
    ap.add_argument("--emit", action="store_true", help="print the SMT-LIB script and stop")
    args = ap.parse_args()
    if args.emit:
        sys.stdout.write(Model().script())
        return 0
    bad = 0
    for mutant in [None, *MUTANTS]:
        answers, code, err = run(args.z3, mutant)
        if code != 0 or len(answers) != 10:
            print("z3 failed (exit %d, %d answers): %s" % (code, len(answers), err.strip()))
            return 1
        for label, expect, got in answers:
            if mutant is not None and label.split()[0] in MUTANTS[mutant]:
                expect = "sat"
            ok = got == expect
            bad += not ok
            print("%s %-14s %s: %s (expect %s)" % ("ok  " if ok else "FAIL", mutant or "code", label, got, expect))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
