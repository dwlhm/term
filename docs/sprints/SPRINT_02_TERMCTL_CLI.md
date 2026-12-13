# Sprint 02 — Restrukturisasi Permukaan CLI `termctl`

> **Tujuan:** Menyelaraskan dispatch dan seluruh subcommand sesi, filter `ls`, `program`, dan `docs` pada `termctl` sesuai [TERMCTL_SPEC.md](../TERMCTL_SPEC.md), serta membersihkan `studio` dan `skill`.
> **Spec:** [TERMCTL_SPEC.md](../TERMCTL_SPEC.md)
> **Batas Fase:** Core/CLI saja (tidak menyentuh UI / `Term.app`).
> **Standar Implementasi:** Dilarang *glue code*/shim; sebisa mungkin **kurangi line of code** dengan menghapus `studio`, `skill`, dan dispatch lama, tetap jaga keamanan serta *memory management* (zero-alloc/bounded buffers, tanpa leak), dan wajib diuji via **formal verification** + test *meaningful* yang mencakup **edge case** & **security case**.

## Todo List

### 1. Dispatch Baru `termctl <id|name|.> <aksi>` (`src/app/cli/cli_agent.odin`)
- [x] Definisikan 10 *reserved global verbs* (`new`, `ls`, `status`, `whoami`, `peer`, `grant`, `daemon`, `program`, `docs`, `help`).
- [x] Ubah router utama `termctl`: jika argumen pertama bukan *reserved verb*, perlakukan sebagai target sesi `<id|name>` (atau `.` yang di-resolve ke `$TERM_SESSION_ID`), lalu dispatch argumen kedua ke aksi sesi (`attach`, `read`, `send`, `mouse`, `snapshot`, `lease`, `cancel`, `signal`, `resize`, `kill`).
- [x] Tolak penggunaan 10 *reserved verbs* dan `.` pada `termctl new --name <nama>` dengan exit code `2` dan pesan error jelas.
- [x] Pastikan global options `--peer <nama>` dan `--session-dir <dir>` bekerja sebelum verb global maupun sebelum `<id|name>`.

### 2. Pembaruan `termctl new` (`src/app/cli/cli_agent_new.odin`)
- [x] Ganti flag `-it` menjadi `-a` / `--attach` (default tetap detached).
- [x] Hapus flag `--allow <spec>` (DSL inline); pertahankan `--contract <file.lua>` (memakai `term.define`) dan `--as <nama>`.
- [x] Pastikan `new --contract <file.lua>` menggunakan `name` di dalam file sebagai default `--as` jika `--as` tidak diberikan.

### 3. Filter `termctl ls` (`src/app/cli/cli_session.odin`)
- [x] Tambahkan dukungan filter pada `termctl ls`: default (sessions), `--peer`, `--grant`, `--program`, `--all`, dan `--json` untuk semua mode.
- [x] Pastikan `termctl --peer <nama> ls` tetap menampilkan daftar sesi milik peer tersebut.

### 4. Re-Grouping `termctl program` & Penghapusan `studio`
- [x] Pindahkan `termctl run` dan `termctl check` ke `termctl program run <file.lua|nama> [args...]` dan `termctl program check <file.lua|nama>` (`cli_program.odin`, `cli_run.odin`, `cli_check.odin`).
- [x] Hapus dispatch `termctl studio` dan kode terkait (`cli_studio*.odin`) dari binary `termctl`.

### 5. Penggantian `skill` → `termctl docs` & `termctl help`
- [x] Ganti `cli_skill.odin` menjadi `cli_docs.odin` dengan subcommand: `termctl docs [topik]` (`session`, `peer`, `grant`, `daemon`, `program`, `define`, `osc`), `termctl docs install`, `termctl docs uninstall`, `termctl docs status`.
- [x] Perbarui konten embedded docs (`skill_content.odin` → `docs_content.odin`) agar mencerminkan syntax CLI baru (`termctl <target> <aksi>`, `peer`, `grant`, `daemon`, `program`, `term.define`).
- [x] Perbarui `termctl help [verb]` (`cli_help.odin`) agar 100% cocok dengan `TERMCTL_SPEC.md`.

### 6. Test & Skrip Gate
- [x] Perbarui seluruh unit test di `src/app/cli/*_test.odin` ke pola `<id|name> <aksi>`, `-a`, `program run|check`, dan `docs`.
- [x] Perbarui `scripts/check_termctl_exit_codes.sh` dan `scripts/check_termctl_laws.sh` agar sesuai kontrak baru.

## Verifikasi (Definition of Done)
- [x] `make check && make test-cli` lulus (exit code 0).
- [x] `make check-termctl-exit-codes && make check-termctl-laws && make check-headless-symbols` lulus (exit code 0).
- [x] Formal verification lulus (`make formal-headless && make formal-session`).
- [x] Test *meaningful* mencakup edge case (10 reserved names ditolak di `new --name`, `.` di luar `$TERM_SESSION_ID`, filter `ls` kosong/JSON, argumen malformed) dan security case (path traversal pada `--session-dir`/`--peer`, `--contract` confinement).
- [x] Review diff: zero glue code/shim, `studio` & `skill` lama dihapus (net LOC turun), dan *memory management* bersih.
