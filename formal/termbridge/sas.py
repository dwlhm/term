"""termbridge pairing SAS (Term core Spec v0, tab "termbridge riset", decision 3):
Matrix m.sas.v1 run inside a Noise XX channel, checked by exact expectimax
over every schedule a man in the middle can pick.

The protocol under check (Matrix spec v1.19, client-server API, "Short
Authentication String (SAS) verification", steps 3-13; matrix-spec
content/client-server-api/modules/end_to_end_encryption.md at 3ae935f):
the dialer is Alice, the acceptor Bob.
  1. Alice -> Bob    start
  2. Bob   -> Alice  commitment = hash(K_B public, start)   (K_B fresh, hidden)
  3. Alice -> Bob    K_A public                              (K_A fresh)
  4. Bob   -> Alice  K_B public; Alice checks the commitment
  5. both show SAS = HKDF(ECDH(K_A, K_B), info naming both keys and h)
"if we verify n bits, then an attacker has a 1 in 2^n chance of success"
(same section), the property checked here.

The attacker sits between Alice and Bob: on channel 1 it plays Bob to
Alice, on channel 2 Alice to Bob, and it interleaves the two channels in any
order, choosing each of its own values with everything it has seen so far.
It wins when the two SAS values shown are equal.

Model (the protocol, not code: termbridge's Rust code comes later):
  - The commitment is ideal: hiding (nothing of K_B leaks before step 4)
    and binding (step 4 opens what step 2 committed). An honest committed
    value is therefore drawn when it is opened, an attacker's when it
    commits.
  - ECDH + HKDF on a fresh key is uniform; the model writes the SAS as
    K_A xor K_B xor g(h), with g(a, b) = a*G_A + b*G_B mod 2^k, which a
    responder's Noise ephemeral b reaches in full: the grinding RFC 6189
    section 4.4.1.1 describes for a SAS without commitment.
  - Values live in k bits; ephemerals, SAS keys and the SAS share that domain.

Checks:
  S1  with the commitment, the best attacker wins with probability 2^-k
      exactly: one guess per run.
Mutants, each must let the attacker win with probability 1:
  handshake_only  SAS = g(h) from Noise XX alone (no m.sas.v1)
  no_commit       Bob sends K_B without committing first (step 2 skipped)
  early_key       Bob sends K_B before it has Alice's K_A

usage: python3 -I formal/termbridge/sas.py
exit 0 when S1 holds and every mutant breaks it.
"""

import sys
from fractions import Fraction
from functools import lru_cache

K = 2  # SAS bits; 2^K values per ephemeral, SAS key and SAS
VALUES = range(1 << K)
MASK = (1 << K) - 1
G_A, G_B = 1, 3  # G_B odd: b -> b*G_B mod 2^K is a bijection

# A channel is a list of steps (actor, var):
#   ("honest", v)   the honest party draws v at random (a chance node)
#   ("attacker", v) the attacker picks v (a choice node, max)
# Under the ideal commitment an honest commit or an attacker's opening is no
# choice, so neither appears; an honest key appears where it is opened.


def _g(a, b):
    return (a * G_A + b * G_B) & MASK


def _channels(mutant):
    # Noise XX first on both channels: the initiator's e, then the responder's.
    if mutant == "handshake_only":
        return [("honest", "eA"), ("attacker", "eM1")], [("attacker", "eM2"), ("honest", "eB")]
    # Channel 1: Alice honest; the attacker plays Bob and commits to K_M1
    # before Alice's K_A arrives.
    ch1 = [("honest", "eA"), ("attacker", "eM1"), ("attacker", "KM1"), ("honest", "KA")]
    if mutant == "no_commit":
        ch1 = [("honest", "eA"), ("attacker", "eM1"), ("honest", "KA"), ("attacker", "KM1")]
    # Channel 2: Bob honest, committed; the attacker plays Alice and sends
    # K_M2, then Bob opens K_B.
    ch2 = [("attacker", "eM2"), ("honest", "eB"), ("attacker", "KM2"), ("honest", "KB")]
    if mutant == "early_key":
        ch2 = [("attacker", "eM2"), ("honest", "eB"), ("honest", "KB"), ("attacker", "KM2")]
    return ch1, ch2


def _sas(v, mutant):
    if mutant == "handshake_only":
        return _g(v["eA"], v["eM1"]), _g(v["eM2"], v["eB"])
    sas_alice = v["KA"] ^ v["KM1"] ^ _g(v["eA"], v["eM1"])
    sas_bob = v["KM2"] ^ v["KB"] ^ _g(v["eM2"], v["eB"])
    return sas_alice, sas_bob


def best_win(mutant=None):
    """The attacker's best probability of equal SAS values, over every
    interleaving of the two channels and every choice of its own values."""
    ch1, ch2 = _channels(mutant)

    @lru_cache(maxsize=None)
    def value(i1, i2, vals1, vals2):
        if i1 == len(ch1) and i2 == len(ch2):
            v = dict(zip([s[1] for s in ch1], vals1, strict=True))
            v.update(zip([s[1] for s in ch2], vals2, strict=True))
            sas_alice, sas_bob = _sas(v, mutant)
            return Fraction(1) if sas_alice == sas_bob else Fraction(0)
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


MUTANTS = ("handshake_only", "no_commit", "early_key")


def main():
    ok = True
    want = Fraction(1, 1 << K)
    got = best_win()
    print("S1 m.sas.v1 commitment: best attacker wins %s (want %s)" % (got, want))
    ok &= got == want
    for m in MUTANTS:
        got = best_win(m)
        print("mutant %-14s: best attacker wins %s (want 1)" % (m, got))
        ok &= got == 1
    print("ok" if ok else "FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
