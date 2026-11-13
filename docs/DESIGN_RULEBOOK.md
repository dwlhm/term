# `term` UI Design Rulebook — Translucent Depth

> **Karakter Visual Terkunci**: **Translucent Depth** (Apple HIG Materials + Fluent 2 Acrylic/Mica + Dark Mode Optical Edges).  
> **Tujuan**: Menjauhkan `term` dari kesan terminal emulator yang kaku, mengintimidasi, dan penuh garis kotak—menghadirkan antarmuka yang tenang, berdimensi, dan *approachable* tanpa mengorbankan keterbacaan teks.

Dokumen ini mengikat seluruh komponen UI di `packages/ui/` (Hulu), `packages/composer/` (Hilir), dan `src/app/term/`. Setiap aturan diturunkan dari standar industri dan literatur desain yang terverifikasi.

---

## 1. Profil Translucent Depth untuk Terminal Emulator

1. **Kanvas Kerja Tenang (L0 — Terminal Viewport)**: Area teks terminal tetap bersih dengan kontras penuh dan *opacity* stabil agar kode/log mudah dibaca tanpa distraksi visual [6].
2. **Chrome Berbasis Material (L1–L4)**:
   * **Tab bar, Sidebar, & Chrome Frame (L1–L2)**: Gunakan material translusen halus (*Mica / Regular Material*—tint netral dengan *backdrop blur* atau *surface stepping* rendah) agar batas jendela terasa ringan dan menyatu dengan desktop [2][5].
   * **Floating Overlay — Command Palette, Search Bar, Popover, Dialog (L4)**: Gunakan material *Acrylic / Thin Material* (*frosted translucency* dengan *backdrop tint* yang menjaga rasio kontras WCAG AA $\ge 4.5:1$), dipadukan dengan **1px specular rim** di tepi atas/keliling (`6%–10%` putih) dan *dual-layer ambient shadow* [2][5][6][7].
3. **Zero-Border by Default**: Pemisahan antar elemen di dalam *chrome* mengutamakan *tonal surface stepping* dan *whitespace*, **bukan** kotak `1px border` di setiap panel/tombol [1][2][3].

---

## 2. Hukum Elevasi, Permukaan, & Kapan Garis Diperbolehkan

### 2.1 Hierarki Permukaan (Surface Container & Layering)
Setiap permukaan wajib berada pada salah satu tier tetap berikut [1][4][5]:

| Tier | Peran M3 / Carbon | Penggunaan di `term` | Dark Mode (Default Terminal) |
| :--- | :--- | :--- | :--- |
| **L0 — Canvas** | `surface` / Base | Viewport terminal utama | Paling gelap, stabil, bebas blur |
| **L1 — Recessed / Chrome** | `surfaceContainerLow` / `layer-01` | Tab bar, status/pill chrome, sidebar | Translusen ringan / sedikit lebih terang dari L0 |
| **L2 — Content Container** | `surfaceContainer` / `layer-02` | Panel info, grup setting | Lebih terang dari L1 + opsional *1px inset hairline* |
| **L3 — Elevated / Interactive** | `surfaceContainerHigh` / `layer-03` | Tab aktif, item terseleksi, input | Kontras naik + *surface tint* |
| **L4 — Transient / Floating** | `surfaceContainerHighest` + Material | Command palette, dialog, search overlay | *Frosted translucency* + Dual-layer Shadow + *1px specular rim* |

### 2.2 Kapan Border / Garis Diperbolehkan?
Berdasarkan *Apple HIG*, *Refactoring UI*, dan *Fluent 2*, garis (`1px` atau `1pt`) **hanya sah** pada 4 kondisi [2][3][5]:
1. **Full-Bleed Structural Split**: Pemisah antar *split pane* terminal yang menempel penuh. Cukup **1 sisi**, bukan kotak 4 sisi.
2. **Dark Mode Optical Edge / Specular Rim**: *Hairline* putih opasitas sangat rendah (`6%–10%`) pada elemen L2/L4 agar tidak tenggelam di latar gelap [2][7].
3. **Interactive Affordance / Input Field**: Kotak input (misal *search bar* atau *command palette input*).
4. **Focus Ring (Aksesibilitas)**: Indikator fokus keyboard yang jelas dan kontras [6].

> **Larangan Keras**: Dilarang membungkus kartu di dalam kartu (*border-in-border*) dengan garis penuh 4 sisi.

---

## 3. Geometri, Proporsi, & Grid Spasial

