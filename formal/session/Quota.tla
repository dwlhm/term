------------------------------- MODULE Quota -------------------------------
(* Uses down a chain of confinements: can the sessions an agent starts, and
   the ones those start, spend more than the agent's own spawn max?

   A session a confined client starts inherits its grant, max included
   (core_confine_ask, core_confine_effective: contract_remaining cuts expiry
   only). Every confinement here inherits max M from the root, the agent's.
   As cgroup v2's pids controller counts "the processes currently in the
   cgroup and its descendants" and "nothing can escape the resource
   restrictions imposed by the parent" (docs.kernel.org admin-guide
   cgroup-v2, "PID", "Model of Delegation"), a spawn counts at every
   confinement up the chain and needs room at each.

   Mode:
     "hier"        the code: a spawn needs room at every confinement up the
                   chain and counts at each (core_viewer_allowed,
                   core_viewer_spend); a confinement is kept while it or a
                   confinement below it lives (core_confine_sweep)
     "flat"        mutant: a spawn counts and is checked at its own
                   confinement only
     "hier_sweep"  mutant: a confinement nothing of which lives is dropped
                   even while one below it lives, so the chain ends there

   Q1: the spawns of the root's whole tree never exceed M. *)
EXTENDS Naturals, FiniteSets

CONSTANTS Mode, M, MaxNodes

Nodes == 1..MaxNodes

VARIABLES parent, used, alive, kept, next, total
vars == <<parent, used, alive, kept, next, total>>

\* The chain from n up through the confinements still kept.
RECURSIVE Chain(_, _)
Chain(n, d) == IF d = 0 \/ n = 0 \/ n \notin kept THEN {} ELSE {n} \cup Chain(parent[n], d - 1)

Charged(n) == IF Mode = "flat" THEN {n} ELSE Chain(n, MaxNodes)

\* kept after alive becomes a: what lives, and in "hier" what has a kept
\* confinement below it that does.
RECURSIVE KeptBelow(_, _, _)
KeptBelow(x, a, d) == x \in a \/ (d > 0 /\ \E y \in kept : parent[y] = x /\ KeptBelow(y, a, d - 1))

Sweep(a) == IF Mode = "hier" THEN {x \in kept : KeptBelow(x, a, MaxNodes)} ELSE kept \cap a

Init ==
  /\ parent = [n \in Nodes |-> 0]
  /\ used = [n \in Nodes |-> 0]
  /\ alive = {1}
  /\ kept = {1}
  /\ next = 2
  /\ total = 0

Spawn(n) ==
  /\ next <= MaxNodes
  /\ \A x \in Charged(n) : used[x] < M
  /\ parent' = [parent EXCEPT ![next] = n]
  /\ used' = [x \in Nodes |-> IF x \in Charged(n) THEN used[x] + 1 ELSE used[x]]
  /\ alive' = alive \cup {next}
  /\ kept' = kept \cup {next}
  /\ next' = next + 1
  /\ total' = total + 1

\* Every process of n's POSIX session is gone.
End(n) ==
  /\ alive' = alive \ {n}
  /\ kept' = Sweep(alive \ {n})
  /\ UNCHANGED <<parent, used, next, total>>

Next == \E n \in alive : Spawn(n) \/ End(n)

Spec == Init /\ [][Next]_vars

Q1 == total <= M
=============================================================================
