# Term Architecture & Binary Contract Specification

> **Status:** Target architectural specification (pegangan desain & migrasi).
> **Cakupan:** Pembagian kontrak 4 binary utama — `termd`, `termctl`, `termbridge`, dan `term` — beserta batas keamanan, protokol penghubung, dan rencana migrasi dari implementasi saat ini.

---

## 1. Visi & Prinsip Dasar

**Term** bukan sekadar GUI terminal emulator, melainkan **Distributed Headless Session Engine** yang simetris di semua mesin (lokal maupun remote), dengan GUI viewer (`Term.app`) sebagai lapisan opsional di atasnya.

### Invarian Arsitektur Global
1. **Simetri Node**: Setiap mesin (laptop, VPS, container, CI runner) menjalankan Session Engine yang identik (`termd` + `termctl` + `termbridge`). Tidak ada "server edition" vs "client edition".
2. **Pemisahan Tanggung Jawab Keras (4 Binary, 0 Tumpang Tindih)**:
   - **`termd`** — Owner & Policy Plane (+ proses daemon background `term-core`, `term-holder`, `term-history`).
   - **`termctl`** — Pure Session Client (100% `core.sock`, 100% headless).
   - **`termbridge`** — Identity, Anti-MITM Verifier & Symmetric Peer Link (lintas mesin + Public Adapter API).
   - **`term`** — Pure Local GUI Viewer (`Term.app` + `ctl.sock`, 100% lokal & opsional).
3. **Headless-First**: `termd`, `termctl`, dan `termbridge` wajib dapat di-build dan dijalankan tanpa dependency GUI (`SDL3`, `wgpu`, `freetype`, `harfbuzz`, `Metal`, `Vulkan`).
4. **Default-Deny & Monotonic Narrowing**: Koneksi peer yang tersambung tidak otomatis memiliki akses. Setiap arah koneksi tunduk pada kontrak grant milik masing-masing mesin, dan izin yang sudah dipersempit (`NARROW`) tidak pernah bisa diperluas lagi.
5. **Local-Only GUI Control**: `ctl.sock` (kontrol window/tab/pane/group milik `Term.app`) bersifat *strictly local* dan tidak pernah diekspos ke jaringan atau peer remote.

### Diagram Arsitektur Menyeluruh

```text
[NODE A: Laptop]                                           [NODE B: Server]
┌──────────────────┐                                       ┌──────────────────┐
│ term (Term.app)  │ (opsional, lokal)                     │ (tanpa GUI)      │
│   └─ ctl.sock    │                                       └──────────────────┘
└────────┬─────────┘
         │  core.sock / peers/<B>.sock
         ▼                                                                  ▼
┌──────────────────┐                                       ┌──────────────────┐
│ termctl          │                                       │ termctl          │
└────────┬─────────┘                                       └────────┬─────────┘
         │                                                          │
         ▼                                                          ▼
┌──────────────────┐  peers/B.sock         peers/A.sock    ┌──────────────────┐
│ core.sock        │◄───┐                         ┌───────►│ core.sock        │
│ (termd / core)   │    │                         │        │ (termd / core)   │
│  └─ term-holder  │    │                         │        │  └─ term-holder  │
│  └─ term-history │    │                         │        │  └─ term-history │
└──────────────────┘    │                         │        └──────────────────┘
                        ▼                         ▼
                  ┌───────────┐   1 stdio pipe  ┌───────────┐
                  │termbridge │◄══(adapter)════►│termbridge │
                  └───────────┘                 └───────────┘
                   • identity                    • identity
                   • anti-MITM                   • anti-MITM
                   • enforce grant A             • enforce grant B
                   • bidir stream mux            • bidir stream mux
```

---

## 2. Kontrak `termd` — Owner & Policy Plane

