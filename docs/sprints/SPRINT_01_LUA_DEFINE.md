# Sprint 01 — Skema Lua Terpadu `term.define { ... }`

> **Tujuan:** Menyatukan format file Lua (`term.program`, `term.contract`, dan peer deklaratif) menjadi satu konstruktor **`term.define { name, description, peer, allow, args, main }`** yang aman dievaluasi secara parsial oleh tiap subcommand tanpa menjalankan `main`.
> **Spec:** [TERMCTL_SPEC.md §4](../TERMCTL_SPEC.md#4-format-lua-terpadu-termdefine--) · [PROGRAM.md](../PROGRAM.md)
> **Batas Fase:** Core/CLI saja (tidak menyentuh UI / `Term.app`).
> **Standar Implementasi:** Dilarang *glue code*/shim; sebisa mungkin **kurangi line of code** dengan menghapus konstruktor & jalur evaluasi lama, tetap jaga keamanan sandbox serta *memory management* (allocator bersih, tanpa leak/unbounded allocation), dan wajib diuji via **formal verification** + test *meaningful* yang mencakup **edge case** & **security case**.

## Todo List

### 1. Konstruktor & Validasi Lua (`src/features/program/lua/`)
- [x] Tambahkan konstruktor `term.define(t)` di `src/features/program/lua/program.lua` dengan validasi tipe field: `name` (opsional string), `description` (opsional string), `peer` (opsional table `{ key = "x25519:..." }`), `allow` (opsional table kontrak 5 class), `args` (opsional table), `main` (opsional function).
- [x] Pastikan unknown field pada `term.define` langsung menghasilkan error yang jelas.
- [x] Tambahkan helper inspeksi (`is_define`) untuk membedakan manifest valid vs return value salah.

### 2. Evaluator Kontrak & Peer Tanpa Side-Effect (`src/features/program/contract_eval.odin`)
- [x] Perbarui `contract_eval` agar menerima `term.define{...}` di sandbox murni tanpa IO dan **tidak pernah mengeksekusi `main`**.
- [x] Ekstrak field opsional `name` dan `peer.key` (validasi format `x25519:...`) bersama `allow` (5 class: `spawn`, `observe`, `act`, `shape`, `kill`).
- [x] Pastikan file `term.define` yang hanya berisi `peer.key` tanpa `allow` menghasilkan kontrak kosong (`default-deny`) tanpa error.
- [x] Pastikan fungsi atau efek tidak sah di dalam `peer` maupun `allow` tetap ditolak oleh evaluator.

### 3. Integrasi ke Program Runner (`src/features/program/`)
- [x] Perbarui loader program (`termctl program run` / `check` / `ls`) agar membaca `term.define{...}` dan mewajibkan `main` hanya saat dijalankan oleh `program run`.
- [x] Jika `allow` hadir pada file `term.define` yang dijalankan lewat `program run`, otomatis kurung koneksi program ke `core.sock` dengan `NARROW` (*self-confining program*).
- [x] Pastikan `program check` memvalidasi seluruh field yang hadir (`peer`, `allow`, `args`, `main`) tanpa menjalankan `main`.

### 4. Migrasi Test & Dokumentasi
- [x] Perbarui seluruh unit test di `src/features/program/tests/` (termasuk `contract_test.odin`) ke `term.define`.
- [x] Tambah test khusus: 1 file `term.define` yang memuat `peer` + `allow` + `main` sekaligus dapat dibaca aman oleh `contract_eval` tanpa mengeksekusi `main`.
- [x] Perbarui `docs/PROGRAM.md` agar contoh dan dokumentasi memakai `term.define{...}`.
- [x] Hapus konstruktor lama `term.program` & `term.contract` setelah seluruh call site internal dimigrasi.

## Verifikasi (Definition of Done)
- [x] `make check && make test-program && make test-cli` lulus (exit code 0).
- [x] Formal verification lulus (`make formal` / `formal/contract/` mencakup invarian monotonic narrowing `term.define`).
- [x] Test *meaningful* mencakup edge case (file kosong, field salah tipe, `main` tidak dipanggil saat `contract_eval`, batas ukuran) dan security case (sandbox escape attempt, fungsi/IO di dalam `allow`/`peer`, self-confining `program run`).
- [x] Review diff: zero glue code/shim, konstruktor lama dihapus, dan *memory management* bersih tanpa leak.
