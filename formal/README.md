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
