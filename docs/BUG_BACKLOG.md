# Bug & Feature Backlog — Term (src/)

> Dokumen handoff untuk AI agent berikutnya.
> Referensi kebenaran: `legacy/` (implementasi lama yang berfungsi sebagai acuan).
> Target build: `make check` (type-check semua), `make test` (unit + harness + e2e), `make term` (release binary).

Status terakhir diperbarui pada hardening v2.1.1. Dokumen ini **hanya berisi item yang masih terbuka**; item yang sudah selesai dipindahkan ke bagian
"Sudah selesai" supaya tidak dikerjakan ulang.

## Baseline (sudah dikerjakan, jangan diulang)

- Font fallback optical calibration (cap-height + baseline) — `src/app/term/font.odin`
- Emoji warna: atlas RGBA8 + pipeline emoji — `src/app/term/emoji_atlas.odin`, `src/core/render/shaders/emoji.wgsl`
- Grapheme clustering UAX #29 (combining marks, ZWJ emoji, VS16, keycap, RI) — `src/core/terminal/{cell/grapheme.odin, parser/parser.odin, egc/egc.odin}`
- Clipboard copy UTF-8 + resolusi EGC — `src/app/term/clipboard.odin`
- TrueColor 24-bit direct color (`38;2` / `48;2` / bentuk `:`), 256-color, SGR extended styles
- Mouse reporting (1000/1002/1003/1004/1006/1016), mouse cursor sync
- Alt-screen buffer nyata (47/1047/1049) + restore kursor
- DEC Special Graphics (ACS) + SO/SI/SS2/SS3 + `ESC ( A` (UK)
- OSC buffer dinamis (1 MiB) untuk OSC 52/8/133, APC cap + drop-whole + ENOSPC/EINVAL
- Kitty graphics: transport `d`/`f`/`s`/`t`, PNG/JPEG/RGB/RGBA, zlib bounded, animasi, placement,
  guard path (tidak boleh hapus file di luar TMPDIR), budget 128 MiB, validasi GPU
- EGC pool free-list LIFO (slot aktif tidak pernah dipakai dua kali)
- Tab stops (HTS/TBC/CHT/CBT), REP, DECSTR, DECRQM, IND/NEL
- DECRQCRA `CSI Ps;Ps;Ps;Ps;Ps * y` (checksum grid 16-bit DEC VT420/VT520, clipping, origin-relative) — `src/core/terminal/parser/checksum.odin`
- Origin Mode (`DEC 6`), Auto-wrap Mode (`DEC 7`), dan DECRC/DECSC save-restore
- Dynamic OS Font Discovery & Cascade (CoreText on macOS / Fontconfig on Linux) — font fixed-pitch dan daftar cascade resmi OS (Geeza Pro Arab, CJK, Emoji, Symbols) dimuat secara dinamis
- B8 Arabic font fallback & contextual shaping via HarfBuzz (`0x0600..0x06FF` / Presentation Forms)
- B9 Asynchronous glyph rasterization worker thread (mitigates cold-miss frame spikes with zero heap allocations on hot path)
- B10 Programming font ligatures (`!=`, `==`, `->`, `=>`, `===`, `<=`, `>=`) via HarfBuzz & Ligature_Cache
- B7 Sixel graphics protocol (full lifecycle: DCS stream ingestion, DEC 16-color palette + custom RGB & HLS color registers, RLE decompression, 6-pixel vertical bands, CR/LF cursor positioning, bounds guards, and unified GPU texture presentation)
- B13 / B16 Configuration file loader & dynamic reload (`~/.config/term/config.json[5]`, comments, trailing commas, custom font family / path, theme background / foreground / 16-color ANSI palette, window blur / opacity, and dynamic reload via `⇧⌘R`)
- B12 Session persistence & background monitoring lifecycle (OSC 7501 Program Status Protocol, 4-tier telemetry provider, detached session registry, interactive safety dialog with collapsible killed list, and native macOS Menu Bar NSStatusItem)
- Kitty graphics per-screen tagging (`Primary` vs `Alternate`), retensi gambar lintas transisi TUI/less/vim
- Kitty keyboard protocol (flag stack, disambiguated encoding, event types, queries)
- OSC 8 hyperlinks (per-cell ids, underline, `Cmd+Click` with scheme allowlist)
- Text decorations: underline / double underline / strikethrough / conceal / synthetic italic
- In-terminal search `Cmd+F` (grid + scrollback, UTF-8, wraparound, highlight)
- Scrollback scrollbar with proportional thumb, hover and drag
- Chrome text rendering verified on screen (tab titles, command palette)
- Synchronized output `CSI ? 2026` (hold present + safety valve 150 ms)
- Command/aksi UI: zoom font, fullscreen, select-all, close pane, cycle focus
- DEC VT420/VT520 rectangular area operations (`DECCRA`, `DECERA`, `DECFRA`, `DECSERA`) & margins (`DECSLRM` + `DECLRMM ?69`, `DECRQM ?69`)
- Origin-Relative Cursor Position Report (`CPR` `CSI 6 n` & `DECXCPR` `CSI ? 6 n` di bawah `DECOM ?6` origin mode)
- ECMA-48 cursor positioning: `HPA` (`CSI Ps \``), `HPR` (`CSI Ps a`), `VPR` (`CSI Ps e`)
- Desktop notifications: OSC 9 (iTerm2 / ConEmu) & OSC 777 (urxvt notify) dengan sanitasi payload & zero-alloc parsing
- Resize reflow + scrollback preservation; riwayat alt-screen terpisah

