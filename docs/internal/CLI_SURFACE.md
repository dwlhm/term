# Kontrak permukaan CLI: `termctl` untuk session, `term` untuk jendela

Status: berlaku (keputusan pemilik 2026-12-24). Dijaga tes paritas
`src/app/term/cli_parity_test.odin`.

## Dua domain, dua pemilik

- **Session dan proses** (session, program, grant, peer): sumber kebenarannya
  core. Permukaan resminya **`termctl`**, yang jalan tanpa GUI.
- **Tampilan** (tab, group, fokus, zoom, susunan pane): sumber kebenarannya
  Term.app. Permukaan resminya **`term`**, helper Term.app lewat `ctl.sock`:
  ia menjalankan Term.app bila belum jalan dan membawa jendelanya ke depan
  untuk perintah yang mengubah (membaca, `view ls`/`group ls`/`popup ls`, dan
  `--no-focus` pada `tab new`/`split` tidak). Perintah yang memulai program
  (`tab new`, `split`, `popup new`) memeriksa ketersediaan GUI dulu; bila GUI
  tidak tersedia, tidak ada program yang dijalankan dan pesannya menunjuk ke
  `termctl new`.

## Aturan

1. **GUI adalah client.** Semua yang mengubah session lewat GUI harus bisa
   dilakukan lewat `termctl`. GUI tidak punya state session yang tidak
   terlihat atau tidak terjangkau dari CLI.
2. **Yang khusus GUI hanya tampilan.** Tampilan yang berguna untuk orang atau
   agent terjangkau lewat `term`. Interaksi langsung (scroll, seleksi,
   clipboard, search, command center, zoom font, pindah ke tab
   berikutnya/sebelumnya, mengambil kembali dari automation) boleh hanya di
   jendela.
3. **Satu tata bahasa** untuk `termctl` dan `term`:
   - benda → target → aksi: `termctl <session> <aksi>`,
     `term <session> <aksi>`, `term tab <t> <aksi>`, `term group <g> <aksi>`
     (kecuali `term popup close <id>`: popup adalah session, aksi lainnya
     lewat `term <session> …`);
   - `.` = yang ini: session shell ini (`$TERM_SESSION_ID`), tab aktif, pane
     yang difokus;
   - target lewat id atau nama; nama yang cocok lebih dari satu ditolak
     dengan daftar kandidat, tidak ditebak;
   - membuat sesuatu tidak punya target: `termctl new`, `term tab new`,
     `term group new`, `term popup new`;
   - exit code yang sama (`src/app/cli/exit_code.odin`): 0 ok, 1 tidak ada /
     gagal, 2 argumen salah / ambigu / ditolak, 3 timeout, 4 session
     berakhir, 5 ditolak oleh grant;
   - opsi global `--peer <nama>` hanya mengubah di mesin mana session dicari.
4. **Satu sumber tata bahasa per CLI.** `term` tidak punya parser sendiri:
   argumennya dicek parser protokol `ctl.sock` (`src/features/control`), yang
   juga dijalankan Term.app. Program Lua menyusun permintaan jendela lewat
   formatter yang sama (`control_format_request`).
5. **Paritas dijaga tes.** Setiap aksi GUI (`Action_Id`,
   `src/app/term/keymap.odin`), setiap hasil command center
   (`Command_Center_Outcome`) dan setiap kartu Overview
   (`Overview_Target_Kind`: buka dan tutup) punya padanan CLI atau alasan "interaksi
   langsung" di `cli_parity_test.odin`; aksi baru tanpa baris itu membuat tes
   merah.

## Program Lua (`term.program`)

Untuk sementara program Lua hanya untuk kasus remote session. Sisi jendelanya
(`p:window`, `p:tab_new`, `p:pane_split`) belum memakai kata-kata `term` dan
tidak dikembangkan sampai perombakannya dikerjakan.