### 2.1 Tanggung Jawab (Owns)
- **Lifecycle Session Engine lokal**: mengelola dan memantau proses tier background (`term-core`, `term-holder`, `term-history`) dan endpoint `$TERM_SESSION_DIR/core.sock`.
- **Policy & Authorization Owner**:
  - Menyimpan dan mengevaluasi file kontrak grant milik owner (`$XDG_CONFIG_HOME/term/grants/<nama>.lua`, dir `0700`, file `0600`).
  - Meminta **OS authentication** (Touch ID / password OS) untuk setiap operasi yang *memperluas* atau *membuat* izin baru.
  - Menyediakan audit log keputusan grant dan mekanisme darurat untuk mencabut izin / memutus client aktif (`revoke`, `kick`).
- **Session State & PTY Engine** (di proses `term-core` / `term-holder` / `term-history`):
  - Kepemilikan PTY dan child process agar sesi tetap hidup walau viewer ditutup.
  - VT state machine, ring grid, `state_sync` delta, `OSC 133` structured command blocks, `OSC 7501` semantic program status, input encoder (Kitty keyboard, mouse routing, bracketed paste), dan `lease` eksklusif.
  - Penegakan `NARROW` grant per-koneksi dan sesi terkurung per POSIX session (`CREATE` dengan kontrak; monotonic narrowing).

### 2.2 Eksplisit Di Luar Cakupan (Dilarang Tahu)
- Jaringan, SSH, adapter transport, atau NAT traversal.
- Kriptografi identitas peer / pairing key (itu milik `termbridge`).
- GUI, window, tab, pane, group, atau `ctl.sock`.
- Task broker / message queue antar-worker (`tell` / `queue` dihapus dari core).

### 2.3 CLI Surface
```text
termd status [--json]
termd stop --all
termd kick <client-id>
termd grant ls [--json]
termd grant allow <nama> [--class <k>...] [--for <dur> | --always] [--replace]
                         [--session <id>... | --unlink-session <id>...]
termd grant check [--json] [file.lua...]
termd grant remove <nama>
termd grant revoke <client-id>
termd grant log [--json] [-n <N>]
termd bridge-stream <nama>            # dijalankan termbridge: satu stream masuk peer <nama> di stdin/stdout
```

### 2.4 Invarian Keamanan & Lifecycle
- **Owner-only**: Hanya proses dengan UID sama dengan pemilik `core.sock` yang dapat menjalankan `termd`.
- **Asimetri Auth**: Memperluas/membuat izin (`grant allow`, `--session`) **wajib** OS auth. Mempersempit/mencabut izin (`grant remove`, `grant revoke`, `--unlink-session`, `kick`) **tidak butuh** OS auth agar owner selalu bisa memutus akses secara instan.
- **Re-check on every use**: Perubahan/kadaluarsa grant langsung menghentikan stream/attach yang tidak lagi tercakup.
- **Zero auto-spawn pada `status`**: `termd status` tidak pernah menyalakan daemon baru.
- **Grant classes** (mengikuti wire protocol `NARROW`): `spawn`, `observe`, `act`, `kill`, `shape` *(kelas `message` dihapus seiring penghapusan `tell`/`queue`)*.

---

## 3. Kontrak `termctl` — Pure Session Client

### 3.1 Tanggung Jawab (Owns)
`termctl` adalah klien CLI tunggal yang **100% berbicara ke satu `core.sock`** (default `$TERM_SESSION_DIR/core.sock`, atau socket peer `$TERM_SESSION_DIR/peers/<nama>.sock` saat `--peer <nama>` / `TERM_PEER=<nama>` disetel).

- **Session Lifecycle**: membuat, mendaftar, menghentikan, mengubah ukuran, dan mengirim sinyal ke sesi.
- **Interactive TTY (Docker-style)**: masuk langsung ke TTY sesi dari terminal mana pun tanpa memerlukan `Term.app` (`attach`, `new -it`).
- **Semantic I/O & Automation**:
  - `send` & `mouse`: mengirim input ter-encode secara atomik (first-come; bila butuh eksklusivitas gunakan `lease`).
  - `read`: membaca layar **real-time** (`--tail`, `--until`) dan **block history** (`--last`, `-n`, `OSC 133`) secara *non-destructive*.
  - `snapshot`: mengambil state terstruktur layar + mode + metadata.
  - `lease`: mengambil kendali eksklusif input sesi (menahan input lain dengan `Busy` sampai dilepas atau diambil alih manusia).
