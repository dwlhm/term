# Benchmarks

Term measures its parser, session engine, composer, and UI packages directly from the repository `Makefile` rather than publishing unverified marketing tables.

---

## 1. Automated Benchmark Suites (`Makefile`)

Run any suite from the repository root (inside `nix develop` on macOS):

| Target | Entry Point | What It Measures |
| :--- | :--- | :--- |
| `make bench-parser` | `src/cmd/bench_parser` | VT parser + grid throughput across ASCII, CSI, and mixed workloads (`ARGS="--rows 50 --cols 200"`). |
| `make bench-session` | `src/cmd/bench_session` | Headless session suite: parser/OSC hooks, O(1) scroll, inbox ring throughput, keystroke roundtrip, and the zero-allocation gate. |
| `make bench-throughput` | `scripts/stress/throughput.py` | End-to-end PTY → `term-holder` → `term-core` throughput and per-tier CPU (`noview`, `view`, `gui`). |
| `make bench` / `make bench-quick` | `src/cmd/harness_composer` | Retained-layer GPU composer frame cost. |
| `make bench-gui` | `packages/gui/bench` | Immediate-mode UI layout/damage cost on `js-framework-benchmark` operations (zero steady-state allocations). |
| `make bench-chrome` | `packages/composer/bench` | CPU cost of building, hashing, and encoding chrome frames (`gui.Cmd`). |
| `make bench-keymap` | `packages/keymap/bench` | Keymap resolve, build, and reverse-lookup cost at 1,000 bindings. |
| `make bench-text-core` | `packages/text/core/bench` | Line shaping (`HarfBuzz`) and glyph rasterization (`FreeType`) cost. |

---

## 2. Recorded Baselines

- **[IPC & Session Tier Baseline](ipc-baseline.md)** — Recorded numbers for `make bench-session`, `scripts/stress/throughput.py`, and `scripts/stress/session_tiers.py` (recovery after `kill -9`, slow-viewer isolation, idle CPU, keystroke latency, orphan check).
- **`bench/baselines/mac14_2-m2.json`** — Composer harness reference baseline on Apple M2.

---

## 3. Running Comparative `vtebench` Checks Locally

To compare Term against other terminal emulators on your own machine without skewing results with disk I/O or shell startup overhead, generate standardized in-memory VT payloads with `./scripts/bench_comparative.sh`:

```bash
./scripts/bench_comparative.sh
```

The script installs `vtebench` (if needed) and writes three payloads to `$TMPDIR` (default `/tmp`):

- `vte_scroll.txt` — high-volume ASCII scrolling
- `vte_color.txt` — dense 24-bit TrueColor SGR sequences
- `vte_altscreen.txt` — alternate screen buffer switching (`?1049h` / `?1049l`)

### Measurement Hygiene

1. **Identical dimensions & font**: Fix every tested terminal to the same grid (e.g. `80×24` or `120×40`), font family, and font size.
2. **Feature parity**: Use an opaque dark background with blur/transparency and ligatures disabled across all terminals.
3. **Power & display**: Plug into AC power with Low Power Mode disabled on the same display refresh rate.
4. **Warm-up & percentiles**: Discard 1 warm-up run, then run 5 timed iterations and compare median ($p_{50}$) and $p_{95}$ rather than a single best run:

```bash
cat /tmp/vte_scroll.txt > /dev/null
time cat /tmp/vte_scroll.txt
time cat /tmp/vte_color.txt
time cat /tmp/vte_altscreen.txt
```

### Validating Frame Pacing on macOS (Apple Instruments)

Wall-clock `time cat` alone does not detect frame skipping or dropped presents. When profiling `Term.app` on macOS:

1. Launch **Instruments** (`open -a Instruments`) and select **Metal System Trace**.
2. Attach to `Term.app` and stream `/tmp/vte_scroll.txt` while recording.
3. Inspect **Command Buffer Duration** (target `< 8.33 ms` at 120 Hz / `< 16.66 ms` at 60 Hz) and **Display Surface → Present** for dropped frames or stalls.
