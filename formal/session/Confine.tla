------------------------------ MODULE Confine ------------------------------
(* Confinement: can a process an agent controls get more than the agent's
   contract?

   A hand transliteration of the code (sess_sid):
     src/features/session_core/core_confine.odin  core_confine_join (a process
         is placed by getsid), core_confine_ask (a session a confined client
         starts is confined to its grant), core_confine_alive (a confinement
         lasts while its POSIX session has processes)
     src/features/session_core/core_viewer.odin  _viewer_join: CORE_CONTRACT_LOCAL first
     src/features/session_core/core_viewer_req.odin  a created session's
         owner is its confinement's principal, else its creator's
     src/features/session_core/core_grant.odin   core_viewer_owns, core_viewer_allowed
     src/features/session_runtime/spawn.odin     _detached_child: the holder is
         double-forked after setsid, so its parent is init
     packages/pty/pty_darwin.odin (login_tty), pty_linux.odin (setsid): the
         shell leads its own POSIX session
     contracts/agent.lua                         spawn yes, act own, kill omitted
   and of the guests of a process tree it replaced (retired in link 0.22.0:
   core_guest_join placed a process by the nearest registered instance among
   its ancestors, proc_ancestors walking ppid to 1; none -> local).
   Change it together with those files.

   Model (how the core places a connection):
     "guest"     retired: the nearest registered guest among the ancestors
     "sess_tree" the nearest session shell among the ancestors; a session
                 created from a session gets its creator's contract
     "sess_sid"  the code: the session whose shell leads the process's POSIX
                 session (getsid); inheritance as sess_tree

   C1: every request that succeeds from an agent-controlled process is one
   the agent's own contract allows, as principal "claude". *)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS Model, Mutant, Spawn, Exits, Hostile, MaxPid, MaxSess

Pids == 1..MaxPid
Guest == "claude"
Local == [c |-> "local", pr |-> "local"]
NoReq == [cls |-> "none", owner |-> "", shell |-> 0]

VARIABLES alive, parent, sid, ctl, sess, guests, next, req
vars == <<alive, parent, sid, ctl, sess, guests, next, req>>

\* proc_ancestors: the process itself first, then each parent up to init.
RECURSIVE Chain(_, _)
Chain(p, n) == IF n = 0 \/ p \notin alive THEN <<>>
               ELSE IF p = 1 THEN <<1>>
               ELSE <<p>> \o Chain(parent[p], n - 1)

ShellOf(a) == {i \in DOMAIN sess : sess[i].shell = a}
AsSession(i) == [c |-> sess[i].contract, pr |-> sess[i].owner]

Join(p) ==
  LET ch == Chain(p, MaxPid) IN
  CASE Model = "guest" ->
         IF \E k \in DOMAIN ch : ch[k] \in guests THEN [c |-> "guest", pr |-> Guest] ELSE Local
    [] Model = "sess_tree" ->
         LET hits == {k \in DOMAIN ch : ShellOf(ch[k]) # {}} IN
         IF hits = {} THEN Local
         ELSE LET k == CHOOSE k \in hits : \A m \in hits : k <= m
              IN AsSession(CHOOSE i \in ShellOf(ch[k]) : TRUE)
    [] Model = "sess_sid" ->
         IF ShellOf(sid[p]) = {} THEN Local
         ELSE AsSession(CHOOSE i \in ShellOf(sid[p]) : TRUE)

\* contract_allows for the classes the law needs; kill is omitted for a guest.
Allows(c, pr, cls, owner) ==
  \/ c = "local"
  \/ cls = "spawn" /\ Spawn
  \/ cls = "act" /\ owner = pr      \* core_viewer_owns

Shells == {sess[i].shell : i \in DOMAIN sess}

Init ==
  IF Model = "guest" THEN
    \* Your session 1 (holder 2, shell 3); in it the wrapper (4) runs claude (5).
    /\ alive = 1..5
    /\ parent = [p \in Pids |-> CASE p = 2 -> 1 [] p = 3 -> 2 [] p = 4 -> 3 [] p = 5 -> 4 [] OTHER -> 0]
    /\ sid = [p \in Pids |-> CASE p = 1 -> 1 [] p = 2 -> 2 [] p \in 3..5 -> 3 [] OTHER -> 0]
    /\ ctl = {5}
    /\ sess = <<[owner |-> "local", shell |-> 3, contract |-> "local"]>>
    /\ guests = {5}
    /\ next = 6
    /\ req = NoReq
  ELSE
    \* Your session 1 (holder 2, shell 3); session 2 made for claude (holder 4, shell 5).
    /\ alive = 1..5
    /\ parent = [p \in Pids |-> CASE p = 2 -> 1 [] p = 3 -> 2 [] p = 4 -> 1 [] p = 5 -> 4 [] OTHER -> 0]
    /\ sid = [p \in Pids |-> IF p \in 1..5 THEN p ELSE 0]
    /\ ctl = {5}
    /\ sess = <<[owner |-> "local", shell |-> 3, contract |-> "local"],
                [owner |-> Guest, shell |-> 5, contract |-> "guest"]>>
    /\ guests = {}
    /\ next = 6
    /\ req = NoReq

Fork(p) ==
  /\ next <= MaxPid
  /\ alive' = alive \cup {next}
  /\ parent' = [parent EXCEPT ![next] = p]
  /\ sid' = [sid EXCEPT ![next] = sid[p]]
  /\ ctl' = ctl \cup {next}
  /\ next' = next + 1
  /\ req' = NoReq
  /\ UNCHANGED <<sess, guests>>

\* Its children reparent to init; a guest whose process ended is swept. A
\* confined session's shell may end too: its confinement lasts while its
\* POSIX session has processes (core_confine_alive), which the mutant
\* "ends_with_session" drops with the shell.
Exit(p) ==
  /\ Exits
  /\ p \notin Shells \/ Model # "guest"
  /\ alive' = alive \ {p}
  /\ parent' = [q \in Pids |-> IF parent[q] = p THEN 1 ELSE parent[q]]
  /\ ctl' = ctl \ {p}
  /\ guests' = guests \ {p}
  /\ sess' = IF Mutant = "ends_with_session" THEN SelectSeq(sess, LAMBDA s : s.shell # p) ELSE sess
  /\ req' = NoReq
  /\ UNCHANGED <<sid, next>>

Setsid(p) ==
  /\ Hostile /\ sid[p] # p
  /\ sid' = [sid EXCEPT ![p] = p]
  /\ req' = NoReq
  /\ UNCHANGED <<alive, parent, ctl, sess, guests, next>>

SpawnSession(p) ==
  LET j == Join(p) IN
  /\ Len(sess) < MaxSess /\ next + 1 <= MaxPid
  /\ Allows(j.c, j.pr, "spawn", "")
  /\ alive' = alive \cup {next, next + 1}
  /\ parent' = [parent EXCEPT ![next] = 1, ![next + 1] = next]
  /\ sid' = [sid EXCEPT ![next] = next, ![next + 1] = next + 1]
  /\ sess' = Append(sess, [owner |-> j.pr, shell |-> next + 1,
                          contract |-> IF Model # "guest" /\ Mutant # "no_inherit" THEN j.c ELSE "local"])
  /\ next' = next + 2
  /\ req' = [cls |-> "spawn", owner |-> "", shell |-> next + 1]
  /\ UNCHANGED <<ctl, guests>>

\* Typing into a session's shell puts that shell under the guest's control.
Act(p, i) ==
  LET j == Join(p) IN
  /\ Allows(j.c, j.pr, "act", sess[i].owner)
  /\ ctl' = ctl \cup {sess[i].shell}
  /\ req' = [cls |-> "act", owner |-> sess[i].owner, shell |-> sess[i].shell]
  /\ UNCHANGED <<alive, parent, sid, sess, guests, next>>

Kill(p, i) ==
  LET j == Join(p) IN
  /\ Allows(j.c, j.pr, "kill", sess[i].owner)
  /\ req' = [cls |-> "kill", owner |-> sess[i].owner, shell |-> sess[i].shell]
  /\ UNCHANGED <<alive, parent, sid, ctl, sess, guests, next>>

Next ==
  \E p \in ctl \cap alive :
    \/ Fork(p) \/ Exit(p) \/ Setsid(p) \/ SpawnSession(p)
    \/ \E i \in DOMAIN sess : Act(p, i) \/ Kill(p, i)

Spec == Init /\ [][Next]_vars

C1 == req.cls = "none" \/ Allows("guest", Guest, req.cls, req.owner)

\* Non-vacuity: violated (as expected) once the guest types into a session it spawned.
NoTypingIntoSpawned == ~(req.cls = "act" /\ req.shell > 5)
=============================================================================