### 3.1 Grid 2x & Skala Jarak (Spacing Scale)
Mengadopsi **IBM Carbon 2x Grid** berbasis *mini-unit* `8px` (`4px` sub-unit untuk komponen padat) [8][9]:
* **Token Jarak Wajib**: `2px`, `4px`, `8px`, `12px`, `16px`, `24px`, `32px`, `48px`, `64px` [8]. Dilarang memakai angka ganjil di luar skala.
* **Hukum Kedekatan (Gestalt Proximity)**: Jarak antar grup yang berbeda (*outer gap*) minimal $2\times$ jarak antar item di dalam satu grup (*inner gap*) [3][11].

### 3.2 Kurva Sudut & Concentric Radii
1. **Concentric Nesting**: Kontainer bersarang wajib memiliki kelengkungan konsentris agar ketebalan tepi seragam di setiap sudut [7]:
   $$R_{\text{inner}} = \max\bigl(0,\; R_{\text{outer}} - \text{Padding} - \text{BorderWidth}\bigr)$$
   *(Jika $\text{Padding} \ge 24\text{px}$, sudut secara visual terpisah sehingga boleh memakai token radius standar).*
2. **Continuous Corners (Squircle)**: Untuk komponen shader/GPU (`packages/composer/`), utamakan kelengkungan kontinu ($G^2$/$G^3$ *superellipse*) dibanding busur lingkaran standar agar transisi garis lurus ke lengkung tidak tampak patah [12].

---

## 4. Pencahayaan, Bayangan, & Material

### 4.1 Dual-Layer Shadow (Key + Ambient Light)
Mengadopsi sistem bayangan **Microsoft Fluent 2** [5]:
* Dilarang memakai satu `box-shadow` tebal tunggal.
* Setiap elevasi L4 (melayang) memadukan dua lapisan:
  1. **Key Shadow** (definisi tepi): *blur* kecil (`2–4px`), *offset-y* (`1–2px`), opasitas `10%–15%`.
  2. **Ambient Shadow** (persebaran jarak): *blur* besar (`12–24px`), *offset-y* (`4–12px`), opasitas `4%–8%`.
* Pada **Dark Mode**, andalkan **Surface Tone naik + 1px specular rim** sebagai penanda elevasi utama [2][5][7].

---

## 5. Tipografi, Hirarki Tinta, & Ikonografi

### 5.1 Hirarki Tinta 3-Tingkat (3-Tier Ink) & Kontras WCAG 2.2
Kombinasikan **berat font** dan **tingkat kontras warna** (*de-emphasize via color*) [3]:
1. **Primary Ink**: Judul, isi utama, teks tab aktif.
2. **Secondary Ink**: Deskripsi pendukung, label sekunder.
3. **Tertiary / Muted Ink**: Metadata, *timestamp*, *keyboard shortcut*.

* **Batas Kontras Wajib (WCAG 2.2 Level AA, SC 1.4.3)** [6]:
  * Teks normal: minimal **$4.5 : 1$** terhadap latar belakangnya (termasuk di atas material translusen).
  * Teks besar ($\ge 18\text{pt}$ / $\approx 24\text{px}$ normal, atau $\ge 14\text{pt}$ / $\approx 18.66\text{px}$ *bold*): minimal **$3 : 1$**.
* **Panjang Baris Ideal (Measure)**: Untuk blok bacaan/dialog teks panjang, batasi di **45–75 karakter** per baris [10].

### 5.2 Keseimbangan Optis & Paritas Ikon
* **Optical Alignment**: Bentuk asimetris digeser ke titik berat (*centroid*, $\approx 1/10\text{–}1/12$ lebar ke arah lancip) bukan tengah *bounding box* [7].
* **Paritas Ketebalan (Stroke Parity)**: Font Regular (`400`) $\rightarrow$ *stroke* `1.5px`; Medium/Semibold (`500–600`) $\rightarrow$ `2.0px`; Bold (`700+`) $\rightarrow$ `2.5px` atau *filled* [7].

---

## 6. Interaksi, Target Sentuh, & Fisika Gerak

1. **Ukuran Target Interaktif (Hit Targets)**: Minimum **$24 \times 24\text{ CSS px}$** (WCAG 2.2 SC 2.5.8) [6], dan direkomendasikan **$44 \times 44\text{pt}$** untuk aksi utama (Apple HIG) dengan memperluas *hit-box* transparan di sekitar ikon kecil [2][7].
2. **State Layer**: Gunakan *surface tint* tipis (`4%–8%`) saat *hover* dan *press feedback* halus (skala `0.96–0.98`, `100–150ms`) [7].
3. **Interruptible Spring Physics**: Gunakan osilator harmonik teredam ($m\ddot{x} + c\dot{x} + kx = 0$, $\zeta \approx 1$ *critically damped*) agar animasi cepat, presisi, dan dapat diinterupsi mulus tanpa memantul berlebihan.
4. **Asimetri Masuk-Keluar**: Animasi keluar **$20\%\text{–}30\%$ lebih cepat** daripada animasi masuk [7].

