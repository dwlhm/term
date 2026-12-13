# `termctl grant` — Authorization & Audit Specification

> **Status:** Finalized (2026-12-13).
> **Fokus Fase Saat Ini:** Stabilisasi `core` dan CLI headless (`termctl`, `termd`, `term-bridge`). Lapisan GUI (`Term.app`) belum disentuh pada fase ini.
> **Referensi induk:** [TERMCTL_SPEC.md](TERMCTL_SPEC.md) · [SPEC.md](SPEC.md) · [PEER_SPEC.md](PEER_SPEC.md)

---

## 1. Peran & Batas Tanggung Jawab
- `termctl grant` khusus mengurus **perizinan (authorization contracts), validasi, pencabutan koneksi client aktif, dan audit trail**.
- Pencabutan akses tingkat peer (`peer revoke <nama>` / `peer rm <nama>`) menjadi tanggung jawab [`termctl peer`](PEER_SPEC.md).
- Tidak ada DSL flag `--class`, `--allow`, atau `--session`/`--unlink-session` di CLI — seluruh definisi izin ditulis secara deklaratif dalam file Lua [`term.define`](TERMCTL_SPEC.md#4-format-lua-terpadu-termdefine--) agar terbaca, dapat diaudit, dan divalidasi oleh satu evaluator tunggal.

## 2. CLI Surface (`termctl grant`)

```text
termctl grant ls [--json]                                  # daftar kontrak izin aktif & client terhubung
termctl grant allow <file.lua> [--replace]                 # terapkan/perbarui kontrak izin dari file Lua (OS auth)
termctl grant revoke <client-id>                           # cabut izin koneksi client aktif tertentu (tanpa OS auth)
termctl grant check [--json] [file.lua...]                 # validasi sintaks & expiry kontrak izin
termctl grant log [--client <id|nama>] [-n <N>] [--json]   # audit trail keputusan grant
```
- Daftar grant juga dapat diakses lewat `termctl ls --grant [--json]`.
- **Filter `grant log`**:
  - `--client <id|nama>`: memfilter entri audit berdasarkan client ID atau nama principal.
  - `-n <N>`: membatasi jumlah baris/entri terakhir yang ditampilkan.
  - `--json`: format output JSON terstruktur.

## 3. Model Permission (`allow` di `term.define`)

Seluruh kontrak izin (baik untuk peer remote, sesi lokal terkurung, maupun *self-confining* program) memakai 5 class dan 3 field yang sama:

| Class | Cakupan Operasi | Field |
|---|---|---|
| **`spawn`** | Membuat sesi baru (`new`) | `max` (batas jumlah sesi) · `expiry` |
| **`observe`** | Membaca layar, history, daftar sesi (`ls`, `read`, `snapshot`) | `sessions` · `expiry` |
| **`act`** | Input keyboard/mouse, `lease`, `cancel` (`send`, `mouse`, `lease`, `cancel`) | `sessions` · `expiry` |
| **`shape`** | Mengubah ukuran layar (`resize`) | `sessions` · `expiry` |
| **`kill`** | Menghentikan / kirim sinyal ke sesi (`kill`, `signal`) | `sessions` · `expiry` |

Nilai `sessions`:
- `"any"` — seluruh sesi pada core lokal.
- `"own"` — hanya sesi yang dibuat oleh principal tersebut.
- `{ 5, "build" }` — daftar ID numerik atau nama sesi spesifik.
- `{ own = true, 3, 5 }` — gabungan (*union*): sesi sendiri ditambah sesi spesifik (menggantikan flag CLI `--session` / `--unlink-session`; dapat dilengkapi helper API Lua).
- `{ owned = { 3, 5 } }` — sesi spesifik hanya jika dimiliki oleh principal tersebut.

Nilai `expiry`: durasi (mis. `"30m"`, `"8h"`, `"24h"`, `"7d"`) atau `"never"`. Saat `termctl grant allow <file.lua>` dijalankan, deadline absolut (`expires_at`) dihitung dan disimpan (dihilangkan bila `"never"`).

## 4. Invarian Keamanan
- **Owner-Only**: hanya UID pemilik `core.sock` yang dapat menjalankan operasi `termctl grant`.
- **Asimetri OS Auth**:
  - Memperluas / menerapkan izin (`grant allow`) **wajib OS auth** (Touch ID / password OS).
  - Mempersempit / mencabut izin (`grant revoke`) **tanpa OS auth** agar pemutusan akses selalu instan.
- **Default-Deny & Monotonic Narrowing**: izin yang tidak disebutkan di `allow` otomatis ditolak (`Forbidden`). Izin yang sudah dipersempit lewat `NARROW` pada koneksi tidak pernah dapat diperluas kembali.
- **Zero Side-Effect**: evaluasi `<file.lua>` oleh `grant allow` / `grant check` berjalan di sandbox murni dan tidak pernah mengeksekusi fungsi `main`.
- **Re-check on Every Use**: file grant yang dihapus, rusak, atau melewati `expires_at` langsung menghentikan akses (diperlakukan sebagai `contract_nothing()`).
- **Penyimpanan**: `$XDG_CONFIG_HOME/term/grants/<nama>.lua` (dir `0700`, file `0600`, penulisan atomik).
