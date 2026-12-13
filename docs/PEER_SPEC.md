# `termctl peer` & Internal Helper `term-bridge` Specification

> **Status:** Finalized (2026-12-13).
> **Fokus Fase Saat Ini:** Stabilisasi `core` dan CLI headless (`termctl`, `termd`, `term-bridge`). Lapisan GUI (`Term.app`) belum disentuh pada fase ini.
> **Referensi induk:** [TERMCTL_SPEC.md](TERMCTL_SPEC.md) · [SPEC.md](SPEC.md) · [GRANT_SPEC.md](GRANT_SPEC.md)

---

## 1. Prinsip & Identitas
- **Simetri Total (Model WireGuard)**: Tidak ada konsep "server" vs "client", dan Term tidak mengenal IP, hostname, port, atau address jaringan. Identitas setiap node 100% adalah public key X25519 miliknya; nama peer (mis. `main-server`) hanyalah alias lokal.
- **Transport Di Luar Cakupan Term**: SSH, `docker exec`, `kubectl exec`, `mosh`, serial, jumpbox, atau transport lainnya sepenuhnya berada di luar Term.
- **`term-bridge` sebagai Internal Helper**: `term-bridge` (pengganti nama `termbridge`, ditulis dalam Rust) bukan CLI user-facing dan tidak masuk `$PATH`. Ia diletakkan di `Helpers/` (macOS bundle) atau `libexec/` (Linux/headless), berdampingan dengan `term-core`, `term-holder`, dan `term-history`. Seluruh interaksi user dilakukan lewat `termctl peer`.

## 2. Tanggung Jawab (`term-bridge`)

### Owns
1. **Identitas Node**: mengelola keypair statis X25519 lokal (`$XDG_CONFIG_HOME/term/bridge/identity.key`, `0600` StrictModes) dan pin public key peer (`$XDG_CONFIG_HOME/term/bridge/peers/<nama>.pub`, `0600`).
2. **Verifikator Anti-MITM & Anti-Spoofing**: menjalankan handshake **Noise `XX_25519_ChaChaPoly_SHA256`** (proof-of-possession + AEAD anti-replay) untuk memastikan secara kriptografis bahwa frame benar berasal dari peer terdaftar yang diizinkan, bukan proses atau output sembarangan di PTY.
3. **Symmetric Bidirectional Stream Mux (In-Band OSC Framing)**: menumpangkan frame Noise/mux di atas framing OSC pada PTY ketika dua ujung `term` bertemu (terminal non-Term seperti Ghostty/iTerm diam-diam mengabaikan OSC tanpa mencetak sampah ke UI), lalu mengekspose `$TERM_SESSION_DIR/peers/<nama>.sock` (`0600`).
4. **Default-Deny Enforcement**: setiap stream masuk dari peer `<nama>` diteruskan lewat internal helper `termd bridge-stream <nama>` yang melakukan `NARROW` berdasarkan `grants/<nama>.lua` dengan `remote = true` dan `principal = <nama>` (tanpa grant valid → `contract_nothing()`, seluruh request dijawab `Forbidden`).

### Eksplisit Di Luar Cakupan (Dilarang Tahu)
- Protokol jaringan/transport spesifik (SSH, TCP, TLS, Iroh, Tailscale, Docker, Kubernetes) maupun alamat/hostname peer.
- GUI (`Term.app`, window, tab, pane, group).
- Semantik terminal tingkat tinggi (`OSC 133`, `OSC 7501`, `OSC 8400` mengalir apa adanya di dalam payload sesi).

## 3. CLI Surface (`termctl peer`)

Hanya **5 verb** di permukaan user (seluruh verb lama `pair`, `pair-wait`, `pair-accept`, `unpair`, `link`, `unlink`, `accept`, `adapter test` dihapus):

```text
termctl peer id [--json]                        # cetak public key (x25519:...) & fingerprint node ini
termctl peer add <file.lua> [--replace]         # daftarkan peer dari file Lua `term.define` (+ izin opsional)
termctl peer add <nama> <x25519:key> [--replace]# shortcut 1 baris: pin public key saja (default-deny)
termctl peer revoke <nama>                      # cabut izin & putus koneksi aktif peer; pin key tetap (tanpa OS auth)
termctl peer rm <nama>                          # hapus pin + izin + putus bridge aktif seketika (tanpa OS auth)
termctl peer ls [--json]                        # daftar semua peer: pin, status bridge aktif, & status grant
```
*(Daftar peer juga dapat diakses lewat `termctl ls --peer [--json]`.)*

