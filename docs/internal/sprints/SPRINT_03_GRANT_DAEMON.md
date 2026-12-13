# Sprint 03 — Penyatuan `termctl grant`, `termctl status`, & `termctl daemon`

> **Tujuan:** Memindahkan seluruh perintah admin owner dari `termd` ke `termctl` (`status`, `daemon`, `grant`), membersihkan DSL `--class`/`--session`, dan menurunkan `termd` menjadi internal helper (tidak masuk `$PATH`).
> **Spec:** [GRANT_SPEC.md](../GRANT_SPEC.md) · [TERMCTL_SPEC.md §3.3](../TERMCTL_SPEC.md#33-domain-subcommands-top-level)
> **Batas Fase:** Core/CLI saja (tidak menyentuh UI / `Term.app`).
> **Standar Implementasi:** Dilarang *glue code*/shim; sebisa mungkin **kurangi line of code** dengan menghapus `cli_allow.odin`, `cli_grant_session.odin`, dan CLI `termd` lama, tetap jaga keamanan (owner-only, OS auth asymmetry, atomic `0600`) serta *memory management*, dan wajib diuji via **formal verification** + test *meaningful* yang mencakup **edge case** & **security case**.

## Todo List

### 1. `termctl status` & `termctl daemon` (`src/app/cli/cli_termd.odin`)
- [x] Pindahkan `status [--json]` ke top-level `termctl status` (tetap invarian: **tidak pernah auto-spawn daemon**; tampilkan juga jumlah peer bridge aktif).
- [x] Pindahkan `stop --all` dan `kick <client-id>` ke `termctl daemon stop --all` dan `termctl daemon kick <client-id>`.
- [x] Lepaskan ketergantungan `daemon stop --all` terhadap penutupan window GUI (`ctl.sock`); cukup hentikan `term-core` dan semua sesi pada session dir.

### 2. `termctl grant` Sesuai `GRANT_SPEC.md`
- [x] Pindahkan namespace `grant` ke `termctl grant` dengan 5 verb: `ls`, `allow`, `revoke`, `check`, `log`.
- [x] Ubah `termctl grant allow <file.lua> [--replace]` agar hanya menerima file Lua `term.define` (validasi sandbox murni, hitung `expires_at`, wajib OS auth, tulis atomik `0600` ke `$XDG_CONFIG_HOME/term/grants/<nama>.lua`).
- [x] Hapus DSL flag `--class`, `--for`, `--always`, `--session`, dan `--unlink-session` beserta file usang (`cli_allow.odin`, `cli_grant_session.odin`, `cli_grant_session_test.odin`).
- [x] Hapus `grant remove <nama>` (pencabutan akses peer dipindahkan ke `termctl peer revoke` di Sprint 04); pertahankan `termctl grant revoke <client-id>` (tanpa OS auth).
- [x] Tambahkan filter `--client <id|nama>` pada `termctl grant log [--client <id|nama>] [-n <N>] [--json]` (`cli_grant_log.odin`).
- [x] Pastikan `termctl grant check [--json] [file.lua...]` memvalidasi file `term.define` dan melaporkan grant yang kedaluwarsa sebagai failure.

### 3. Turunkan `termd` Menjadi Internal Helper
- [x] Perkecil entrypoint `src/cmd/termd/main.odin` agar hanya melayani peran internal helper (`term-core`, `term-holder`, `term-history`, dan `termd bridge-stream <nama>`).
- [x] Perbarui mekanisme resolusi path helper (`src/features/session_runtime/spawn.odin`) agar `termctl` menemukan `termd` dan tier helpers di `Helpers/` atau `libexec/` (serta fallback development di `bin/`).
- [x] Perbarui `Makefile` (`install`, `link-dev`) dan `scripts/package_linux.sh` agar `termd` tidak lagi di-symlink ke `~/.local/bin/` (hanya `termctl` yang masuk `$PATH`).

### 4. Test & Skrip Gate
- [x] Perbarui unit test grant & owner-only di `src/app/cli/` (termasuk test filter `grant log --client`).
- [x] Perbarui `scripts/check_termd_status.sh` → verifikasi `termctl status` tidak auto-spawn core.
- [x] Perbarui `scripts/check_termd_owner_only.sh` dan `scripts/transport/bridge_stream_test.py`.

## Verifikasi (Definition of Done)
- [x] `make check && make test-cli` lulus (exit code 0).
- [x] `make check-termd-status && make check-bridge-stream && make check-headless-symbols` lulus (exit code 0); `make check-termd-owner-only` diverifikasi via `make linux-check` (butuh root / second UID).
- [x] Formal verification lulus (`make formal` mencakup invarian owner-only, OS auth asymmetry, dan `NARROW` confinement).
- [x] Test *meaningful* mencakup edge case (`grant log --client` tanpa match, grant tepat expired, file `.lua` korup, `termctl status` tanpa core) dan security case (non-owner UID ditolak, auth gagal tidak menulis file, symlink/permission longgar ditolak, `grant revoke` instan tanpa auth).
- [x] Review diff: zero glue code/shim, `cli_allow.odin` & `cli_grant_session.odin` dihapus (net LOC turun), dan *memory management* bersih.