- **Term Programs & Tooling**: menjalankan dan memvalidasi program Lua effect (`run`, `check`, `program`, `skill`).

### 3.2 Eksplisit Di Luar Cakupan (Dilarang Tahu)
- Kontrol GUI (`view`, `group`, `tab`, `pane` dipindah ke `term`).
- Remote transport, SSH, pairing, atau adapter (dipindah ke `termbridge`). `termctl guest` dihapus di link 0.22.0: sesi terkurung (`termctl new --contract`) menggantikan bentuk lokalnya, `termbridge accept` bentuk SSH-nya.
- Task broker / internal message queue (`tell`, `queue`, `next`, `answer` dihapus). `cancel` bukan bagian antrean: ia mengirim SIGINT lalu menunggu prompt, dan tetap ada.
- Tidak boleh mengimpor atau link ke library GUI (`SDL3`, `wgpu`, `freetype`, `harfbuzz`).

### 3.3 CLI Surface
Global options (berlaku sebelum verb):
```text
termctl [--peer <nama>] [--session-dir <dir>] <verb> ...
```

Verbs:
```text
# Lifecycle & Interactive TTY
termctl new [-it] [--name <nama>] [-d <cwd>] [-e K=V]... [--contract c.lua] [--allow spec]... [--as <nama>] -- <cmd...>
termctl attach <id|name>              # masuk TTY langsung (detach: Enter lalu ~.)
termctl ls [--json]
termctl kill <id|name>
termctl signal <id|name> <SIG>
termctl cancel <id|name> [-t <sec>]       # SIGINT, lalu tunggu prompt
termctl resize <id|name> <COLSxROWS>
termctl whoami

# Semantic I/O (Non-destructive Read + Atomic/Leased Input)
termctl read [id|name] [--last] [-n <lines>] [--tail] [--output text|json]
                       [--until prompt|running|blocked|idle|finish|exit|idle:<dur>|text:<regex>]
                       [-t <timeout>]
termctl send [id|name] <text> [--key <key>...] [--paste]
termctl mouse [id|name] click|scroll <col> <row> [--button left|middle|right] [--up|--down]
termctl snapshot [id|name] [--history <N>] [--json]
termctl lease [id|name] [--pass] [--json]

# Programs & Agent Guide
termctl run <program> [args...]
termctl check <program>
termctl program ls [--json]
termctl skill show | setup
```

### 3.4 Invarian & Exit Codes
- **Location transparency**: `termctl` tidak mengetahui dan tidak membedakan apakah socket yang ia ajak bicara adalah `core.sock` lokal atau proxy socket milik peer dari `termbridge`.
- **Non-destructive `read`**: `read` tidak pernah mengubah state sesi, mengonsumsi data, atau memfokuskan window.
- **Atomic `send` + First-Come**: Setiap panggilan `send` ditulis utuh; tidak ada antrean implisit yang menahan pesan. Jika butuh mencegah tabrakan antar-pengirim, pemanggil wajib menggunakan `lease`.
- **Standar Exit Codes**:
  - `0` — sukses
  - `1` — error umum / operasi gagal
  - `2` — argumen salah atau `core.sock` / peer socket tidak tersedia
  - `3` — timeout (`--until`, `-t`)
  - `4` — sesi berakhir sebelum operasi selesai
  - `5` — ditolak (`Forbidden`, `Busy` / sedang di-`lease`, atau mode input tidak didukung)

---

## 4. Kontrak `termbridge` — Identity, Anti-MITM Verifier & Symmetric Peer Link