---

## A. Bug fungsional yang masih terbuka

_(Tidak ada bug fungsional terbuka di kategori ini — lihat daftar "sudah selesai" di atas.)_

---

## B. Fitur yang diiklankan README tetapi belum ada

README sudah dikoreksi untuk tidak mengklaim fitur ini. Jangan tambahkan klaim sebelum selesai.

| # | Fitur | Status | Lokasi relevan |
|---|---|---|---|
| B11 | i18n (strings id/en) | belum | legacy: `i18n/*` |
| B15 | Diag/counters/metrics lengkap | sebagian (`--telemetry`, grid dump) | legacy: `diag/*` |

---

## C. Technical debt

Temuan saat memperbaiki segfault `test_ss33_model_versions` (2026-12-08):

- **`program_flow_test` masih bisa flaky.** Core keluar karena idle 100 ms di
  antara dua fase test (override `TERM_CORE_GRACE_MS` di
  `src/features/session_core/tests/tiers.odin`). Kelasnya sama dengan ss33,
  tapi terjadi setelah klien pertama, jadi perbaikan masa tunggu awal
  (`c7233cf`) tidak menutupnya.
- **Sekitar 55 file test memakai `view_open()` tanpa cek nil.** Akibatnya
  kegagalan setup muncul sebagai SEGV, bukan assertion yang jelas.
- **`client_connect` membocorkan buffernya saat gagal**
  (`src/features/session_client/client.odin`, sekitar baris 72-75).
- **Branch `kompas/segv1` (`db993fa`) belum di-merge.** Isinya fix UAF
  poll-wake saat teardown (`core_request_stop` menulis ke `Poll_Set` yang
  sudah dibebaskan). Race-nya tampaknya masih ada di `main`, dan fix itu
  sengaja membiarkan satu fd bocor per poll set, jadi perlu ditinjau ulang
  sebelum di-merge.


1. `make test` selalu rebuild semua harness (lambat); pertimbangkan target incremental.
2. Terminal menyimpan pointer ke dirinya sendiri (`parser.user_data`), sehingga struct
   `Terminal` **tidak boleh di-copy setelah `terminal_init`**. Saat ini aman karena
   session selalu dialokasikan di heap (`session_create`) — jangan pernah menaruh
   `Terminal` di dalam `[dynamic]` yang bisa realloc.

## D. Kesenjangan protokol VT & standar ECMA-48

Daftar urutan perbaikan berdasarkan spesifikasi resmi terminal (ECMA-48 dan DEC VT100–VT520).
Dikerjakan per-sub-protokol secara utuh (kontrak root di parser/grid), bukan tambal per-sequence:

1. **Standard Mode Queries & Device Reports**:
   - `DECRQSS` (`DCS $ q`) — Request Status String (VT420)
   - `DECRQM` (`CSI Ps $ p`) — konsistensi pelaporan mode ANSI (mis. IRM 4) dan DEC
   - `DA1` / `DA2` — kelengkapan atribut perangkat standar VT220/VT420
2. **Character Protection & Selective Erase** (`DECSCA`, `DECSED`, `DECSEL`) — standar DEC VT220.
   Atribut proteksi sel yang dihormati saat operasi erase selektif.

## E. Conformance (sumber kebenaran: `tests/conformance`)

Daftar gap per protokol ada di tabel kasus `tests/conformance/*_test.odin`
(`make test-conformance CONFORMANCE_VERBOSE=true` mencetak semuanya beserta
alasannya) dan di `tests/conformance/esctest-expected-failures.txt`. Jangan
salin daftarnya ke sini. Aturan: protokol publik/pihak ketiga → suite
conformance dulu, baru implementasi/perbaikan.

Penyimpangan yang disengaja (gap tetap dicatat, tidak untuk "diperbaiki"):

