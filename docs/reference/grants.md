# Grants & `term.define` Reference

All authorization contracts in Term—for remote peers, confined sessions (`termctl new --contract`), and self-confining Lua programs—use a single declarative Lua format: `term.define{…}`.

---

## Commands

```bash
termctl grant ls [--json]                                  # list active grants & connected clients
termctl grant allow <file.lua> [--replace]                 # validate & install grant (requires OS auth)
termctl grant revoke <client-id>                           # disconnect a client immediately (no OS auth)
termctl grant check [--json] [file.lua…]                   # validate syntax and check expiry
termctl grant log [--client <id|name>] [-n <N>] [--json]   # inspect authorization audit trail
```

---

## Contract Schema (`term.define`)

```lua
-- Example: ci-runner.lua
return term.define {
  name = "ci-runner",                -- optional; defaults to filename stem
  peer = {                           -- optional; used with `termctl peer add`
    key = "x25519:AbCdEf...",
  },
  allow = {                          -- optional; omitted = default-deny
    spawn   = { max = 4,              expiry = "8h" },
    observe = { sessions = "any",     expiry = "8h" },
    act     = { sessions = "own",     expiry = "8h" },
    shape   = { sessions = "own",     expiry = "8h" },
    kill    = { sessions = "own",     expiry = "8h" },
  },
}
```

### Permission Classes

Any class omitted from `allow` is denied (`Forbidden`).

| Class | Operations Covered | Fields |
|---|---|---|
| `spawn` | Creating new sessions (`new`) | `max` (integer limit), `expiry` |
| `observe` | Reading screen, history, listing sessions (`ls`, `read`, `snapshot`) | `sessions`, `expiry` |
| `act` | Sending keyboard/mouse input, holding leases, cancelling (`send`, `mouse`, `lease`, `cancel`) | `sessions`, `expiry` |
| `shape` | Resizing PTY dimensions (`resize`) | `sessions`, `expiry` |
| `kill` | Sending signals or terminating sessions (`kill`, `signal`) | `sessions`, `expiry` |

### `sessions` Selectors

| Value | Meaning |
|---|---|
| `"any"` | All live sessions on the local core |
| `"own"` | Only sessions spawned by this principal |
| `{ 5, "build" }` | Specific numeric session IDs or session names |
| `{ own = true, 3, 5 }` | Union: own sessions plus specific sessions |
| `{ owned = { 3, 5 } }` | Specific sessions only if owned by this principal |

### `expiry` Values

- Duration string such as `"30m"`, `"8h"`, `"24h"`, `"7d"` — converted to an absolute `expires_at` timestamp when installed via `grant allow` or `peer add`.
- `"never"` — no expiration.

---

## Security Invariants

1. **Owner-Only Control**: Only the UID owning `core.sock` can manage grants.
2. **OS Auth Asymmetry**:
   - Expanding or installing permissions (`grant allow`, `peer add` with `allow`) **requires OS authentication**: Touch ID in a macOS graphical session, otherwise your account password, asked on the terminal (`termctl peer add laptop: password for ubuntu: `) and checked by PAM.
   - Revoking permissions (`grant revoke`, `peer revoke`, `peer rm`) **never requires OS authentication**, ensuring instant cutoff.
3. **Default-Deny & Monotonic Narrowing**: Unlisted capabilities are denied. A narrowed connection (`NARROW`) can never widen its own grant, and child sessions spawned under a grant inherit a subset of that grant.
4. **Pure Evaluation**: `grant allow` and `grant check` evaluate `.lua` files in a pure sandbox without executing any `main` function.
5. **Fail-Closed on Every Use**: Missing, malformed, or expired grant files immediately evaluate to `contract_nothing()` (all requests return `Forbidden`).
6. **StrictModes Storage**: Stored atomically at `$XDG_CONFIG_HOME/term/grants/<name>.lua` (directory `0700`, file `0600`).
