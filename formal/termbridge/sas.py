"""termbridge pairing SAS (Term core Spec v0, tab "termbridge riset", decision 3),
checked by exact expectimax over every schedule a man in the middle can pick.

The protocol under check, run after Noise XX gives each side a handshake
hash h, inside the encrypted channel:
  1. initiator  -> responder  c = commit(h, N_I)       (N_I fresh, hidden)
  2. responder  -> initiator  N_R
  3. initiator  -> responder  N_I                        (checked against c)
  SAS = KDF(h, N_I, N_R) truncated to k bits; both humans compare it.

The attacker sits between I and R: on channel 1 it plays the responder to I,
on channel 2 the initiator to R, and it interleaves the two channels in any
order, choosing each of its own values with everything it has seen so far.
It wins when the two SAS values shown are equal.

Model (the abstraction, not the code: there is no code yet):
  - The commitment is ideal: hiding (the attacker learns nothing of a
    committed value before it is opened) and binding (an opening equals
    what was committed). An honest committed value is therefore drawn at the
    moment it is opened, an attacker's at the moment it commits.
  - KDF as a random oracle on a fresh input is uniform; the model writes it
    as N_I xor N_R xor g(h), with g(a, b) = a*G_A + b*G_B mod 2^k, which a
    responder's choice of b reaches in full (the grinding RFC 6189 §4.4.1.1
    describes for a SAS without commitment).
  - Values live in k bits; ephemerals and nonces share that domain.

Checks:
  S1  with the commitment, the best attacker wins with probability 2^-k
      exactly: one guess per run.
Mutants, each must let the attacker win with probability 1:
  no_commit    SAS = g(h) from the handshake alone (Noise XX without step 1-3)
  reveal_early the initiator opens N_I before it has the responder's N_R
  nonce_first  the responder sends N_R before the initiator has committed

usage: python3 -I formal/termbridge/sas.py
exit 0 when S1 holds and every mutant breaks it.
"""

import sys
from fractions import Fraction
from functools import lru_cache

K = 2  # SAS bits; 2^K values per ephemeral, nonce and SAS
VALUES = range(1 << K)
MASK = (1 << K) - 1
G_A, G_B = 1, 3  # G_B odd: b -> b*G_B mod 2^K is a bijection

# A channel is a list of steps (actor, var):
#   ("honest", v)  the honest party draws v at random (a chance node)
#   ("attacker", v) the attacker picks v (a choice node, max)
# Steps an honest commit or an attacker opening would add carry no choice
# under the ideal commitment, so they do not appear.


def _g(a, b):
    return (a * G_A + b * G_B) & MASK


def _channels(mutant):
    if mutant == "no_commit":
        ch1 = [("honest", "eI"), ("attacker", "eM1")]
        ch2 = [("attacker", "eM2"), ("honest", "eR")]
        return ch1, ch2
    # channel 1: I honest initiator, attacker as responder
    ch1 = [("honest", "eI"), ("attacker", "eM1"), ("attacker", "NR1"), ("honest", "NI")]
    if mutant == "reveal_early":
        ch1 = [("honest", "eI"), ("attacker", "eM1"), ("honest", "NI"), ("attacker", "NR1")]
    # channel 2: attacker as initiator commits NM, R honest
    ch2 = [("attacker", "eM2"), ("honest", "eR"), ("attacker", "NM"), ("honest", "NR")]
    if mutant == "nonce_first":
        ch2 = [("attacker", "eM2"), ("honest", "eR"), ("honest", "NR"), ("attacker", "NM")]
    return ch1, ch2


def _sas(v, mutant):
    if mutant == "no_commit":
        return _g(v["eI"], v["eM1"]), _g(v["eM2"], v["eR"])
    sas_i = v["NI"] ^ v["NR1"] ^ _g(v["eI"], v["eM1"])
    sas_r = v["NM"] ^ v["NR"] ^ _g(v["eM2"], v["eR"])
    return sas_i, sas_r


def best_win(mutant=None):
    """The attacker's best probability of equal SAS values, over every
    interleaving of the two channels and every choice of its own values."""
    ch1, ch2 = _channels(mutant)

    @lru_cache(maxsize=None)
    def value(i1, i2, vals1, vals2):
        if i1 == len(ch1) and i2 == len(ch2):
            v = dict(zip([s[1] for s in ch1], vals1, strict=True))
            v.update(zip([s[1] for s in ch2], vals2, strict=True))
            sas_i, sas_r = _sas(v, mutant)
            return Fraction(1) if sas_i == sas_r else Fraction(0)
        # The attacker decides which channel moves next: it controls delivery.
        options = []
        for which in (1, 2):
            ch, i = (ch1, i1) if which == 1 else (ch2, i2)
            if i == len(ch):
                continue
            actor, _ = ch[i]

            def step(x, which=which):
                if which == 1:
                    return value(i1 + 1, i2, vals1 + (x,), vals2)
                return value(i1, i2 + 1, vals1, vals2 + (x,))

            if actor == "honest":
                options.append(sum(step(x) for x in VALUES) / len(VALUES))
            else:
                options.append(max(step(x) for x in VALUES))
        return max(options)

    return value(0, 0, (), ())


MUTANTS = ("no_commit", "reveal_early", "nonce_first")


def main():
    ok = True
    want = Fraction(1, 1 << K)
    got = best_win()
    print("S1 commit-reveal: best attacker wins %s (want %s)" % (got, want))
    ok &= got == want
    for m in MUTANTS:
        got = best_win(m)
        print("mutant %-12s: best attacker wins %s (want 1)" % (m, got))
        ok &= got == 1
    print("ok" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