> **Status (2026-12-12):** keputusan di spec doc "Term core Spec v0", tab *termbridge riset*, menggantikan bagian di bawah: termbridge ditulis dalam Rust; identitas node X25519 (bukan Ed25519, §4.1); handshake Noise `XX_25519_ChaChaPoly_SHA256` lewat snow dan pairing Matrix `m.sas.v1` dengan kode `decimal` (bukan handshake custom dan SAS 6 digit, §4.4–4.5); payload frame mux paling besar 65.510 byte (bukan 1 MiB, §4.6); policy tiap stream masuk di `termd bridge-stream <nama>`. Teks §4 ditulis ulang di slice R10.

### 4.1 Tanggung Jawab (Owns)
`termbridge` adalah **satu-satunya binary yang menangani komunikasi lintas mesin**, dengan 3 peran inti:
1. **Pemberi Identitas Node**: mengelola keypair statis Ed25519 milik mesin lokal (`$XDG_CONFIG_HOME/term/bridge/identity.key`, chmod `0600`) dan daftar public key peer yang di-pin (`$XDG_CONFIG_HOME/term/bridge/peers/<nama>.pub`, chmod `0600`).
2. **Verifikator (Anti-MITM & Grant Enforcer)**:
   - Melakukan mutual cryptographic handshake di atas byte-pipe untuk membuktikan kedua ujung adalah peer asli (menolak `Key_Mismatch` jika kunci berubah).
   - Bertindak sebagai proxy sisi masuk menuju `core.sock` lokal: setiap stream yang dibuka oleh peer `<nama>` otomatis di-`NARROW` oleh `termbridge` menggunakan kontrak grant milik `termd` (`grants/<nama>.lua`) dengan `remote = true` dan `principal = <nama>`.
3. **Symmetric Bidirectional Stream Mux & Public Adapter Runner**:
   - Menghapus dikotomi kaku "Client vs Host": setelah transport dibuka dan mutual auth selesai, **kedua sisi setara (symmetric peers)**.
   - Mem-multiplex banyak stream `core.sock` dua arah sekaligus di atas **1 raw stdio pipe**.
   - Mengekspose socket lokal `$TERM_SESSION_DIR/peers/<nama>.sock` sehingga `termctl --peer <nama>` dan `term attach --peer <nama>` dapat mengakses peer secara transparan.

### 4.2 Eksplisit Di Luar Cakupan (Dilarang Tahu)
- Semantik terminal (VT parser, grid, `OSC 133`, `OSC 7501`, PTY).
- Protokol jaringan spesifik (SSH, TCP, TLS, Iroh, Tailscale, Docker, Kubernetes) — seluruh urusan pengantaran byte diserahkan ke adapter.
- GUI (`ctl.sock`, tab, pane, group — `guest --layout` tidak ada di `termbridge`).

### 4.3 CLI Surface
```text
# Identitas & Manajemen Peer
termbridge id                                        # tampilkan public key & fingerprint node ini
termbridge peer add <nama> <pubkey>                  # non-interactive / offline key pinning
termbridge peer ls [--json]
termbridge peer rm <nama>

# Interactive Anti-MITM Pairing (6-digit SAS)
termbridge pair <nama> -- <adapter cmd...>           # inisiator pairing
termbridge pair-accept <nama>                        # penerima pairing (via stdin/stdout)
termbridge unpair <nama>

# Koneksi Symmetric Peer Link
termbridge link <nama> -- <adapter cmd...>           # buka link ke peer via stdio pipe
termbridge accept [--peer <nama>]                    # terima link via stdin/stdout (mis. di authorized_keys)
termbridge ls [--json]                               # daftar link aktif & status
termbridge status [<nama>] [--json]
termbridge unlink <nama>

# Verifikasi Adapter Pihak Ketiga
termbridge adapter test -- <adapter cmd...>
```

### 4.4 Mekanisme Pairing (Anti-MITM)

