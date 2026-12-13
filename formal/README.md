# Formal checks

Proofs and model checks that run against term's code, each under a `make`
target. A model here is a hand transliteration of the code it names: change
them together.

## `contract/`: contract narrowing (z3)

`make formal` (needs `z3` on `PATH`) checks the grant algebra of
`src/features/session_proto/contract_within.odin` and
`contract_intersect.odin`:

| Check | Property | Expected |
|---|---|---|
| P1 | `exp_within(i, o)` and `i` allows a request ⇒ `o` allows it (Local and Remote) | unsat |
| P1n | the same without the decoder's `duration >= 0` check | sat: the check carries the proof |
| P2 | `sess_within` is sound (target lists of up to 3 entries) | unsat |
| P3 | `sess_entry_within` is sound | unsat |
| P4 | `spawn_within` is sound | unsat |
| P5 | a narrow cannot outlive its grant, request at the narrow's own tick | sat: the 1 ns floor of `contract_remaining` |
| P5b | the same, request after that tick | unsat |
| P6 | `exp_inter` under Remote answers alike for a Local and a Remote holder | unsat |

Each run also checks mutants of the model (a guard of the code removed) and
expects the checks that guard protects to turn sat, so a passing run shows the
checker can fail. `python3 -I formal/contract/contract.py --emit` prints the
SMT-LIB script.

What it does not cover: list lengths past 3 entries, and the bound a kept
contract must stay within (`contract_keep` refuses lists longer than
`NARROW_MAX_SESSIONS`; `session_proto/tests/bound_test.odin` checks that).

## `headless/`: the lease law H3 and the wait law H4 (explicit-state)

`make formal-headless` (Python only) enumerates every state reachable in 8
steps from connections opening, leasing, releasing, sending, closing, the
engine handling their `client_gone`, and the program ending, over a
transliteration of `packages/headless/lease.odin` and of how term-core hands
out `Client_Id`s (`Core.next_client`).

| Check | Property | Mutant that must break it |
|---|---|---|
| H3a | a send is accepted only from the connection that took the lease | `no_busy` (`lease_blocks` never blocks), `reuse_id` (an id given again once its connection closes) |
| H3b | once `client_gone` for the holder is handled, the lease is free | `no_gone` (`lease_client_gone` keeps it) |

`packages/headless/tests/lease_test.odin` checks the same law against the
code itself, every sequence of 5 steps by two clients.

What it does not cover: more than 3 connections, ids past 2^32 joins
(`next_client` wraps), and the holder side (what reaches the PTY: law H2,
`packages/headless/tests/send_test.odin`).

### `headless/wait.py`: H4

Every timeline of up to two outputs (and an exit, for WATCH), quiet 0..2 and
deadline 1..6, run under every schedule of up to two extra ticks and under
the schedule `waits_next_due` asks for, over a transliteration of
`packages/headless/wait.odin` and of the order `hl.Engine` steps it in
(`engine_pty_data` and `engine_pty_exit` judge the due waits before their
input, `engine_tick` each round).

| Check | Property | Mutant that must break it |
|---|---|---|
| H4a | every schedule gives the same answer | `settle_from_now` (a settle judged at the tick, not at its quiet instant) |
| H4b | the waits' own schedule answers at the instant the answer is due | `deadline_late` (`now > due`), `next_no_settle` (`waits_next_due` ignores the quiet instant) |
| H4c | the answer is the reference one | `input_first` (output applied before due waits are judged) |

`packages/headless/tests/wait_test.odin` runs the same enumeration against
the code; `src/features/session_core/tests/wait_order_test.odin` checks the
core's order. What it does not cover: more than two outputs, a read that
scrolls the session (`reading`; the core runs `waits_due` in the round a
read ends), and more than one wait at a time.

## `termbridge/`: the pairing SAS (exact expectimax)

