# `termctl` — Unified Headless CLI Specification

> **Status:** Finalized (2026-12-13).
> **Fokus Fase Saat Ini:** Stabilisasi `core` dan CLI headless (`termctl`, `termd`, `term-bridge`). Lapisan GUI (`Term.app`) **belum disentuh** pada fase ini dan akan diselaraskan setelah `core`/CLI stabil.
> **Referensi induk:** [SPEC.md](SPEC.md) · **Sub-spesifikasi:** [PEER_SPEC.md](PEER_SPEC.md) · [GRANT_SPEC.md](GRANT_SPEC.md) · [PROGRAM.md](PROGRAM.md)

---

## 1. Peran & Prinsip
- **Satu-satunya CLI di `$PATH`**: seluruh interaksi manusia, skrip, dan otomasi melalui `termctl`.
- **100% Headless & Viewer-Agnostic**: tidak pernah link ke library GUI (`SDL3`, `wgpu`, `freetype`, `harfbuzz`, `Metal`, `Vulkan`). Berfungsi penuh dari terminal mana pun (Ghostty, WezTerm, iTerm2, SSH, Linux, container, CI) tanpa `Term.app`.
- **Internal Helpers**: `termd` (`term-core`, `term-holder`, `term-history`) dan `term-bridge` (Rust) berada di `Helpers/` atau `libexec/`, di-spawn otomatis oleh `termctl` dan tidak masuk `$PATH`.
- **Tanpa Kontrol GUI di `termctl`**: `termctl` tidak mengelola window, tab, atau group; itu tugas CLI `term`, helper Term.app lewat `ctl.sock` (keputusan 2026-12-24). Layout dari dalam shell dilakukan via OSC (seperti `OSC 8400`) yang dipetakan secara opsional oleh `Term.app`.
- **Bersih dari Eksperimen/Harness Khusus**: `studio` dihapus dari permukaan `termctl`; `skill` digabung ke `termctl docs` agar tetap netral sebagai general-purpose terminal.

---

## 2. Global Options & Aturan Target Sesi

```text
termctl [--peer <nama>] [--session-dir <dir>] <command ...>
```

- `--peer <nama>` (atau env `TERM_PEER=<nama>`): mengarahkan seluruh operasi sesi ke `$TERM_SESSION_DIR/peers/<nama>.sock` (tidak pernah auto-spawn core lokal).
- `--session-dir <dir>` (atau env `TERM_SESSION_DIR`): direktori socket core lokal.
- **Pola Operasi Per Sesi (`termctl <id|name|.> <aksi>`)**:
  - Jika argumen pertama bukan salah satu dari 11 *reserved global verbs* (`new`, `ls`, `status`, `whoami`, `peer`, `grant`, `daemon`, `program`, `docs`, `help`, `kill`), maka argumen pertama adalah target sesi `<id|name>` (atau `.` untuk merujuk `$TERM_SESSION_ID` sesi saat ini).
  - 11 *reserved global verbs* di atas dilarang dipakai sebagai `--name` pada `termctl new`.

---

## 3. Permukaan CLI Lengkap & Filter

### 3.1 Global Commands (Top-Level)

```text
termctl new [-a | --attach] [--name <nama>] [-d <dir>] [-s <COLSxROWS>]
            [-e K=V]... [--clean-env] [--contract <file.lua>] [--as <nama>]
            [-- <cmd...>]
```
- Default **detached**: membuat sesi di background, mencetak ID numerik sesi, lalu keluar. Tanpa `-- <cmd>`, menjalankan `$SHELL -l`.
- `-a` / `--attach`: langsung masuk ke TTY interaktif sesi (menggantikan `-it`).
- `--name <nama>`: alias lokal sesi (tidak boleh *reserved verb*).
- `-d <dir>`: working directory awal.
- `-s <COLSxROWS>`: ukuran awal PTY (default `120x36`).
- `-e K=V` (dapat diulang): menimpa environment variabel; `--clean-env` hanya mewarisi user, locale, PATH, dan variabel internal Term.
- `--contract <file.lua>`: mengurung sesi baru secara monotonic (`NARROW`) menggunakan bagian `allow` dari file `term.define{…}` (tanpa mengeksekusi `main`); `--as <nama>` menentukan nama principal (default `name` di file atau basename program).

