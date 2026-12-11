"""Law H3 (Term core Spec v0, tab headless), model-checked by enumerating
every reachable state.

A hand transliteration of packages/headless/lease.odin (lease_acquire,
lease_release, lease_blocks, lease_client_gone, lease_session_ended) and of
how term-core hands out Client_Ids (Core.next_client, core_viewer.odin).
Change it together with those files.

Connections have a true identity; the engine sees only the Client_Id label
the embedder gave them. A connection closing and the engine handling
client_gone are separate steps, so a new connection can join in between.

Properties, checked in every reachable state up to DEPTH steps:
  H3a  a send is accepted only from the connection that took the lease
       (or from anyone while nobody holds it);
  H3b  once client_gone for the holder is handled, the lease is free.

Each mutant removes one guard and must break a named property, so a run
shows the checker can fail:
  no_busy   lease_blocks never blocks                      -> H3a
  no_gone   client_gone leaves the lease                   -> H3b
  reuse_id  ids are reused once a connection closes        -> H3a
            (a slot without a generation)

usage: python3 -I formal/headless/lease.py
exit 0 when the model holds and every mutant fails as expected.
"""

import sys
from collections import deque

DEPTH = 8
MAX_CONNECTIONS = 3
LIVE, CLOSED = "live", "closed"  # CLOSED: the engine has not seen client_gone yet

MUTANTS = {"no_busy": "H3a", "no_gone": "H3b", "reuse_id": "H3a"}


class Broken(Exception):
    def __init__(self, law, trace):
        super().__init__("%s broken: %s" % (law, trace))
        self.law = law


def _label(conns, opened, mutant):
    """The Client_Id the embedder gives the next connection."""
    if mutant == "reuse_id":
        used = {label for _, label, st in conns if st == LIVE}
        return min(i for i in range(MAX_CONNECTIONS) if i not in used)
    return opened  # Core.next_client: never handed out twice


def _blocks(owner, label, mutant):
    """lease_blocks."""
    if mutant == "no_busy":
        return False
    return owner is not None and owner != label


def _successors(state, mutant):
    owner, owner_conn, conns, opened, exited = state
    out = []
    if opened < MAX_CONNECTIONS:
        lab = _label(conns, opened, mutant)
        out.append(("open", (owner, owner_conn, conns + ((opened, lab, LIVE),), opened + 1, exited)))
    for i, (conn, lab, st) in enumerate(conns):
        if st == LIVE:
            if owner is None and not exited:  # lease_acquire
                out.append(("lease %d" % conn, (lab, conn, conns, opened, exited)))
            if not exited and not _blocks(owner, lab, mutant):  # send accepted
                if owner is not None and owner_conn != conn:
                    raise Broken("H3a", "send by connection %d while %d holds the lease" % (conn, owner_conn))
            if owner == lab:  # lease_release
                out.append(("release %d" % conn, (None, None, conns, opened, exited)))
            closed = conns[:i] + ((conn, lab, CLOSED),) + conns[i + 1:]
            out.append(("close %d" % conn, (owner, owner_conn, closed, opened, exited)))
        else:  # the engine handles client_gone(lab)
            gone = conns[:i] + conns[i + 1:]
            o, oc = owner, owner_conn
            if owner == lab and mutant != "no_gone":
                o, oc = None, None
            elif owner == lab:
                if not any(c == owner_conn for c, _, _ in gone):
                    raise Broken("H3b", "connection %d is gone and still holds the lease" % conn)
            out.append(("gone %d" % conn, (o, oc, gone, opened, exited)))
    if not exited:  # lease_session_ended
        out.append(("exit", (None, None, conns, opened, True)))
    return out


def check(mutant=None):
    """None when the properties hold, else the law a counterexample breaks."""
    init = (None, None, (), 0, False)
    seen = {init}
    queue = deque([(init, 0, [])])
    while queue:
        state, depth, trace = queue.popleft()
        if depth == DEPTH:
            continue
        try:
            succ = _successors(state, mutant)
        except Broken as b:
            print("  %s: %s after %s" % (mutant or "model", b, trace or "start"))
            return b.law, len(seen)
        for step, nxt in succ:
            if nxt not in seen:
                seen.add(nxt)
                queue.append((nxt, depth + 1, trace + [step]))
    return None, len(seen)


def main():
    ok = True
    law, states = check()
    print("model: %s (%d states, depth %d)" % ("H3 holds" if law is None else "BROKEN " + law, states, DEPTH))
    ok &= law is None
    for mutant, want in MUTANTS.items():
        law, _ = check(mutant)
        good = law == want
        print("mutant %-8s breaks %s: %s" % (mutant, want, "yes" if good else "NO (got %s)" % law))
        ok &= good
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
