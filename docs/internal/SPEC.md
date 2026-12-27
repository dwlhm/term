# Term Architecture & Contract Specification

> **Status:** Target architectural specification (diperbarui 2026-12-13).
> **Fokus Fase Saat Ini:** **Stabilisasi `core` dan CLI headless (`termctl`, `termd`, `term-bridge`).** Lapisan UI / `Term.app` **belum disentuh** pada fase ini dan akan diselaraskan pada fase terpisah setelah `core`/CLI stabil.
> **Dokumen Spesifikasi Terfokus:** [TERMCTL_SPEC.md](TERMCTL_SPEC.md) · [PEER_SPEC.md](PEER_SPEC.md) · [GRANT_SPEC.md](GRANT_SPEC.md) · [PROGRAM.md](PROGRAM.md) · [PROTOCOL.md](PROTOCOL.md)

---

## 1. Visi & Prinsip Dasar

**Term** adalah **Headless Distributed Session Engine** yang fleksibel dan *viewer-agnostic* — dapat berjalan penuh dan dibuka dari terminal mana pun (Ghostty, WezTerm, iTerm2, SSH, Linux, container, CI) tanpa memerlukan `Term.app`. **`Term.app`** hanyalah lapisan GUI viewer first-party yang sepenuhnya opsional.

### Invarian Arsitektur Global
1. **Satu CLI User-Facing (`termctl`)**:
   - **`termctl`** adalah satu-satunya binary CLI yang masuk `$PATH` user.
   - **`termd`** (`term-core`, `term-holder`, `term-history`) dan **`term-bridge`** (Rust) adalah *internal helpers* di `Helpers/` (macOS bundle) atau `libexec/` (Linux/headless), di-spawn otomatis oleh `termctl`.
   - **`Term.app`** adalah aplikasi GUI viewer opsional. CLI `term` miliknya hanya helper jendela lewat `ctl.sock` (lihat §4 dan peta migrasi), bukan CLI kedua untuk session.
   - Pembagian `termctl` (session) dan `term` (jendela), tata bahasanya, dan tes paritasnya: [`CLI_SURFACE.md`](CLI_SURFACE.md).
2. **Simetri Node**: Setiap mesin menjalankan stack headless yang identik (`termctl` + internal helpers `termd` & `term-bridge`). Tidak ada "server edition" vs "client edition" dan tidak ada konsep IP/address di Term.
3. **Headless-First**: `termctl`, `termd`, dan `term-bridge` wajib dapat di-build dan dijalankan tanpa dependency GUI (`SDL3`, `wgpu`, `freetype`, `harfbuzz`, `Metal`, `Vulkan`).
4. **Default-Deny & Monotonic Narrowing**: Koneksi peer yang tersambung tidak otomatis memiliki akses. Setiap arah koneksi tunduk pada kontrak izin (`grants/<nama>.lua`), dan izin yang sudah dipersempit (`NARROW`) tidak pernah dapat diperluas lagi.
5. **Satu Format Lua Terpadu (`term.define`)**: Seluruh definisi `peer`, `grant`, `contract`, dan `program` memakai satu skema deklaratif + Effect runtime (`term.define { ... }`).
6. **Layout Shell Lewat OSC**: Kontrol layout dari dalam shell dilakukan via OSC in-band (`OSC 8400`, `OSC 0/2`, dll.) dan dipetakan secara opsional oleh `Term.app`; terminal non-Term mengabaikannya secara aman. Jendela Term.app sendiri dikendalikan lewat CLI `term` di `ctl.sock`.

### Diagram Arsitektur Menyeluruh

```text
[NODE A]                                                   [NODE B]
┌──────────────────┐                                       ┌──────────────────┐
│ Viewer apa pun   │ (Term.app / Ghostty / iTerm / SSH)    │ (tanpa GUI)      │
└────────┬─────────┘                                       └──────────────────┘
         │  core.sock / peers/<B>.sock
         ▼                                                          ▼
┌──────────────────┐                                       ┌──────────────────┐
│ termctl          │ (satu-satunya CLI di $PATH)           │ termctl          │
└────────┬─────────┘                                       └────────┬─────────┘
         │                                                          │
         ▼                                                          ▼
┌──────────────────┐  peers/B.sock         peers/A.sock    ┌──────────────────┐
│ core.sock        │◄───┐                         ┌───────►│ core.sock        │
│ (internal: termd │    │                         │        │ (internal: termd │
│  term-core,      │    │                         │        │  term-core,      │
│  term-holder,    │    │                         │        │  term-holder,    │
│  term-history)   │    │                         │        │  term-history)   │
└──────────────────┘    │                         │        └──────────────────┘
                        ▼                         ▼
                  ┌─────────────┐  in-band OSC  ┌─────────────┐
                  │ term-bridge │◄═════════════►│ term-bridge │
                  └─────────────┘  (PTY apa pun)└─────────────┘
                   • X25519 identity             • X25519 identity
                   • Noise XX + AEAD             • Noise XX + AEAD
                   • auto-bridge & mux           • auto-bridge & mux
                   • termd bridge-stream         • termd bridge-stream
```

---

## 2. Internal Engine `termd` (`term-core`, `term-holder`, `term-history`)