`make formal-termbridge` (Python only) computes the best probability with
which a man in the middle makes the two SAS values match, over every order
in which it can deliver the messages of its two channels and every value it
can pick from what it has seen. The protocol is decision 3 of the spec doc's
"termbridge riset" tab: Matrix `m.sas.v1` (spec v1.19, "Short Authentication
String (SAS) verification") inside a Noise XX channel. Bob, the acceptor,
commits to his key before Alice sends hers, and opens it after; the SAS is
derived from both keys and the Noise handshake hash.

| Check | Property | Mutant that must break it (attacker wins with 1) |
|---|---|---|
| S1 | the best attacker wins with 2^-k, one guess per run (the spec: "if we verify n bits, then an attacker has a 1 in 2^n chance") | `handshake_only` (SAS from the Noise handshake hash alone), `no_commit` (Bob sends his key without committing first), `early_key` (Bob sends his key before he has Alice's) |

What it does not cover: it is a model of the protocol, not of code (the Rust
code comes later). The commitment is ideal (hiding and binding), ECDH + HKDF
on a fresh key is modelled as `K_A xor K_B xor g(h)`, and `make` runs k = 2
bits; k = 3 gives 1/8 and the same mutants too, but takes about 4 CPU
minutes. A review by a cryptographer, or a symbolic proof (Tamarin,
ProVerif), is still open.

## `session/`: confined sessions, law C1 (TLA+, TLC)

`make formal-session` (needs `tlc` on `PATH`: `nix develop ~/.dotfiles#policy
--command make formal-session`) model-checks `session/Confine.tla`, a
transliteration of how the core places a connection (`core_confine_join`,
`core_confine_ask`, `core_confine_alive`, a created session's owner, the
holder's double fork, the shell's `setsid`) under the grant of
`contracts/agent.lua`, beside the guests of a process tree it replaced
(retired in link 0.22.0). `check.sh` runs
TLC once per row and compares each outcome with the expected one.

C1: every request that succeeds from a process the agent controls (forked
from it, or a shell it typed into) is one the agent's own contract allows.

| Run | Model | Expected |
|---|---|---|
| `guest_retired` | retired guests: the nearest registered guest among the ancestors | violated: a fork whose parent ends is adopted by init and joins as local |
| `guest_retired_nospawn` | the same, the grant without spawn | violated: the same route |
| `guest_retired_noexit` | the same, no process ends | violated: a session the guest spawns has a shell under init, which joins as local |
| `sess_tree` | the nearest session shell among the ancestors, a created session inherits | violated: the orphan route |
| `sess_sid` | the session whose shell leads the process's POSIX session (`getsid`), a created session inherits, a shell may end while its POSIX session has processes: the code (`core_confine_join`, `core_confine_ask`, `core_confine_alive`) | holds |
| `sess_sid_nv` | non-vacuity: the guest spawns a session and types into it | `NoTypingIntoSpawned` violated |
| `sess_sid_no_inherit` | mutant: a created session gets the local grant | violated |
| `sess_sid_ends_with_session` | mutant: a confinement ends with its session's shell | violated: an orphan outlives it |
| `sess_sid_hostile` | a process calls `setsid` on purpose | violated: the documented limit, a guard against accidents and not a boundary against a hostile process of the same uid (`docs/PROTOCOL.md`) |

`session/Quota.tla` (Q1): the spawns of a confined agent's whole tree (the
sessions it starts, and the ones those start, each inheriting its max) never
exceed its own spawn max. As cgroup v2's pids controller counts "the
processes currently in the cgroup and its descendants" and "nothing can
escape the resource restrictions imposed by the parent" (docs.kernel.org,
admin-guide/cgroup-v2, "PID" and "Model of Delegation"), a use counts at
every confinement up the chain and needs room at each (`core_viewer_allowed`,
`core_viewer_spend`, `core_confine_chain_allows`).

| Run | Mode | Expected |
|---|---|---|
| `quota_hier` | the code: counted and checked up the chain, a confinement kept while one below it lives (`core_confine_sweep`) | holds |
| `quota_flat` | mutant: counted at the spender's own confinement only | violated: every child starts with a fresh max |
| `quota_hier_sweep` | mutant: a confinement nothing of which lives is dropped while one below it lives | violated: the chain ends there and its count with it |

`src/features/session_core/tests/confine_test.odin` checks the same routes
against the code with real processes (a confined session's program, its
orphan after the session ended, a session it starts).

What it does not cover: more than 10 pids or 4 sessions (TLC explores the
whole bounded space, not every size), a process whose connection outlives
it, and the platform's `getsid` rules (on Darwin a process of the same uid
can read another's session id; Linux not checked).