#### Jalur A — Interactive Pairing (6-Digit SAS Code)
Digunakan saat pairing dilakukan secara live melewati transport yang belum sepenuhnya dipercaya:
1. **Handshake**: Kedua peer bertukar static Ed25519 public key (`PK_A`, `PK_B`), ephemeral X25519 public key (`EK_A`, `EK_B`), dan nonce 32-byte, lalu menandatangani transcript handshake menggunakan static Ed25519 private key masing-masing.
2. **Derivasi SAS**: Kedua sisi menghitung `shared_secret = X25519(ek_self, EK_remote)` dan menurunkan 6 digit kode:
   ```text
   SAS = Truncate6Digits(HKDF-SHA256("termbridge-pair-v1", shared_secret, sort(PK_A, PK_B)))
   ```
   Bila ada MITM di tengah yang mengganti salah satu kunci, `shared_secret` dan `sort(PK_A, PK_B)` berbeda sehingga kode 6 digit di layar A dan B tidak mungkin sama.
3. **Konfirmasi Out-of-Band**: Kedua pihak mencocokkan kode 6 digit dan mengonfirmasi `y` (+ OS auth opsional).
4. **Pinning**: Kedua sisi menulis `peers/<nama>.pub` secara atomik (mode `0600`). Jika kunci untuk `<nama>` sudah ada dan berbeda, ditolak kecuali dengan `--replace`.

#### Jalur B — Offline / Headless Pinning
Untuk server headless, container, CI, atau provisioning otomatis (Ansible/Terraform):
- Cukup tukar output `termbridge id` melalui kanal aman lalu jalankan `termbridge peer add <nama> <pubkey>` di masing-masing node. Tidak memerlukan interaksi terminal bersamaan.

### 4.5 Handshake Per-Koneksi & Default-Deny
Setiap kali `termbridge link` terhubung ke `termbridge accept`:
1. **Preamble**: 1 baris versi protokol bridge (`termbridge 1\n`) untuk sanity check pipe.
2. **Mutual Challenge-Response**: Kedua sisi bertukar ephemeral nonce + static `PK` + Ed25519 signature atas transcript.
3. **Verifikasi Pin**: Masing-masing mencocokkan `PK_remote` terhadap `peers/<nama>.pub`.
   - Tidak ditemukan atau berbeda → **langsung tutup pipe (`Key_Mismatch`)**; nol byte masuk ke `core.sock`.
4. **Symmetric Session Activation**:
   - Masing-masing membuka socket lokal `$TERM_SESSION_DIR/peers/<nama>.sock` (chmod `0600`).
   - Setiap stream masuk dari peer ke node ini diteruskan ke `core.sock` lokal **setelah** di-`NARROW` sesuai `grants/<nama>.lua` dengan `remote = true` dan `principal = <nama>`.
   - **Default-Deny**: Jika node ini **tidak memiliki** `grants/<nama>.lua`, seluruh stream masuk dari peer ditolak dengan `Forbidden` — sementara arah sebaliknya (node ini mengakses peer) tetap berjalan sesuai grant di sisi peer.

### 4.6 Bidirectional Stream Multiplexer (Di Atas 1 Stdio Pipe)
Agar banyak panggilan `termctl` dan `Term.app` dari **kedua arah** bisa berbagi 1 koneksi tunggal (menggantikan kebutuhan `ControlMaster` dan menembus NAT untuk arah balik `server → laptop`):
- **Penomoran Stream ID (`u32`)**:
  - Dialer (`termbridge link`) membuka stream dengan ID **ganjil** (`1, 3, 5, ...`).
  - Acceptor (`termbridge accept`) membuka stream dengan ID **genap** (`2, 4, 6, ...`).
  - ID `0` dicadangkan untuk kontrol bridge (`PING` / `PONG` keepalive, `GOAWAY`).