## 4. File Peer Deklaratif (`term.define`)

Menggunakan format Lua terpadu [`term.define`](TERMCTL_SPEC.md#4-format-lua-terpadu-termdefine--) yang menyatukan identitas target (`peer.key`) dan kontrak izin masuknya (`allow`, opsional):

```lua
-- main-server.lua
return term.define {
  name = "main-server",         -- opsional; default dari nama file ("main-server")
  peer = {
    key = "x25519:AbCdEf...",   -- public key peer (plaintext; integritas dijaga 0600 + OS auth)
  },
  allow = {                     -- opsional; jika dihilangkan = default-deny
    observe = { sessions = "any", expiry = "24h" },
    act     = { sessions = "own", expiry = "24h" },
    spawn   = { max = 4,          expiry = "24h" },
  },
}
```

Aturan evaluasi & penyimpanan:
- **`allow` kosong / tidak ada**: default-deny untuk arah masuk, langsung tersimpan **tanpa OS auth** (cocok untuk sisi mesin yang hanya mengakses peer lain secara satu arah).
- **`allow` ada**: `termctl` mengevaluasi kontrak Lua di sandbox murni (tanpa menjalankan `main` bila ada), menghitung `expires_at` dari `expiry`, meminta **OS auth** (Touch ID / password OS), lalu menulis pin (`bridge/peers/<nama>.pub`) dan kontrak izin (`grants/<nama>.lua`) secara atomik (`0600`).
- **Private key (`identity.key`)** tidak pernah dimasukkan ke file `.lua`.
- **Pemisahan internal**: `term-bridge` (Rust) tidak perlu memuat Lua interpreter; ia cukup membaca file pin `0600`, sedangkan `termd bridge-stream <nama>` mengevaluasi `grants/<nama>.lua`.

## 5. Mekanisme Auto-Bridge (Authenticated In-Band OSC)

Tidak ada langkah `link` atau `unlink` manual. Bridge hidup dan mati mengikuti transport PTY yang sudah dipakai user (mis. `ssh main-server -t termctl <id> attach`, atau di background lewat `termctl new -- ssh main-server` dan dimatikan dengan `termctl <id> kill`):

1. **Deteksi Otomatis via OSC**: Saat dua ujung `term` bertemu di sebuah PTY, keduanya bertukar pengumuman/handshake dalam pembungkus OSC. Jika salah satu ujung bukan Term (mis. Ghostty/iTerm langsung), terminal tersebut diam-diam mengabaikan OSC tanpa mengotori UI.
2. **Handshake Noise `XX_25519_ChaChaPoly_SHA256`**: Jika key peer cocok dengan pin di `bridge/peers/<nama>.pub`, helper internal `term-bridge` otomatis menyelesaikan mutual handshake Noise `XX`. Key tidak cocok → ditolak (`Key_Mismatch`), nol byte menyentuh `core.sock`.
3. **Framing & Bidirectional Stream Mux**:
   - Payload frame mux (maksimal 65.510 byte; `OPEN`, `DATA`, `CREDIT`, `CLOSE`, `PING`/`PONG`, `GOAWAY`; stream ID ganjil/genap + `stream_id = 0` untuk kontrol) dienkapsulasi dalam chunk OSC base64 yang diautentikasi AEAD.
   - Kedua sisi otomatis membuka socket lokal `$TERM_SESSION_DIR/peers/<nama>.sock` (`0600`) untuk akses transparan dari `termctl --peer <nama>`.
4. **Default-Deny & Monotonic Narrowing**:
   - Setiap stream masuk dari peer `<nama>` dilayani oleh `termd bridge-stream <nama>` dengan `NARROW` berdasarkan `grants/<nama>.lua` (`remote = true`, `principal = <nama>`).
   - Tanpa grant valid atau saat grant kedaluwarsa → seluruh request masuk dibalas `Forbidden`, sementara arah sebaliknya tetap berjalan sesuai grant di sisi peer.
5. **Cleanup Otomatis**:
   - Saat PTY/transport berakhir (SSH keluar, `termctl <id> kill`, `termctl peer rm`, atau keepalive timeout) → `term-bridge` menutup seluruh stream, menghapus `$TERM_SESSION_DIR/peers/<nama>.sock`, dan berhenti bersih.