```text
termctl ls [--peer | --grant | --program | --all] [--json]
```
- **Default (tanpa filter)**: menampilkan daftar sesi aktif pada core lokal (atau pada peer jika `--peer <nama>` global diberikan sebelum `ls`).
- **Filter yang didukung**:
  - `--peer`: daftar peer (pin public key, status auto-bridge aktif, dan ringkasan status grant).
  - `--grant`: daftar kontrak izin aktif (beserta expiry) dan client yang sedang terhubung.
  - `--program`: daftar program Lua `term.define` yang ditemukan (`./.term/programs/` dan `$XDG_CONFIG_HOME/term/programs/`).
  - `--all`: menampilkan ringkasan gabungan sessions, peers, grants, dan programs.
  - `--json`: format output JSON terstruktur (berlaku untuk semua mode filter).

```text
termctl kill --exited
```
- Menghapus semua sesi yang sudah exit dan mencetak ID tiap sesi yang dihapus (satu per baris). Sesi yang masih jalan tidak disentuh.
- Bila satu sesi gagal dihapus, alasannya dicetak ke stderr, sesi lain tetap diproses, dan exit code mengikuti kegagalan pertama.
- Tanpa core lokal: tidak ada yang dihapus, exit `0`. Dengan `--peer` tanpa link: exit `2`.
- Satu sesi saja: `termctl <id|name|.> kill`.

```text
termctl status [--json]
```
- Menampilkan ringkasan status daemon lokal (running/tidak, versi, versi wire protocol, path socket, jumlah sesi, jumlah client, jumlah peer bridge aktif). **Tidak pernah auto-spawn daemon.**

```text
termctl whoami
```
- Mencetak ID sesi saat ini dari `$TERM_SESSION_ID`.

```text
termctl docs [topik]
termctl docs install | uninstall | status
termctl help [verb]
```
- `termctl docs`: mencetak dokumentasi referensi tersemat (*offline built-in docs*) dalam format teks/markdown bersih.
- `termctl docs <topik>`: topik terfokus — `session`, `peer`, `grant`, `daemon`, `program`, `define`, `osc`.
- `termctl docs install | uninstall | status`: memasang, mencabut, atau mengecek status panduan/skill Term pada direktori AI agent harness yang terdeteksi.
- `termctl help [verb]`: ringkasan singkat syntax & flag (ekuivalen `--help`).

---

### 3.2 Operasi Per Sesi (`termctl <id|name|.> <aksi>`)

```text
termctl <target> attach
    # Masuk ke TTY interaktif sesi dari terminal mana pun (detach: Enter lalu ~.).

termctl <target> read [--last] [-n <lines>] [--block last|<n>|id:<k>] [--since <mark>]
                      [--tail] [-t <timeout>] [--output text|json]
    # Membaca layar real-time atau block history (OSC 133) secara non-destructive.
    # Filter: --last (block terakhir), -n <lines> (jumlah baris), --tail (stream),
    #         --block last --since <mark> (block yang selesai setelah mark itu),
    #         --output text|json, -t <detik>.

termctl <target> wait [--while running|blocked|idle|prompt]
                      [--until prompt|running|blocked|idle|finish|exit|idle:<dur>|text:<regex>]
                      [--since <mark>] [-t <timeout>] [--json]
    # Menunggu sampai sesi keluar dari state (--while) atau kondisi terpenuhi (--until).
    # --since <mark>: state dari sebelum input itu tidak dihitung; giliran yang sudah
    # selesai sebelum wait dipanggil tetap terlihat. --while mencetak state yang tercapai.

termctl <target> send <text> [--key <key>...] [--paste] [--mark | --json]
    # Mengirim input teks/tombol secara atomik (first-come; gunakan lease untuk eksklusivitas).
    # Filter/opsi: --key <key> (dapat diulang), --paste (bracketed paste),
    #              --mark (cetak mark input ini untuk wait/read --since).

termctl <target> mouse click|scroll <col> <row> [--button left|middle|right] [--up|--down]
    # Mengirim event mouse ter-encode ke sesi.

termctl <target> snapshot [--history <N>] [--json]
    # Mengambil state terstruktur layar, mode terminal, dan metadata sesi.
    # Filter: --history <N> (sertakan N baris scrollback), --json.

termctl <target> lease [--pass] [--json]
    # Mengambil kendali eksklusif input sesi (menolak pengirim lain dengan Busy sampai dilepas).
    # Opsi: --pass (lepaskan jika manusia mengetik), --json.

termctl <target> cancel [-t <sec>]
    # Mengirim SIGINT lalu menunggu prompt kembali (timeout opsional -t).

termctl <target> signal <SIG>
    # Mengirim sinyal POSIX ke proses sesi (mis. TERM, INT, HUP, KILL).

termctl <target> resize <COLSxROWS>
    # Mengubah dimensi PTY sesi.

termctl <target> kill
    # Menghentikan sesi secara bersih.
```