- **Frame Mux Minimal** (`[kind u8][stream_id u32][length u32][payload]`, little-endian, max payload 1 MiB):
  - `0x01 OPEN` — membuka 1 stream baru (setara 1 koneksi ke `core.sock` di sisi penerima).
  - `0x02 DATA` — membawa potongan byte session link (`0.16.0`) milik `stream_id`.
  - `0x03 CREDIT` — flow control berbasis window per-stream agar 1 stream besar tidak memblokir stream lain (*head-of-line mitigation*).
  - `0x04 CLOSE` — menutup stream secara bersih (payload opsional: kode alasan).
  - `0x05 PING` / `0x06 PONG` — keepalive di `stream_id = 0` (interval 20 detik, timeout 60 detik).
  - `0x07 GOAWAY` — penutupan bridge secara teratur.

### 4.7 Public Adapter API Contract (Pure Stdio Pipe)
Agar pihak ketiga dapat menulis adapter untuk transport apa pun dalam 1–20 baris kode **tanpa mengetahui wire protocol `0.16.0` atau Unix socket**:
- **Kontrak Eksekusi**: `termbridge` menjalankan command adapter (mis. `term-adapter-<scheme> <target>` atau command bebas setelah `--`) dengan:
  - `stdin` = pipe dari `termbridge` (byte keluar menuju peer)
  - `stdout` = pipe ke `termbridge` (byte masuk dari peer — **harus 100% bersih** dari log/banner!)
  - `stderr` = diteruskan ke stderr/log `termbridge` (untuk pesan error, prompt password, atau diagnostik).
- **Contoh Adapter 1 Baris**:
  - SSH: `ssh -T -o BatchMode=yes server termbridge accept --peer laptop`
  - Docker: `docker exec -i my-container termbridge accept --peer host`
  - Kubernetes: `kubectl exec -i my-pod -- termbridge accept --peer host`
  - Tailscale / Iroh / WebSocket: proses apa pun yang menyambungkan stream jaringannya ke `stdin`/`stdout`.
- **Lifecycle & Cleanup**:
  - Bila pipe EOF atau adapter exit → `termbridge` menutup semua stream, menghapus `$TERM_SESSION_DIR/peers/<nama>.sock`, dan mengakhiri process group adapter (`SIGTERM`, lalu `SIGKILL` setelah 1 detik).
- **Verifikasi**: `termbridge adapter test -- <cmd...>` mengetes kebersihan `stdout`, preamble, `PING`/`PONG`, dan clean shutdown.

---

## 5. Kontrak `term` — Pure Local GUI Viewer (`Term.app`)

### 5.1 Tanggung Jawab (Owns)
- **GPU Terminal Viewer**: rendering Metal/wgpu (`packages/composer`, `packages/ui`, serta pengembangan `packages/gui` & `packages/keymap` ke depan).
- **Window & Layout Management (100% Lokal)**: window, tab, pane, split, group, search overlay, command center — dikendalikan secara lokal lewat `ctl.sock`.
- **Viewer Multi-Source**: dapat membuka tab/pane yang terhubung ke `core.sock` lokal **maupun** `$TERM_SESSION_DIR/peers/<nama>.sock` dari `termbridge`.

### 5.2 Eksplisit Di Luar Cakupan (Dilarang Tahu)
- Menjalankan adapter jaringan (`term client connect`), bridging pipe (`term transport stdio`), atau remote guest layout (`guest --layout`).
- Mengekspos `ctl.sock` ke luar mesin lokal.

### 5.3 CLI Surface
```text
term                                  # buka / fokus Term.app
term show                             # tampilkan window yang tersembunyi
term quit                             # tutup Term.app (sesi di term-core tetap hidup)
term attach <id|name> [--peer <nama>] # buka sesi lokal/peer di tab Term.app

# Kontrol Layout Lokal (pindahan dari termctl, bicara ke ctl.sock lokal)
term view ls [--tree] [--json]
term group new|ls|rename|close ...
term tab new|close|rename|move ...
term pane split|close|swap ...
```

