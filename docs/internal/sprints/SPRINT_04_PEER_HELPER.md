# Sprint 04 — Rename `term-bridge` (Internal Helper) & CLI `termctl peer`

> **Tujuan:** Mengganti nama binary Rust `termbridge` → `term-bridge` sebagai internal helper (keluar dari `$PATH`), menghapus verb lama (`pair*`, `link`, `unlink`, `accept`, `adapter test`), dan mengimplementasikan 5 verb `termctl peer` sesuai [PEER_SPEC.md](../PEER_SPEC.md).
> **Spec:** [PEER_SPEC.md](../PEER_SPEC.md) · [TERMCTL_SPEC.md §3.3](../TERMCTL_SPEC.md#33-domain-subcommands-top-level)
> **Batas Fase:** Core/CLI saja (tidak menyentuh UI / `Term.app`).
> **Standar Implementasi:** Dilarang *glue code*/shim; sebisa mungkin **kurangi line of code** dengan menghapus modul `pair*`/`probe`/verb lama di `bridge/`, tetap jaga keamanan (StrictModes `0600`, default-deny, OS auth) serta *memory management*, dan wajib diuji via **formal verification** + test *meaningful* yang mencakup **edge case** & **security case**.

## Todo List

### 1. Rename `termbridge` → `term-bridge` (Internal Helper)
- [x] Ubah nama target binary Cargo di `bridge/` menjadi `term-bridge` (tetap kompatibel dengan `cargo build --locked --release`).
- [x] Perbarui `Makefile`, `scripts/package_linux.sh`, `scripts/bundle_frameworks.sh`, dan `scripts/check_headless_symbols.sh` agar output-nya `term-bridge` di lokasi internal helper (`Helpers/` atau `libexec/`), bukan di `$PATH` (`~/.local/bin/`).
- [x] Bersihkan subcommand CLI user-facing yang dipensiunkan dari `bridge/termbridge/src/main.rs` (`pair`, `pair-wait`, `pair-accept`, `unpair`, `adapter test`, dan modul `pairing.rs` / `probe.rs` bila tidak lagi dipakai).

### 2. Implementasi 5 Verb `termctl peer` (`src/app/cli/cli_peer.odin`)
- [x] `termctl peer id [--json]`: delegasikan ke internal helper `term-bridge` untuk cetak public key `x25519:...` & fingerprint (auto-generate `identity.key` `0600` bila belum ada).
- [x] `termctl peer add <file.lua> [--replace]`: evaluasi `term.define` di sandbox murni (tanpa jalankan `main`) → validasi `peer.key` → jika `allow` ada, minta **OS auth** lalu tulis pin `bridge/peers/<nama>.pub` dan `grants/<nama>.lua` secara atomik (`0600`); jika `allow` kosong, tulis pin saja tanpa OS auth (default-deny).
- [x] `termctl peer add <nama> <x25519:key> [--replace]`: shortcut 1 baris untuk pin public key saja (default-deny, tanpa OS auth).
- [x] `termctl peer revoke <nama>`: hapus `grants/<nama>.lua` + putus koneksi client aktif milik `<nama>` secara instan tanpa OS auth; **pertahankan** pin `bridge/peers/<nama>.pub`.
- [x] `termctl peer rm <nama>`: hapus pin `bridge/peers/<nama>.pub` + hapus `grants/<nama>.lua` + putus bridge aktif lewat `peers/<nama>.ctl` (tanpa OS auth).
- [x] `termctl peer ls [--json]`: gabungkan data pin (`bridge/peers/*.pub`), status bridge aktif (`peers/*.ctl`), dan status grant (`grants/*.lua`: `deny-all` / aktif / expired).

### 3. Integrasi ke `termctl ls --peer` & `termctl status`
- [x] Hubungkan `termctl ls --peer [--json]` dan `termctl ls --all [--json]` ke data `cli_peer.odin`.
- [x] Pastikan `termctl status [--json]` melaporkan jumlah peer bridge yang aktif.

### 4. Test & Verifikasi
- [x] Tambah unit test untuk seluruh 5 verb `termctl peer` (termasuk `peer add <file.lua>` dengan dan tanpa `allow`, `--replace`, `peer revoke` mempertahankan pin, dan `peer rm` menghapus pin + grant).
- [x] Perbarui test Rust di `bridge/` (`cargo test` / `make test-termbridge`) agar selaras dengan nama `term-bridge` dan pemangkasan verb lama.

## Verifikasi (Definition of Done)
- [x] `make headless && make check && make test-cli && make test-termbridge && make check-headless-symbols` lulus (exit code 0).
- [x] Formal verification lulus (`make formal` / selaraskan model `formal/termbridge/` terhadap penghapusan `pair*` & kontrak baru).
- [x] Test *meaningful* mencakup edge case (`peer add` duplikat tanpa `--replace`, `peer ls` saat bridge mati/hidup/expired, nama peer ilegal `..`/`/`) dan security case (StrictModes `0600` tolak symlink & group-readable, `peer add` tanpa `allow` = default-deny tanpa auth, `peer add` dengan `allow` wajib OS auth, `peer revoke` vs `peer rm` instan tanpa auth).
- [x] Review diff: zero glue code/shim, modul `pair*`/`probe`/verb lama di `bridge/` dihapus (net LOC turun), dan *memory management* bersih.
