"""Law H4 (Term core Spec v0, tab headless): a wait ends with its condition
when that held at some time before its deadline, else with Timeout once the
deadline is reached, whatever times the embedder steps at.

A hand transliteration of packages/headless/wait.odin (waits_due with
_settle_due, waits_output, waits_exited, waits_next_due) and of the order
hl.Engine steps them in (packages/headless/engine.odin: engine_pty_data and
engine_pty_exit judge the due waits before their input, engine_tick each
round). Change it together with those files.

Every timeline of up to two outputs (and an exit, for WATCH), quiet 0..2 and
deadline 1..6 is run under every schedule of up to two extra ticks and under
the schedule the waits ask for (waits_next_due). Properties:
  H4a  every schedule gives the same answer (tick independence);
  H4b  the waits' own schedule answers at the instant the answer is due
       (min of the condition's instant and the deadline);
  H4c  the answer is the reference one: the condition, when it held before
       the deadline (a settle with the generation it settled at), else Timeout.

Each mutant changes one rule and must break a named property:
  input_first      output applied before due waits are judged    -> H4c
  settle_from_now  a settle judged at the tick, not its instant  -> H4a
  deadline_late    the deadline needs now > due                  -> H4b
  next_no_settle   waits_next_due ignores the settle instant     -> H4b

usage: python3 -I formal/headless/wait.py
exit 0 when the model holds and every mutant fails as expected.
"""

import itertools
import sys

HORIZON = 6
QUIETS = (0, 1, 2)
OUTPUTS_MAX = 2
EXTRA_TICKS_MAX = 2
LATE = HORIZON + max(QUIETS) + 2  # one tick after everything

MUTANTS = {
    "input_first": "H4c",
    "settle_from_now": "H4a",
    "deadline_late": "H4b",
    "next_no_settle": "H4b",
}


class Wait:
    """One wait on one session, and the session facts it reads."""

    def __init__(self, kind, quiet, due, mutant):
        self.kind, self.quiet, self.due, self.mutant = kind, quiet, due, mutant
        self.gen, self.output_at, self.exited = 0, None, False
        self.answer = None

    def deadline_reached(self, now):  # _deadline_reached
        return now > self.due if self.mutant == "deadline_late" else now >= self.due

    def settle_point(self):  # _settle_point (since = 0, no read)
        return self.output_at + self.quiet if self.gen > 0 else None

    def due_pass(self, now):  # waits_due
        if self.answer:
            return
        if self.kind == "settle":
            at = self.settle_point()
            ok = at is not None and at <= now
            if self.mutant != "settle_from_now":
                ok = ok and at < self.due
            if ok:
                self.answer = ("settled", self.gen)
            elif self.deadline_reached(now):
                self.answer = ("timeout",)
        elif self.deadline_reached(now):
            self.answer = ("timeout",)

    def output(self, now):  # session_printed, then waits_output
        if self.answer:
            return
        self.gen, self.output_at = self.gen + 1, now
        if self.kind == "watch" and self.gen == 1:  # the first output starts a command
            self.answer = ("executing",)
        self.due_pass(now)

    def exit(self):  # waits_exited
        if not self.answer:
            self.exited = True
            self.answer = ("exit",) if self.kind == "watch" else ("settled-exited", self.gen)

    def next_due(self):  # waits_next_due
        due = self.due
        at = self.settle_point() if self.kind == "settle" else None
        if at is not None and self.mutant != "next_no_settle":
            due = min(due, at)
        return due


def step(w, now, outputs, exit_at):
    """One step at now, in hl.Engine's order."""
    if w.mutant != "input_first":
        w.due_pass(now)  # _due, ahead of engine_pty_data / engine_pty_exit
    if now in outputs:
        w.output(now)
    if exit_at == now:
        w.exit()
    w.due_pass(now)  # core_waits_due, the round's own pass


def run(kind, quiet, due, outputs, exit_at, ticks, own, mutant):
    w = Wait(kind, quiet, due, mutant)
    now = 0
    inputs = sorted(set(outputs) | ({exit_at} if exit_at else set()))
    while w.answer is None:
        nxt = [t for t in inputs if t > now]
        if own:
            nxt.append(w.next_due())
        else:
            nxt += [t for t in ticks if t > now]
            nxt = nxt or [LATE]
        nxt = [t for t in nxt if t > now]
        if not nxt:
            return None, None
        now = min(nxt)
        step(w, now, outputs, exit_at)
    return w.answer, now


def reference(kind, quiet, due, outputs, exit_at):
    """The answer law H4 asks for, and the instant it is due."""
    if kind == "settle":
        for i, o in enumerate(outputs):
            nxt = outputs[i + 1] if i + 1 < len(outputs) else None
            if quiet == 0 or nxt is None or nxt >= o + quiet:
                met = o + quiet  # judged before that instant's output, unless quiet is 0
                if met < due:
                    return ("settled", i + 1), met
                break
    else:
        edge = outputs[0] if outputs else None
        if edge is not None and edge < due and (exit_at is None or edge <= exit_at):
            return ("executing",), edge
        if exit_at is not None and exit_at < due:
            return ("exit",), exit_at
    return ("timeout",), due


def check(mutant=None):
    """The laws broken, each with its first counterexample."""
    broken = {}
    for kind in ("settle", "watch"):
        for quiet in QUIETS if kind == "settle" else (0,):
            for due in range(1, HORIZON + 1):
                for k in range(OUTPUTS_MAX + 1):
                    for outputs in itertools.combinations(range(1, HORIZON + 1), k):
                        exits = [None] + (list(range(1, HORIZON + 1)) if kind == "watch" else [])
                        for exit_at in exits:
                            case = (kind, quiet, due, outputs, exit_at)
                            want, instant = reference(*case)
                            seen = {}
                            for m in range(EXTRA_TICKS_MAX + 1):
                                for ticks in itertools.combinations(range(1, LATE), m):
                                    ans, _ = run(*case, ticks, False, mutant)
                                    seen.setdefault(ans, ticks)
                            own, at = run(*case, (), True, mutant)
                            if len(seen) > 1:
                                broken.setdefault("H4a", (case, seen))
                            if at != instant:
                                broken.setdefault("H4b", (case, own, at, instant))
                            if any(a != want for a in seen) or own != want:
                                broken.setdefault("H4c", (case, seen, own, want))
    return broken


def main():
    ok = True
    broken = check()
    print("model: %s" % ("H4 holds" if not broken else "BROKEN %s" % broken))
    ok &= not broken
    for mutant, want in MUTANTS.items():
        broken = check(mutant)
        print("mutant %-15s breaks %s: %s" % (mutant, want, "yes" if want in broken else "NO (broke %s)" % sorted(broken)))
        if want in broken:
            print("  e.g. %s" % (broken[want],))
        ok &= want in broken
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