### 5.4 Invarian
- **Sepenuhnya Opsional**: Seluruh stack `termd` + `termctl` + `termbridge` wajib tetap berfungsi penuh tanpa `Term.app` terpasang.
- **Strictly Local `ctl.sock`**: `ctl.sock` hanya menerima koneksi UID lokal dan tidak pernah dijembatani lewat `termbridge`.
- **UI Architecture Rules**: Tetap mengikuti batas package (`src/app/term/` tidak mengimpor `draw_list` langsung, hit-testing lewat `ui_scene_hit_test`, widget baru di `packages/ui/components/` atau `packages/gui/`).

---

## 6. Peta Migrasi dari Codebase Saat Ini

Tabel berikut memetakan posisi kode saat ini terhadap kontrak target di atas:

| Komponen Saat Ini (Observed) | Lokasi Sekarang | Status di Kontrak Baru |
|---|---|---|
| `termctl view`, `group`, `tab`, `pane` | `src/app/term/cli_agent.odin`, `cli_agent_view.odin`, `cli_agent_pane.odin` | **Pindah ke `term`** (`ctl.sock` lokal) |
| `termctl guest <g>` (SSH) | `src/app/cli/cli_guest_bridge.odin` | **Digantikan oleh `termbridge accept`**; dihapus di link 0.22.0 (`term client attach/connect ssh:` tidak lagi tersambung sampai `term attach --peer`) |
| `termctl guest -- <cmd>` (lokal) dan `GUEST_START` | `src/app/cli/cli_guest.odin`, `cli_guest_exec.odin`, `src/features/session_core/core_guest.odin` | **Digantikan oleh sesi terkurung** (`termctl new --contract/--allow/--as`, `CREATE` 0.21.0); dihapus di link 0.22.0 (formal/session/Confine.tla) |
| `termctl guest <g> --layout` & `control_ops_guest.odin` | `src/app/term/cli_guest_layout.odin`, `control_ops_guest.odin` | **Dihapus** (`ctl.sock` strictly local) |
| `term transport stdio`, `term.transport` (Lua) dan ops `p:adapter`/`p:admit`/`p:refuse` | `src/app/cli/cli_transport.odin`, `src/features/program/` | **Digantikan oleh `termbridge accept` / `link`**; dihapus di R10a (`termd bridge-stream` memakai `cli_link_bridge.odin`) |
| `term client connect <scheme>:<target>` | `src/app/term/cli_client_remote.odin` | **Digantikan oleh `termbridge link` + `termctl --peer`** |
| `term client attach <id> --tty` | `src/app/term/cli_client.odin` | **Pindah ke `termctl attach <id>`** (+ `termctl new -it`); selesai di `c4375c1` |
| `term client attach <id>` (GUI) | `src/app/term/cli_client.odin` | **Menjadi `term attach <id> [--peer <nama>]`**; selesai di `c4375c1` |
| `termd grant pair` / `unpair`, PAIR_* 125–128, OSC 8401 (`src/features/e2e`) | `src/app/cli/cli_grant_pair*.odin`, `src/features/session_core/core_pair.odin` | **Pindah ke `termbridge pair` / `unpair`**; dihapus di R10c, wire 0.20.0 (kind 125–128 masuk `RETIRED_KINDS`) |
| `termctl tell`, `queue`, `next`, `answer` | `src/features/session_core/`, `docs/PROTOCOL.md` (Queue) | **Dihapus dari core** (diganti atomic `send` + `lease` + `read`); selesai di `017d21a` |
| Build target tunggal (`Makefile`) link SDL3/wgpu | `Makefile` (`term`, `termd`, `termctl` symlink ke 1 binary) | **Pecah target build**: `headless` (`termd`, `termctl`, `termbridge`, `term-core`, `term-holder`, `term-history` tanpa SDL3/wgpu) + `gui` (`term` / `Term.app`); selesai di `1b52d51`; `termbridge` (Rust, workspace Cargo `bridge/`) ikut `make headless` sejak slice R1 |
