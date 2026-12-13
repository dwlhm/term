# Sprint 05 — Auto-Bridge via Authenticated In-Band OSC

> **Tujuan:** Menggantikan mekanisme manual `link`/`unlink`/`accept` dengan auto-bridge otomatis saat dua ujung `term` bertemu di sebuah PTY menggunakan framing OSC terautentikasi (Noise `XX_25519_ChaChaPoly_SHA256` + bidirectional stream mux).
> **Spec:** [PEER_SPEC.md §5](../PEER_SPEC.md#5-mekanisme-auto-bridge-authenticated-in-band-osc) · [PROTOCOL.md](../PROTOCOL.md)
> **Batas Fase:** Core/CLI saja (tidak menyentuh UI / `Term.app`).
> **Standar Implementasi:** Dilarang *glue code*/shim; sebisa mungkin **kurangi line of code** dengan menghapus adapter runner manual `link`/`unlink`/`accept`, tetap jaga keamanan (Noise `XX`, AEAD anti-spoofing, bounded reassembly) serta *memory management* (zero-alloc hot path PTY, cleanup tanpa leak FD/proses), dan wajib diuji via **formal verification** + test *meaningful* yang mencakup **edge case** & **security case**.

## Todo List

### 1. Spesifikasi Wire Framing OSC In-Band (`docs/PROTOCOL.md`)
- [x] Tetapkan nomor kode OSC khusus auto-bridge (terpisah dari `OSC 8400` layout, `OSC 133`, `OSC 7501`).
- [x] Definisikan format envelope chunk OSC: header versi, tipe frame (`ANNOUNCE` / `NOISE` / `MUX`), sequence/chunking (maksimal ≤ 4 KiB per OSC agar aman melewati PTY & multiplexer), dan payload base64.
- [x] Dokumentasikan alur *capability announce* & *handshake trigger* agar tidak mengotori `stdin` shell jika sisi lawan bukan Term.

### 2. Framing OSC di `term-bridge` (`bridge/`)
- [x] Implementasikan encoder/decoder framing OSC (chunking ≤ 4 KiB + base64 + reassembly buffer berbatas memori) di atas transport Noise `XX` + stream mux yang sudah ada.
- [x] Pastikan frame OSC yang korup, melebihi batas ukuran, atau gagal verifikasi tag AEAD langsung dibuang tanpa memutus PTY user.
- [x] Tambahkan unit test Rust untuk round-trip framing OSC, chunking payload 65.510 byte, dan penolakan frame spoofed/korup.

### 3. Deteksi & Demux Otomatis di `term-core` / `termctl attach`
- [x] Tambahkan interceptor OSC bridge pada jalur baca PTY di `term-core` (`packages/vt/` & `src/features/session_core/`) dan client TTY (`src/app/cli/cli_attach.odin`).
- [x] Saat `term` mendeteksi OSC announce dengan public key yang cocok di `$XDG_CONFIG_HOME/term/bridge/peers/<nama>.pub`, spawn internal helper `term-bridge` secara otomatis dan salurkan frame OSC dua arah di balik PTY tanpa mengganggu I/O shell normal.
- [x] Pastikan `term-bridge` otomatis membuka `$TERM_SESSION_DIR/peers/<nama>.sock` (`0600`) setelah handshake Noise `XX` lulus, dan setiap stream masuk dilayani oleh `termd bridge-stream <nama>`.
- [x] Implementasikan cleanup otomatis (`peers/<nama>.sock` dihapus, proses `term-bridge` berhenti bersih) saat PTY keluar, sesi di-`kill`, `termctl peer rm`, atau keepalive timeout.

### 4. End-to-End & Security Verification
- [x] Tulis test E2E dua node `term` terhubung lewat PTY (mis. `termctl new -- ...` / mock SSH PTY) → `peers/<nama>.sock` muncul otomatis → `termctl --peer <nama> ls` & `read` berhasil sesuai grant.
- [x] Tulis test anti-spoofing: output `cat` / `printf` berisi OSC palsu di dalam PTY ditolak oleh verifikasi AEAD dan tidak memicu akses ke `core.sock`.
- [x] Tulis test kompatibilitas terminal non-Term: saat ujung lawan adalah terminal biasa (tidak merespons announce), tidak ada sampah biner di layar dan sesi berjalan normal.
- [x] Tulis test default-deny & `termctl peer revoke <nama>`: koneksi masuk langsung dibalas `Forbidden` dan stream aktif terputus seketika.

## Verifikasi (Definition of Done)
- [x] `make check && make test && make test-termbridge && make check-bridge-stream && make check-headless-symbols` lulus (exit code 0).
- [x] Formal verification lulus (`make formal` — termasuk model formal protokol auto-bridge OSC framing, Noise `XX` state machine, anti-replay, dan cleanup lifecycle).
- [x] Test *meaningful* & E2E mencakup edge case (chunking payload maksimum 65.510 byte, potongan OSC terpecah antar read PTY, EOF/timeout mendadak, zero FD/process leak) dan security case (spoofed OSC via `cat`/`printf` ditolak AEAD, `Key_Mismatch`, replay packet ditolak, default-deny, `peer revoke` memutus stream seketika, terminal non-Term mengabaikan OSC).
- [x] Review diff: zero glue code/shim, adapter runner manual `link`/`unlink`/`accept` dihapus (net LOC turun), dan *memory management* hot-path PTY tetap zero-alloc/bounded.
