# Roadmap Sprint — Stabilisasi Core & Unified CLI (`termctl`)

> **Cakupan Fase:** Fokus penuh pada stabilisasi `core` dan CLI headless (`termctl`, `termd`, `term-bridge`).
> **Di Luar Cakupan:** Lapisan UI / `Term.app` (termasuk pemensiunan `ctl.sock` dan sinkronisasi OSC di GUI) **belum disentuh** di rangkaian sprint ini dan akan dikerjakan pada fase berikutnya setelah Core/CLI stabil.
> **Referensi Spesifikasi:** [SPEC.md](../SPEC.md) · [TERMCTL_SPEC.md](../TERMCTL_SPEC.md) · [PEER_SPEC.md](../PEER_SPEC.md) · [GRANT_SPEC.md](../GRANT_SPEC.md)

## Daftar Sprint

| Sprint | File | Fokus Utama | Status |
|---|---|---|---|
| **Sprint 01** | [SPRINT_01_LUA_DEFINE.md](SPRINT_01_LUA_DEFINE.md) | Skema Lua terpadu `term.define { ... }` (peer, allow, args, main) | Done |
| **Sprint 02** | [SPRINT_02_TERMCTL_CLI.md](SPRINT_02_TERMCTL_CLI.md) | Restrukturisasi CLI `termctl` (`<target> <aksi>`, `ls` filter, `docs`, `program`, hapus `studio`) | Planned |
| **Sprint 03** | [SPRINT_03_GRANT_DAEMON.md](SPRINT_03_GRANT_DAEMON.md) | Penyatuan `termctl grant`, `termctl status`, `termctl daemon`, & `termd` jadi internal helper | Planned |
| **Sprint 04** | [SPRINT_04_PEER_HELPER.md](SPRINT_04_PEER_HELPER.md) | Rename `term-bridge` (internal helper) & implementasi 5 verb `termctl peer` | Planned |
| **Sprint 05** | [SPRINT_05_AUTO_BRIDGE_OSC.md](SPRINT_05_AUTO_BRIDGE_OSC.md) | Auto-bridge lintas mesin via Authenticated In-Band OSC (Noise `XX` + mux) | Planned |

## Aturan Pengerjaan & Standar Kualitas (Berlaku di Semua Sprint)
- **Zero Glue Code**: dilarang membuat wrapper/shim sementara atau lapisan kompensasi untuk mempertahankan desain lama — ubah langsung pada kontrak dan seluruh call site-nya.
- **Kurangi Line of Code (Net Deletion Preferred)**: setiap sprint harus menyederhanakan dan memangkas kode usang, bukan menumpuk kode baru di atas yang lama, sambil tetap menjaga keamanan dan *memory management* (zero-alloc hot path, tanpa kebocoran/use-after-free, batas ukuran eksplisit).
- **Formal Verification & Meaningful Tests**: wajib diuji dengan formal verification (`make formal` — `formal/contract/`, `formal/headless/`, `formal/session/`, `formal/termbridge/`) serta unit/integration test yang *meaningful* mencakup **edge case** (input kosong/batas maksimum/EOF/timeout/race) dan **security case** (spoofing, privilege escalation, path traversal, StrictModes, expired/corrupt contract).
- Setiap sprint harus menjaga build dan test headless tetap hijau sebelum pindah ke sprint berikutnya; centang `[x]` pada setiap task setelah selesai dan terverifikasi.
- Perubahan kode UI (`src/app/term/`, `packages/ui/`, `packages/composer/`) ditunda ke fase UI kecuali penyesuaian minimal agar `make check` tetap kompilasi.