1. **Sixel `P2` kosong = transparan** (`sixel.p2-default-fills`, diputuskan 2026-12-07).
   DEC VT340 dan xterm mengisi piksel kosong dengan register 0 (opaque), tetapi
   libsixel/img2sixel selalu mengirim `ESC P q` dan mengandalkan piksel kosong
   sebagai transparan; mengikuti spec membuat gambar mereka berlatar hitam.
2. **Ctrl+Delete → `^W`** (`xterm.ctrl-delete`, `kkp.1.ctrl-delete`): binding
   editing Term menang atas protokol.

## F. Ditunda dari Modern Terminal Baseline (diputuskan 2026-12-08)

Baseline Core/Modern/Unicode di `tests/conformance/BASELINE.md` tidak punya gap
lagi. Item berikut sengaja ditunda saat mengerjakannya, dan tidak ada yang
memblokir baseline.

1. **`termctl mouse scroll` di layar utama tidak menggeser view viewer.** Saat ini
   keluar dengan exit 5 beserta alasannya (`wheel_route` → `.View`,
   `src/core/terminal/input_encode/mouse.odin`). Untuk menggesernya, core perlu
   pesan baru ke viewer yang mengubah `scroll_offset`. Dengan pesan itu, cek
   "viewport holds on output" (Modern 43) juga bisa dijalankan headless.
2. **`MSG_SNAPSHOT` (`termctl snapshot`) kehilangan sebagian style.** Palette 7/0
   eksplisit tidak bisa dibedakan dari warna default, dan overline tidak ikut
   terkirim. Byte style tiap run sudah penuh, jadi perbaikannya menunggu format
   snapshot naik versi (lihat `Snap_Style`, `docs/PROTOCOL.md`).
3. **`termctl attach --tty` (`client_vt`) tidak mengirim `V_THEME`.** Session yang
   dipimpinnya menjawab OSC 10/11/12 dengan tema default.
4. **DECSCNM (`?5`) belum membalik warna kursor (OSC 12) maupun sampling latar
   alt screen** (`terminal_sample_bg`).
5. **Warna dinamis yang belum didukung:** bentuk multi-parameter
   `OSC 10;fg;bg;cursor` (xterm ctlseqs) dan special colours (OSC 5, atau
   OSC 4 dengan indeks 256+n). esctest `ChangeSpecialColor*` dulu lolos hanya
   karena tanpa jawaban XTGETTCAP `Co` esctest mengira 16 warna dan menguji
   palet 16/17. Sejak XTGETTCAP menjawab `Co=256` tes itu gagal jujur dan
   tercatat di `tests/conformance/esctest-expected-failures.txt`.
6. **Keypad:** tombol navigasi keypad saat NumLock mati (KP_Left dan seterusnya)
   belum ada, karena macOS tidak punya NumLock. xterm `modifyKeypadKeys` juga
   belum ada, jadi Ctrl+KP1 masih dikirim seperti Ctrl+1.
7. **Harness GPU (`make test-gpu`) belum punya target overline.**
8. **API `terminal_reset` tidak keluar dari alt screen.** RIS sudah keluar.

9. **DECRQSS untuk DECSCL (`"p`) dan DECSCA (`"q`), serta tombol keypad di XTGETTCAP
   (`kcuu1` dan sejenisnya), belum dijawab.** Keduanya baru masuk akal setelah
   fiturnya ada. Untuk sekarang DECRQSS menjawab `0$r` dan XTGETTCAP `0+r`
   (`src/core/terminal/parser/dcs_query.odin`).

Belum diverifikasi di GUI (core dan headless sudah):
- Keypad fisik (numpad) dengan DECKPAM, `printf '\e='; cat -v`: tekan keypad 1,
  hasilnya harus `^[Oq`.
- View yang sedang di-scroll ke history tetap diam saat ada output baru.

## Prioritas yang disarankan

1. **B7** (Sixel) — proyek tersendiri; jangan dikerjakan setengah.
2. **B8/B10** (Arabic shaping + ligatures) — butuh pipeline shaping terpisah.
3. **B9** (async rasterization) — perf, gate dengan percentile.
4. **B12** (session persistence) + **B16** (config-file theme/font) — UX harian.
5. **B11/B15** — i18n dan metrik lanjutan.

## Cara verifikasi standar (Definition of Done)

```sh
make check          # type-check semua paket
make test           # unit + harness + e2e
odin test src/core/terminal/tests -define:ODIN_TEST_THREADS=1   # terminal core
make term           # build release
./bin/term --grid-dump /tmp/grid -e '<command>'   # real-run grid snapshot (SIGUSR1)
```

Setiap perbaikan wajib: `make check` bersih + test terkait lolos + tidak ada regresi di `make test`.