---

## 7. Checklist Audit Komponen

- [ ] **Translucent Depth Check**: Apakah chrome & overlay memakai material translusen + *optical edge* yang tenang (tanpa kesan berat/kaku)?
- [ ] **Zero-Border Check**: Apakah pemisahan area memakai *surface tone* dan *whitespace* (bukan *border-in-border*)?
- [ ] **Spacing & Concentric Radii**: Apakah jarak mengikuti skala `4px/8px` dan seluruh sudut bersarang memenuhi $R_{\text{inner}} = \max(0, R_{\text{outer}} - \text{Padding} - \text{Border})$?
- [ ] **Contrast & Hit Target**: Apakah teks di atas material translusen tetap memenuhi WCAG AA ($4.5:1$ / $3:1$) dan target klik $\ge 24\text{px}$ (`44pt` untuk aksi utama)?
- [ ] **10% Speed Test**: Apakah transisi tetap mulus tanpa *clipping* atau *snap* saat diperlambat hingga $10\%$ kecepatan normal [7]?

---

## Referensi & Sitasi

1. **Google Material Design 3 — Color Roles & Tonal Elevation**: *Surface container roles (`surfaceContainerLowest`–`surfaceContainerHighest`) & physical elevation levels (`0dp–5dp`)*. [m3.material.io/styles/elevation](https://m3.material.io/styles/elevation) & [m3.material.io/styles/color/roles](https://m3.material.io/styles/color/roles)
2. **Apple Human Interface Guidelines (HIG) — Layout, Dark Mode, & Materials**: *Grouping via whitespace/background fills, elevated dark mode colors, vibrancy, and `44×44pt` hit targets*. [developer.apple.com/design/human-interface-guidelines/layout](https://developer.apple.com/design/human-interface-guidelines/layout) & [dark-mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode)
3. **Adam Wathan & Steve Schoger (2018) — *Refactoring UI***: Bab *"Hierarchy is Everything"* (de-emphasize via color/weight) dan *"Fewer Borders"* (mengganti border berlebih dengan *background tint*, *spacing*, atau *shadow*).
4. **IBM Carbon Design System — Layering Model**: *Explicit (`$layer-01`–`$layer-03`) and contextual layering tokens for light/dark themes*. [carbondesignsystem.com/elements/color/overview/#layering-model](https://carbondesignsystem.com/elements/color/overview/)
5. **Microsoft Fluent 2 Design System — Elevation, Layering, & Materials**: *Key + Ambient dual shadow model, Base/Content/Transient layers, dan Solid/Acrylic/Mica/Smoke materials*. [fluent2.microsoft.design/elevation](https://fluent2.microsoft.design/elevation) & [fluent2.microsoft.design/materials](https://fluent2.microsoft.design/materials)
6. **W3C Web Content Accessibility Guidelines (WCAG) 2.2**: *Success Criterion 1.4.3 Contrast (Minimum) (`4.5:1` / `3:1`)* & *Success Criterion 2.5.8 Target Size (Minimum) (`24×24 CSS px`)*. [w3.org/TR/WCAG22](https://www.w3.org/TR/WCAG22/)
7. **Antigravity `better-ui` Skill Specification**: *Concentric radii geometry, optical vs. geometric alignment, dual-layer shadows, stroke parity, & 10%-speed motion inspection*.
8. **IBM Carbon Design System — 2x Grid & Spacing**: *8px mini-unit foundation (`$spacing-01`–`$spacing-13` multiples of 2/4/8px)*. [carbondesignsystem.com/elements/2x-grid/overview](https://carbondesignsystem.com/elements/2x-grid/overview/)
9. **Josef Müller-Brockmann (1961) — *Grid Systems in Graphic Design***: Prinsip *Swiss/International Typographic Style* (struktur berbasis grid, alignment, dan proporsi ruang negatif).
10. **Robert Bringhurst (1992) — *The Elements of Typographic Style***: Standar *typographic measure* (45–75 karakter per baris) dan ritme vertikal.
11. **Gestalt Psychology — *Laws of Proximity & Common Region*** (Max Wertheimer, 1923; Stephen Palmer, 1992): Pengelompokan visual berbasis jarak spasial tanpa memerlukan garis batas eksplisit.
12. **Gabriel Lamé / Piet Hein — *Superellipse (Continuous Corner Geometry)***: Persamaan $|x/a|^n + |y/b|^n = 1$ ($n \approx 4\text{--}5$) untuk kelengkungan kontinu $G^2/G^3$ pada sudut komponen UI modern.
