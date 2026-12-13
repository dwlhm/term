# Architecture & Security Overview

Term is designed as a **headless distributed session engine** with an optional native macOS GPU viewer (`Term.app`).

---

## Process Architecture

```text
┌────────────────────────────────────────────────────────────────────┐
│ Viewers (any terminal / Term.app / termctl / Lua programs / CI)   │
└───────────────────────────────┬────────────────────────────────────┘
                                │ Unix socket ($TERM_SESSION_DIR/core.sock)
                                ▼
┌────────────────────────────────────────────────────────────────────┐
│ term-core (termd)                                                  │
│ VT parser · Ring grid · Damage tracker · Watch/Wait · Grant NARROW │
├───────────────────────────────┬────────────────────────────────────┤
│ term-holder (termd)           │ term-history (termd)               │
│ Owns PTYs & child processes   │ Scrollback & block persistence     │
└───────────────────────────────┴────────────────────────────────────┘
                                │
                                │ Optional in-band OSC 8402 over PTY (SSH, etc.)
                                ▼
┌────────────────────────────────────────────────────────────────────┐
│ term-bridge (Rust)                                                 │
│ X25519 identity · Noise XX AEAD · Bidirectional stream mux         │
└────────────────────────────────────────────────────────────────────┘
```

- **Multi-call headless helper (`termd`)**: `term-core`, `term-holder`, and `term-history` are hard links to the same `termd` binary under `libexec/term/` (Linux) or `Helpers/` (macOS bundle), keeping internal helpers off `$PATH` while showing distinct process names in `ps`.
- **Viewer-agnostic**: Sessions live in `term-holder` and `term-core`, completely independent of any window. Closing `Term.app` or disconnecting SSH leaves running processes intact.
- **Zero GUI linkage in headless binaries**: Verified in CI via `scripts/check_headless_symbols.sh` and `ldd` (zero references to `SDL3`, `wgpu`, `freetype`, `harfbuzz`, `Metal`, `Vulkan`, or `/nix/store`).

---

## Performance Invariants

Every performance-critical path is gated by empirical benchmarks (see [Comparative Benchmarks](../benchmarks/comparative.md)):

1. **Steady-state zero allocations**: After initialization, frame cycles perform zero heap allocations. Input rings, EGC pools, shape caches, and GPU atlas slots are pre-allocated.
2. **Zero-overhead ASCII fast path**: Plain ASCII bypasses UTF-8 decoding, font fallback, and complex shaping.
3. **O(changes) work complexity**: Hierarchical damage tracking (`cell → span → row`) and O(1) circular ring-buffer scrolling with zero `memmove`.
4. **0 Hz idle wakeups**: Event-driven wait loop performs zero redraws and zero GPU uploads when idle.

---

## Security Model

- **Local-only control socket**: `core.sock` is restricted to the owning UID (`0700` directory + OS peer credential verification).
- **Untrusted PTY stream**: Every byte from a child PTY is treated as hostile—geometry is bounded (≤ 8192 px, ≤ 16 MPx, 128 MiB media budget), zlib/APC/OSC streams are capped, and file operations stay confined to `$TMPDIR`.
- **Cryptographic peer identity**: `term-bridge` authenticates remote nodes via pinned X25519 keys and Noise `XX_25519_ChaChaPoly_SHA256` with AEAD anti-replay protection. Unknown keys are dropped before a single byte reaches `core.sock`.
- **Default-deny & monotonic narrowing**: Inbound peer streams enter `termd bridge-stream <name>`, which enforces `grants/<name>.lua` via monotonic `NARROW`.
- **Pure Lua effect runtime**: `term.define` programs describe effects declaratively; the native executor enforces all I/O, sandboxing, and grants.

---

## Further Reading

- [Wire Protocol Specification](../PROTOCOL.md)
- [Comparative Benchmarks](../benchmarks/comparative.md)
- [Internal Engineering Specs](https://github.com/dwlhm/term/tree/main/docs/internal)