---

### 3.3 Domain Subcommands (Top-Level)

- **Peer & Auto-Bridge** — lihat detail lengkap di **[PEER_SPEC.md](PEER_SPEC.md)**:
  ```text
  termctl peer id [--json]
  termctl peer add <file.lua> [--replace]
  termctl peer add <nama> <x25519:key> [--replace]
  termctl peer revoke <nama>
  termctl peer rm <nama>
  termctl peer ls [--json]
  ```
- **Authorization & Audit** — lihat detail lengkap di **[GRANT_SPEC.md](GRANT_SPEC.md)**:
  ```text
  termctl grant ls [--json]
  termctl grant allow <file.lua> [--replace]
  termctl grant revoke <client-id>
  termctl grant check [--json] [file.lua...]
  termctl grant log [--client <id|nama>] [-n <N>] [--json]
  ```
- **Daemon Lifecycle (Owner-Only)**:
  ```text
  termctl daemon stop --all          # hentikan core dan seluruh sesi pada session-dir ini
  termctl daemon kick <client-id>    # putus paksa 1 koneksi client (termasuk client lokal/owner)
  ```
- **Lua Effect Programs** — lihat detail Effect runtime di **[PROGRAM.md](PROGRAM.md)**:
  ```text
  termctl program ls [--json]
  termctl program run <file.lua|nama> [args...]
  termctl program check <file.lua|nama>
  ```

---

## 4. Format Lua Terpadu (`term.define { ... }`)

Seluruh file Lua di Term (`peer`, `grant`, `contract`, dan `program`) disatukan dalam **1 format manifest deklaratif + Effect runtime** melalui konstruktor **`term.define { ... }`**:

```lua
return term.define {
  name        = "worker",              -- opsional; default dari nama file
  description = "Build worker terbatas",

  -- Deskripsi statis: identitas peer (opsional)
  peer = {
    key = "x25519:AbCdEf...",
  },

  -- Deskripsi statis: kontrak izin (opsional; tanpa ini = default-deny untuk peer/grant)
  allow = {
    spawn   = { max = 4,          expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
    act     = { sessions = "own", expiry = "8h" },
  },

  -- Deskripsi statis + efek runtime: program otomasi (opsional)
  args = {
    { "target", "make target", default = "test" },
  },
  main = function(p, args)
    -- dijalankan oleh native Effect executor (`termctl program run`)
  end,
}
```

### Aturan Evaluasi Per Subcommand
Setiap subcommand hanya membaca bagian yang relevan di sandbox Lua yang sama. **Fungsi `main` tidak pernah dipanggil** selain oleh `termctl program run`:

| Subcommand | Field yang dibaca | Field yang diabaikan | OS Auth |
|---|---|---|---|
| `termctl peer add <file.lua>` | `name`, `peer.key`, `allow` *(opsional)* | `args`, `main` | Wajib hanya jika `allow` hadir |
| `termctl grant allow <file.lua>` | `name`, `allow` | `peer`, `args`, `main` | **Wajib** |
| `termctl new --contract <file.lua>` | `name` *(default `--as`)*, `allow` | `peer`, `args`, `main` | Tidak |
| `termctl program run <file.lua>` | `name`, `args`, `main` *(+ otomatis terkurung oleh `allow` jika hadir)* | `peer` | Tidak |
| `termctl program check` / `grant check` | Validasi sintaks & tipe seluruh field yang hadir | Tidak menjalankan `main` | Tidak |

---

## 5. Exit Codes Standar
- `0` — sukses
- `1` — error umum / operasi gagal
- `2` — argumen salah, nama sesi *reserved*, atau `core.sock` / peer socket tidak tersedia
- `3` — timeout (`-t`)
- `4` — sesi berakhir sebelum operasi selesai
- `5` — ditolak (`Forbidden`, `Busy` / sedang di-`lease`, OS auth gagal, atau mode input tidak didukung)