- **Peran**: Internal helper (tidak masuk `$PATH`), di-spawn otomatis oleh `termctl` dan `term-bridge`.
- **Owns**:
  - Lifecycle session engine lokal dan endpoint `$TERM_SESSION_DIR/core.sock`.
  - Kepemilikan PTY dan child process (`term-holder`), VT state machine, ring grid, `state_sync` delta, `OSC 133`, `OSC 7501`, `OSC 8400`, input encoder, `lease` eksklusif, dan `term-history`.
  - Penegakan `NARROW` per-koneksi dan sesi terkurung (`CREATE` dengan kontrak; monotonic narrowing).
  - Internal entrypoint `termd bridge-stream <nama>` yang dijalankan oleh `term-bridge` untuk menegakkan `grants/<nama>.lua` pada setiap stream masuk peer.
- **Di Luar Cakupan**: Jaringan/transport, kriptografi identitas peer (`term-bridge`), dan GUI (`Term.app`).

---

## 3. Unified CLI `termctl`

Spesifikasi lengkap permukaan CLI, filter, operasi per-sesi (`termctl <id|name|.> <aksi>`), format Lua terpadu `term.define { ... }`, dan exit codes dirinci di:
- **[TERMCTL_SPEC.md](TERMCTL_SPEC.md)** — kontrak lengkap `termctl` (global commands, session actions, `daemon`, `program`, `docs`, `term.define`).
- **[PEER_SPEC.md](PEER_SPEC.md)** — kontrak lengkap `termctl peer` dan internal helper `term-bridge`.
- **[GRANT_SPEC.md](GRANT_SPEC.md)** — kontrak lengkap `termctl grant` (model permission 5 class, OS auth asymmetry, audit log).
- **[PROGRAM.md](PROGRAM.md)** — kontrak Effect runtime `p:...` untuk `main(p, args)`.

---

## 4. Pure Local GUI Viewer (`Term.app`) — *Di Luar Fase Stabilisasi Saat Ini*

> **Catatan Fase:** Bagian ini adalah target desain untuk fase berikutnya setelah `core` dan CLI (`termctl`, `termd`, `term-bridge`) stabil. Kode UI tidak disentuh pada fase stabilisasi core/CLI.

- **Peran**: Aplikasi GUI viewer opsional murni (Metal/wgpu, `packages/composer`, `packages/ui`) yang subscribe ke `core.sock` lokal maupun `$TERM_SESSION_DIR/peers/<nama>.sock`.
- **CLI `term` = helper GUI** (keputusan pemilik 2026-12-24, menggantikan rencana pensiun `ctl.sock`): `term` menjalankan Term.app bila belum jalan, mengubah jendelanya lewat `ctl.sock`, dan membawanya ke depan (membaca keadaan, `view ls`/`group ls`/`popup ls`, tidak). Polanya benda → target → aksi seperti `termctl`: `term <session> attach|focus|zoom|detach|close|swap|split`, `term tab …`, `term popup …`, `term group …`, `term view ls`, `term app reload`; pane bukan benda (satu session satu pane per jendela). Kegunaan utamanya pengujian UI dan agent. Layout yang berasal dari dalam shell tetap dari OSC in-band (`OSC 8400`, `OSC 0/2`).
- **Sepenuhnya Opsional**: Seluruh stack `termctl` + `termd` + `term-bridge` tetap berfungsi 100% tanpa `Term.app` terpasang.

---

## 5. Peta Migrasi (Dari Implementasi Saat Ini → Target Core/CLI)

| Area Saat Ini (Observed) | Target Desain Baru | Fase |
|---|---|---|
| 4 binary di `$PATH` (`term`, `termd`, `termctl`, `termbridge`) | 1 CLI di `$PATH` (`termctl`); `termd` & `term-bridge` jadi internal helpers di `Helpers/`/`libexec/` | **Core/CLI** |
| `termd status/stop/kick/grant` & `termbridge ...` terpisah | Disatukan ke `termctl status`, `termctl daemon`, `termctl grant`, `termctl peer` | **Core/CLI** |
| `termctl <verb> <id>` (flat) + `-it` + `--allow`/`--class` + `--session` | `termctl <id\|name\|.> <aksi>`, `-a`/`--attach`, `--contract <file.lua>` (hapus DSL `--class`/`--allow` & `--session`) | **Core/CLI** |
| `termctl run/check/program`, `termctl skill`, `termctl studio` | `termctl program ls\|run\|check`, `termctl docs [topik\|install\|uninstall\|status]`, `studio` dihapus | **Core/CLI** |
| `term.program` & `term.contract` terpisah | Disatukan ke 1 manifest Lua `term.define { name, description, peer, allow, args, main }` | **Core/CLI** |
| `termbridge` manual `pair*`/`link`/`unlink`/`accept`/`adapter test` | `term-bridge` auto-bridge via authenticated in-band OSC; `termctl peer` cukup 5 verb (`id`, `add`, `revoke`, `rm`, `ls`) | **Core/CLI** |
| `Term.app` + `ctl.sock` + `term view\|group\|tab\|pane\|attach` | `ctl.sock` tetap; CLI `term` jadi helper GUI dengan pola `termctl` (`term <session> <aksi>`, `term tab\|group\|view\|app …`; `term attach`/`term pane` dihapus) | **Fase UI** (dikerjakan 2026-12-24) |
