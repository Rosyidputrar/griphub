# 11 — Audit UI/UX & Design System (Layout)

Repo: `/tmp/opencode/griphub-audit` · HEAD `9f6c700` · Flutter Android (minSdk 26)
Status: **READ-ONLY** (tidak ada file repo yang diubah/dihapus/di-push).

## Metode & keterbatasan

- Flutter SDK tidak terpasang; **tidak** menjalankan `flutter analyze`/`flutter test`. Analisis statis (baca kode, grep) + membaca 263 golden PNG di `test/golden/goldens/`.
- Lebar teks yang dikutip dihitung dari font asli (`assets/fonts/Geist-Regular.ttf`, `GeistMono-Regular.ttf`) memakai metrik TTF, dan rasio kontras dihitung dari nilai token `Palette` (WCAG 2.x).
- Golden hanya membaca keadaan yang di-golden-kan. Layar/keadaan berikut **tidak punya golden** sehingga temuan di dalamnya tidak bisa dibuktikan lewat gambar, hanya lewat kode (ditandai "perlu verifikasi"): menu long-press pesan (`message_menu.dart`), `HomeShell` tab Home/Chats/Projects, `FilesScreen`, `AccountsScreen`, daftar issues `GitScreen`, `ContainerScreen`, `SettingsScreen` (Models & providers) pada 1x.
- Catatan golden (bukan temuan UI, tapi memengaruhi keyakinan): `test/golden/subagent_golden_test.dart:248` menulis golden bernama `settings_default_${look.name}` untuk **SubagentSettingsScreen**. Akibatnya `settings_default_light_en.png`, `..._dark_id.png`, `..._compact.png`, `..._x1.3_w320.png`, `settings_custom_open.png`, `settings_error_inline.png` semuanya berisi layar Subagent (diverifikasi dengan membuka PNG + md5 berbeda dari SettingsHub). Golden SettingsHub hanya `settings_text_x2.0_id.png`.
- Golden yang saya periksa visual dan **tidak** menunjukkan overflow: `chat_empty_light_id_x1.3_w320`, `settings_text_x2.0_id`, `new_chat_sheet_light_id_x1.3_w320`, `files_sort_light_id_x1.3_w320`/`_dark_id`, `sheet_b-approval_narrow`, `dialog_undo_narrow`, `usage_account_light_id_x1.3_w320`, `turn_footer_outcome_light_id_x1.3_w320`, `markdown_table_light_id_x1.3_w320`, `chat_text_x2.0`, `plus_menu_*`.

## Ringkasan

| Severity | Jumlah | ID |
|---|---|---|
| High | 2 | UI-01, UI-02 |
| Medium | 5 | UI-03 … UI-07 |
| Low | 7 | UI-08 … UI-14 |

---

## UI-01

- **Severity:** High
- **Lokasi:** `lib/ui/message_menu.dart:70`, `:81`, `:196-207`; label dari `lib/ui/chat_screen.dart:620-623`
- **Masalah:** Menu long-press pesan memakai tinggi baris tetap 46 dp dan tinggi menu dihitung `jumlah aksi × 46`, padahal label tidak dibatasi satu baris. Pada teks besar label membungkus dua baris lalu terpotong/tertindih, dan aksi terakhir bisa jatuh keluar layar.
- **Bukti:**
  ```dart
  static const _rowHeight = 46.0;
  final menuHeight = actions.length * _rowHeight + (actions.length - 1) * 0.5;   // :81
  ...
  child: SizedBox(
    height: _MessageMenu._rowHeight,                                             // :196
    child: ... Row(children: [Expanded(child: Text(action.label, style: TextStyle(fontSize: 15.5, ...))), Icon(...)]),
  ```
  Lebar teks tersedia = `240 − 32 (padding) − 19 (ikon) = 189 dp`. Dengan skala teks 2.0 (didukung sampai `maxTextScale = 2.2`, `main.dart:210`): `"Fork from here"` ≈ 208 dp dan `"Ubah & kirim ulang"` (id) ≈ 267 dp → 2 baris. `menuHeight` tetap dihitung 1 baris.
- **Dampak:** Menu satu-satunya untuk Copy / Select text / Edit & resend / Fork dari sini menjadi tidak terbaca (baris kedua ter-clip oleh tinggi 46) dan/atau aksi di bawah keluar dari layar (`Stack` clip). Pengguna teks besar tidak bisa mengedit/fork pesan dengan benar. Baris 46 dp juga di bawah target sentuh 48 dp.
- **Perbaikan:** Hitung tinggi baris dari `TextPainter` dengan `MediaQuery.textScalerOf(context)` (pola yang sudah dipakai `PillSegments`, `kit.dart:224-235`), atau ganti `SizedBox(height: 46)` dengan `ConstrainedBox(minHeight: 48)` + `Text(maxLines: 1, overflow: ellipsis)`. Hitung `menuHeight` setelah pengukuran (bukan asumsi 46/baris), dan sediakan scroll bila melebihi tinggi layar.
- **Confidence:** High (statis; perlu verifikasi visual di device).

## UI-02

- **Severity:** High
- **Lokasi:** `lib/ui/accounts_screen.dart:426-432`; teks `lib/ui/i18n.dart:1052`
- **Masalah:** Baris status "Menunggu persetujuanmu di GitHub…" ada di dalam `Row` tanpa `Flexible`/`Expanded`. Pada layar 320 dp dengan teks 1.3× baris ini lebih lebar dari kartu dan terpotong.
- **Bukti:**
  ```dart
  Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      BusySpinner(size: 12),
      const SizedBox(width: 8),
      Text(tr('Waiting for you to approve on GitHub…'), style: text.bodySmall),
    ],
  ),
  ```
  Lebar kartu pada 320 dp = `320 − 2×16 (ListView) − 2×16 (SurfaceCard) = 256 dp`. Teks `bodySmall` 12.5: EN = 216.8 dp, ID = 212.3 dp; ditambah spinner 12 + 8. Pada 1.3× → 281 dp + 20 = **301 dp > 256 dp** (overflow ≈ 45 dp). Di 390 dp baru aman sampai ±1.6×.
  Tidak ada golden untuk keadaan device-flow ini (test `github_device_test.dart` hanya Look default 390).
- **Dampak:** Saat menunggu persetujuan GitHub di HP kecil (320–360 dp) dengan ukuran teks "Besar"/"Huge" atau font sistem 1.3+, muncul overflow (garis kuning di debug) dan kalimat status terpotong — pengguna tidak tahu harus berbuat apa.
- **Perbaikan:** Bungkus `Text` dengan `Flexible` + `textAlign: TextAlign.center` (atau jadikan `ErrorNotice`-style blok dengan `maxLines`), mis. `Flexible(child: Text(..., textAlign: TextAlign.center))`. Tambahkan test/golden `Look(width: 320, textScale: 1.3)` untuk keadaan ini.
- **Confidence:** High untuk mekanika overflow; Medium untuk tampilan persisnya (perlu verifikasi device).

## UI-03

- **Severity:** Medium
- **Lokasi:** `lib/ui/kit.dart:291-296`; contoh warna `lib/ui/settings_hub.dart:269`, `:321`, `:333`; `lib/ui/new_chat_sheet.dart:172`
- **Masalah:** `IconTile` mewarnai glyph dengan warna penuh di atas tint warna yang sama 14%. Untuk warna-warna yang dipakai di Settings/quick-start, kontras ikon di tema terang jauh di bawah 3:1 (WCAG 1.4.11 untuk objek grafis), padahal teks di aplikasi ini justru dinaikkan kontrasnya lewat `accentText`/`readableOn`.
- **Bukti:**
  ```dart
  color: solid ? c : c.withValues(alpha: 0.14),
  ...
  child: Icon(icon, size: size * 0.5, color: solid ? onFill(c) : c),
  ```
  Rasio ikon vs tint (dihitung di atas `p.surface #F5F5F7`): amber `#F59E0B` **1.79:1**, cyan `#06B6D4` **1.97:1**, teal `#14B8A6` **2.02:1**, orange `#FF7A1A` **2.11:1**, pink `#EC4899` **2.75:1**, blue `#3B82F6` **2.90:1**. Di tema gelap aman (4.1–6.5:1), jadi ini khusus tema terang. Ada 52 pemakaian `IconTile`.
- **Dampak:** Ikon kategori (a.l. Skills, Accounts & servers, Web & DNS, Pictures, quick-start) samar/hilang untuk pengguna low-vision atau layar redup; sistem warna kartu jadi tidak konsisten dengan teks yang sudah dikoreksi kontrasnya.
- **Perbaikan:** Turunkan lightness `c` untuk glyph (pakai `readableOn(c, tint, target: 3)`), atau naikkan alpha tint/beri border lebih tegas untuk warna terang, atau pakai `solid: true`+`onFill(c)` untuk ikon berkategori. Tambahkan konstanta `IconTile.inkOn(c)` di kit dan test kontras per warna aksen.
- **Confidence:** High (nilai token + perhitungan), Medium untuk klasifikasi "bukan dekoratif".

## UI-04

- **Severity:** Medium
- **Lokasi:** `lib/ui/files_screen.dart:548-556`, dipakai di `:534-538` dan `:846-849`
- **Masalah:** Menu aksi file/folder (long-press di Files) memakai string Inggris mentah yang tidak melewati `tr()`, padahal terjemahannya sudah ada di i18n.
- **Bukti:**
  ```dart
  List<(String, String, IconData)> _menuItems(_Entry e) => [
    if (!e.isDir && _htmlExts.contains(_extOf(e.name))) ('edit', 'Edit', LucideIcons.pencil),
    ('rename', 'Rename', LucideIcons.textCursorInput),
    ('duplicate', 'Duplicate', LucideIcons.copyPlus),
    ('copy', 'Copy path', LucideIcons.copy),
    if (!e.isDir) ('share', 'Share', LucideIcons.share2),
    if (!e.isDir) ('download', 'Save to Downloads', LucideIcons.download),
    ('delete', 'Delete', LucideIcons.trash2),
  ];
  ```
  `title: Text(m.$2, ...)` (`:537`, `:847`). Terjemahan tersedia: `i18n.dart:111 'Rename': 'Ganti nama'`, `:1010-1011` (New file/folder), `:1012 'Share'`, `:1412 'Save to Downloads'`.
- **Dampak:** Di aplikasi berbahasa Indonesia, sheet aksi file tetap berbahasa Inggris — satu-satunya tempat yang lolos (pencarian `Text('...')` literal lain bersih). Lebar label juga tidak mengikuti panjang terjemahan, sehingga sheet lebih sempit dari seharusnya.
- **Perbaikan:** Ubah `_menuItems` agar mengembalikan label terterjemah (`('rename', tr('Rename'), ...)`) atau `tr(m.$2)` saat membangun `Text`/`ListTile`; tambahkan test `Look(language: 'id')` untuk `_menuItems`.
- **Confidence:** High.

## UI-05

- **Severity:** Medium
- **Lokasi:** `lib/ui/home_shell.dart:1672`, `:1751`, `:1810-1819`; sumber error `lib/agent/integrations.dart:382-386`
- **Masalah:** Tab Projects menelan kegagalan `refreshProjects()` lalu menampilkan empty state "Projects you create or clone appear here." — kegagalan host/server tidak bisa dibedakan dari "belum punya proyek", dan tidak ada tombol coba lagi.
- **Bukti:**
  ```dart
  void initState() {
    super.initState();
    it.refreshProjects().catchError((_) {});     // :1672
  }
  ...
  onRefresh: it.refreshProjects,                 // :1751 (error tidak ditangkap)
  ...
  if (projects.isEmpty)
    ... Text(tr('Projects you create or clone appear here.'), style: text.bodySmall),   // :1810-1818
  ```
  `Integrations.refreshProjects()` melempar (`client.call`), dan `Integrations` tidak menyimpan `projectsError` (grep `projectsError` = kosong). Bandingkan dengan tab Chats yang sudah punya `ErrorNotice(error: snap.error, onRetry: _reload, center: true)` (`home_shell.dart:1584`).
- **Dampak:** Server mati / token kedaluwarsa tampak seperti "tidak ada proyek"; pengguna tidak mendapat alasan maupun jalan keluar. Pull-to-refresh juga gagal tanpa pesan.
- **Perbaikan:** Simpan hasil/error refresh (mis. `Object? projectsError` di `Integrations` atau `FutureBuilder` dengan state error), tampilkan `ErrorNotice(center: true, onRetry: ...)` di tab Projects, dan bungkus `onRefresh` dengan handler error + snackbar.
- **Confidence:** High (alur kode jelas).

## UI-06

- **Severity:** Medium
- **Lokasi:** `lib/ui/terminal_screen.dart:899-911` (pill tab di `:855-860`, list 48 dp di `:867-872`)
- **Masalah:** Tombol tutup tab terminal berukuran 34×32 dp, di bawah target sentuh minimum 48×48; komentarnya bahkan mengklaim "full-height target".
- **Bukti:**
  ```dart
  // A full-height target, so it is hard to miss and hard to hit by accident.
  Semantics(
    button: true,
    label: tr('Close tab'),
    child: InkResponse(
      radius: 18,
      onTap: () => _confirmClose(i),
      child: SizedBox(width: 34, height: 32, child: Icon(LucideIcons.x, size: 14, ...)),
  ```
  Pill tab sendiri hanya 32 dp tinggi (`child: SizedBox(height: 32, child: child)` di `:859`) karena ListView 48 dp dikurangi padding vertikal 8+8.
- **Dampak:** Salah tap: menutup tab vs berpindah tab sulit dibedakan; pengguna dengan jari besar/motorik terbatas kesulitan menutup tab, dan tombol X (aksi destruktif, walau ada konfirmasi) mudah meleset.
- **Perbaikan:** Jadikan tinggi pill/tab 40–44 dp di dalam list 56 dp, dan bungkus X dengan `TapTarget(size: 48)` (kit.dart:620-638) atau `IconButton(constraints: BoxConstraints(minWidth: 48, minHeight: 48))`; perlebar area tap X tanpa memperbesar glyph.
- **Confidence:** High.

## UI-07

- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_extras.dart:566-575` (contoh terpanjang); semua `AlertDialog` (`grep -c "scrollable: true" lib/ui = 0`)
- **Masalah:** Tidak ada satu pun `AlertDialog` yang memakai `scrollable: true` atau membungkus kontennya dengan scroll. Pada teks besar + layar pendek (landscape), peringatan panjang terpotong dan tidak bisa dibaca.
- **Bukti:**
  ```dart
  AlertDialog(
    title: Text(tr('Bypass all permissions?')),
    content: Text(
      tr('The agent will run every command, edit any file and use every tool without asking. '
         'This stays on for all chats until you turn it off in Settings > Approvals.'),
    ),
  ```
  Di layar landscape 780×340 (skenario yang sudah dipakai test UI-02, `ui_layout_test.dart:108-112`) sisa tinggi dialog ≈ 292 dp; pada 2× teks judul + 5–6 baris body + tombol > 292 dp. Tidak ada scroll → konten di-clip.
- **Dampak:** Peringatan keamanan (bypass semua izin) atau konfirmasi panjang tidak terbaca penuh di landscape/teks besar; pengguna bisa menyetujui tanpa membaca syaratnya. Dialog berisi `TextField` (mis. `_CheckCommandDialog`, `chat_extras.dart:1299-1315`) juga berisiko tertutup keyboard.
- **Perbaikan:** Tambahkan `scrollable: true` pada `AlertDialog` yang kontennya >2 baris, atau bungkus `content` dengan `SingleChildScrollView` + `ConstrainedBox(maxHeight: ...)`. Uji `Look(width: 780, textScale: 2.0)` tinggi 340.
- **Confidence:** Medium (perlu verifikasi visual di landscape).

## UI-08

- **Severity:** Low
- **Lokasi:** `lib/ui/files_screen.dart:960-968`; `lib/ui/theme.dart:594-597`, `:455-457`
- **Masalah:** Image viewer memakai AppBar hitam tanpa `systemOverlayStyle`. Tema memasang overlay status bar menurut brightness tema, jadi di tema terang ikon status bar tetap gelap di atas AppBar hitam.
- **Bukti:**
  ```dart
  return Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      ...
  ```
  ```dart
  SystemUiOverlayStyle systemOverlayFor(Brightness brightness, Palette p) =>
      (brightness == Brightness.light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light)...
  ```
  `appBarTheme.systemOverlayStyle: overlay` (`theme.dart:457`), tidak di-override di layar ini (satu-satunya `backgroundColor: Colors.black` di lib/ui).
- **Dampak:** Jam/baterai/sinyal tidak terlihat (hitam di atas hitam) saat melihat gambar full-screen di tema terang — tampak seperti bug, dan informasi status hilang.
- **Perbaikan:** Set `systemOverlayStyle: SystemUiOverlayStyle.light` pada AppBar tersebut (atau bungkus dengan `AnnotatedRegion`). Pertimbangkan helper `darkSurfaceOverlay` di theme.
- **Confidence:** Medium-High (logika jelas; perlu verifikasi device).

## UI-09

- **Severity:** Low
- **Lokasi:** `lib/ui/git_screen.dart:712-721`
- **Masalah:** Header daftar Issues/PR menampilkan nama repo (`owner/repo`) dalam `Row` tanpa `Flexible`, `maxLines`, atau ellipsis. Nama repo panjang (atau teks besar) meluber keluar layar.
- **Bukti:**
  ```dart
  Row(
    children: [
      Icon(SimpleIcons.github, size: 14, color: p.muted),
      const SizedBox(width: 6),
      Text(_repo!, style: text.bodySmall?.copyWith(fontFamily: mono)),
    ],
  ),
  ```
  Mono `bodySmall` 12.5 ≈ 7.5 dp/char; lebar efektif 390 − 2×16 (ListView) − 8 = 350 dp → ±46 karakter pada 1×, ±23 karakter pada 2×. `GripHub-AI/griphub-router-flutter-client` (43 char) sudah ±300 dp pada 1× dan 600 dp pada 2×.
- **Dampak:** Nama repo terpotong/meluber; pada teks besar bahkan repo pendek bisa overflow. Daftar issues tidak punya golden sehingga tidak tertangkap test.
- **Perbaikan:** `Expanded(child: Text(_repo!, maxLines: 1, overflow: TextOverflow.ellipsis, ...))` (pola yang sudah dipakai baris commit di file yang sama, `:652-661`).
- **Confidence:** High untuk mekanika; Medium untuk frekuensi nama panjang.

## UI-10

- **Severity:** Low
- **Lokasi:** `lib/ui/container_screen.dart:273-295`
- **Masalah:** Di kartu pilihan distro, `Row` berisi nama distro + ukuran tanpa `Flexible`; pada teks 2× keduanya tidak muat dalam kolom ±164 dp.
- **Bukti:**
  ```dart
  Expanded(
    child: Column(children: [
      Row(children: [
        Text(distro.name, style: text.titleSmall),
        const SizedBox(width: 8),
        Text(distro.size, style: TextStyle(fontFamily: mono, fontSize: 11, color: p.faint)),
      ]),
  ```
  Lebar: 320 − 32 (page) − 36 (SurfaceCard) − 44 (IconTile) − 14 − 8 − 22 (check) = 164 dp. Pada 2×: "Debian"/"Alpine" ±95 dp + 8 + "~30 MB" (±79 dp) = 182 dp → overflow ±18 dp.
- **Dampak:** Nama/ukuran distro bertumpuk atau meluber di HP 320 dp dengan teks 2×; kartu distro adalah satu-satunya cara memilih container.
- **Perbaikan:** Bungkus nama dengan `Flexible` + ellipsis, dan/atau pindahkan ukuran ke baris kedua (subtitle) atau `Wrap`.
- **Confidence:** Medium (perhitungan; perlu verifikasi).

## UI-11

- **Severity:** Low
- **Lokasi:** `lib/ui/kit.dart:51-53`; `lib/ui/theme.dart:512-522`; `lib/ui/home_shell.dart:1112-1117`
- **Masalah:** Tiga tinggi berbeda untuk peran tombol utama yang sama: `PrimaryButton` 54 dp, `FilledButton` global 50 dp, dan tombol "Add API key" di Home 44 dp. Tidak ada token tinggi tombol.
- **Bukti:**
  ```dart
  // kit.dart
  const BoxConstraints(minHeight: 54),
  // theme.dart
  minimumSize: const Size(0, 50),
  // home_shell.dart (_ConnectCard)
  minimumSize: const Size(0, 44),
  ```
- **Dampak:** Ritme visual antar-layar tidak konsisten; tombol 44 dp juga di bawah 48 dp target sentuh Material. `OutlinedButton` mengikuti 50 sedangkan `PrimaryButton` 54, sehingga pasangan tombol dalam satu layar tidak sejajar tinggi.
- **Perbaikan:** Tambah token (mis. `Sizes.button = 52`) dipakai `filledButtonTheme`, `outlinedButtonTheme`, `PrimaryButton`, dan hapus override 44. Sertakan di `kit.dart` bersama `Radii`.
- **Confidence:** High.

## UI-12

- **Severity:** Low
- **Lokasi:** `lib/ui/kit.dart:302-307`; `lib/ui/settings_screen.dart:101-108`; `lib/ui/accounts_screen.dart:232-246`; `lib/ui/home_shell.dart:1606`; `lib/ui/new_chat_sheet.dart:180`
- **Masalah:** Label seksi yang sama punya tiga implementasi dan padding berbeda-beda, dan tidak ada skala spacing di design kit (hanya `Radii`); 362 literal `EdgeInsets.*` tersebar di `lib/ui`.
- **Bukti:**
  ```dart
  // kit.dart
  const SectionLabel(this.label, {..., this.padding = const EdgeInsets.fromLTRB(4, 24, 4, 10)});
  // settings_screen.dart (_Header, duplikat SectionLabel)
  padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
  // accounts_screen.dart (_Header, duplikat lain)
  padding: EdgeInsets.fromLTRB(4, 24, 0, trailing == null ? 8 : 0),
  // home_shell.dart
  SectionLabel(tr(e.key), padding: const EdgeInsets.fromLTRB(2, 22, 2, 4)),
  // new_chat_sheet.dart
  SectionLabel(tr('Recent projects'), padding: EdgeInsets.fromLTRB(4, 20, 4, 8)),
  ```
- **Dampak:** Jarak antar-seksi bergeser 2–4 dp antar layar dan judul seksi bisa tidak sejajar dengan konten (2 vs 4 vs 20); perubahan desain harus menyentuh banyak layar. Ini sumber utama ketidakkonsistenan spacing di ~90 layar.
- **Perbaikan:** Tambah `Spacing` (mis. `xs 4, sm 8, md 12, lg 16, xl 24`) di `theme.dart`, dan satu `SectionHeader` (pakai `SectionLabel`) untuk SettingsHub/SettingsScreen/Accounts/Home. Ganti `_Header` duplikat.
- **Confidence:** High.

## UI-13

- **Severity:** Low
- **Lokasi:** `lib/ui/kit.dart:811-824`; pemakaian hanya `lib/ui/chat_screen.dart:758`, `:911`, `lib/ui/home_shell.dart:415`, `lib/ui/settings_hub.dart:206`; contoh tanpa batas lebar: `lib/ui/files_screen.dart:565-567`, `lib/ui/accounts_screen.dart:77`, `lib/ui/settings_screen.dart:41`
- **Masalah:** `ContentWidth` (kolom baca maks 720/760 dp untuk tablet) hanya dipakai 3 root; hampir semua layar lain (Files, Accounts, Models & providers, Git, Editor, Terminal, Sync, Backup) tetap full-width di tablet/landscape.
- **Bukti:**
  ```dart
  /// Keeps content to a readable width on a tablet, a foldable or a phone on its side ...
  class ContentWidth ...  // kit.dart:811-824
  ```
  ```dart
  // files_screen.dart
  child: Scaffold(
    appBar: AppBar(...),
    body: Column(children: [ _Breadcrumbs(...), ... ]),   // tanpa ContentWidth
  ```
  `grep -rn "ContentWidth(" lib/ui` → hanya `chat_screen` (2×), `home_shell`, `settings_hub`.
  Juga: `ChatScreen` memusatkan body 760 dp tetapi `AppBar` (judul & aksi) tetap selebar layar (`chat_screen.dart:696-756` vs `:758`), begitu pula `SettingsHub` (`:205-206`).
- **Dampak:** Di tablet/foldable baris file/akun selebar 1200+ dp (ikon di kiri, chevron di kanan berjauhan), sementara tab Home/Settings justru rapi 720 dp — layout terasa tidak satu aplikasi. Header di tablet juga terpisah ratusan dp dari kolom kontennya.
- **Perbaikan:** Bungkus body layar daftar dengan `ContentWidth` (atau `Scaffold` helper `WideScaffold`) dan selaraskan `AppBar` (title/actions) dengan lebar konten yang sama saat lebar > 720, atau set `centerTitle` di layar lebar.
- **Confidence:** High (struktur); Low untuk dampak (kosmetik tablet).

## UI-14

- **Severity:** Low
- **Lokasi:** `lib/ui/chat_screen.dart:1294`; `lib/ui/server_screen.dart:65`, `:378`, `:1025`, `:1432`; `lib/ui/files_screen.dart:737`, `:768`; `lib/ui/home_shell.dart:1180`
- **Masalah:** Nilai desain di-hardcode melewati token yang sudah ada di `theme.dart`: ukuran font judul ditimpa, radius ditulis angka, dan style chip menduplikasi `labelMedium`.
- **Bukti:**
  ```dart
  // chat_screen.dart:1294 — displaySmall (30) ditimpa 26, bukan headlineSmall (24) / token
  style: text.displaySmall?.copyWith(fontSize: 26),
  // server_screen.dart:65 — Radii.pill = 99
  borderRadius: BorderRadius.circular(99),
  // server_screen.dart:378/1025/1432 — Radii.md = 12
  borderRadius: BorderRadius.circular(12),
  // files_screen.dart:737 — label chip, padahal ChipTheme/labelMedium ada
  labelStyle: TextStyle(color: on ? p.inverse : p.text, fontSize: 12.5, fontWeight: FontWeight.w500),
  ```
  Skala radius resmi: `xs 4/sm 8/md 12/lg 18/xl 24/sheet 28/pill 99` (`theme.dart:344-354`). `grep "Radius.circular([0-9]"` → 10 lokasi; `grep "fontSize: [0-9]"` → 175 lokasi.
- **Dampak:** Perubahan skala tipografi/radius tidak menjangkau layar-layar ini; judul empty-state chat (26) tidak sama dengan judul tab lain (30) dan tidak mengikuti token mana pun. Sulit menjaga konsistensi saat layar bertambah.
- **Perbaikan:** Ganti `fontSize: 26` dengan `text.headlineSmall` (atau token baru `titleHero`), `Radius.circular(99/12)` dengan `Radii.pill/Radii.md`, dan style chip dengan `Theme.of(context).textTheme.labelMedium?.copyWith(...)`. Tambahkan lint/manual checklist untuk `fontSize:`/`Radius.circular(<angka>)` di `lib/ui` selain file monospace.
- **Confidence:** High.

---

## Diperiksa, tidak ada temuan (atau sudah ditangani dengan baik)

- **Token & tema:** kontras pasangan teks utama (`faint/bg` 5.35, `faint/surface` 4.92, `muted/surface` 5.81, `faint` dark 6.06, `danger` 5.21, `warning` 4.76, `success` 4.97) — semua ≥4.5:1. `onAccent`/`onDanger`/`accentText`/`readableOn` memilih tinta otomatis; status pill memakai `readableOn`. Tidak ada opsi OLED hitam murni, tetapi `Palette.dark` `#0B0B0D` konsisten (bukan cacat).
- **Komponen kit:** `PrimaryButton` (min 54, `Flexible`+`maxLines: 2`), `SurfaceCard`, `SettingsGroup/Row` (`subtitle maxLines: 2`), `Pill` (Flexible), `PillSegments` (mengukur label via `TextPainter` lalu menumpuk saat tidak muat — contoh perbaikan yang benar), `TapTarget` (48 dp), `showAppSheet` (`isScrollControlled` + `useSafeArea` + `SingleChildScrollView`), `BackLayer`/`PopScope`.
- **Golden yang diperiksa visual tanpa overflow/alignment rusak:** `chat_empty_light_id_x1.3_w320`, `chat_text_x2.0` (chip komposer "Mock" masih terbaca), `settings_text_x2.0_id`, `new_chat_sheet_light_id_x1.3_w320`, `files_sort_light_id_x1.3_w320`, `files_sort_dark_id`, `sheet_b-approval_narrow`, `dialog_undo_narrow`, `usage_account_light_id_x1.3_w320`, `turn_footer_outcome_light_id_x1.3_w320`, `markdown_table_light_id_x1.3_w320`, `plus_menu_light_en`/`_dark_id`, `approval_diff_light_id_x1.3_w320`, `model_sheet_marks_light_id_x1.3_w320`, `server_switch_light_id_x1.3_w320`, `verify_settings_dark_id`.
- **Responsif lain:** onboarding (`ui_layout_test.dart:125-145`) diuji 320×2.0, 780×340 landscape, id 1.3 — lolos; composer chat memakai `SafeArea(bottom)` dan `Scaffold` resize keyboard; sheet berisi `TextField` (`new_chat_sheet`, `deploy_sheet`, `accounts` host sheet, `git_screen`) semua menambah `MediaQuery.viewInsetsOf(context).bottom`; `ContentWidth` + `bubbleWidth` clamp 560 di chat.
- **Empty/loading/error:** tab Chats punya `ErrorNotice` + retry, Home "Recent" punya `ErrorNotice`, panel kosong punya teks; hanya tab Projects yang menelan error (UI-05).
- **Aksesibilitas layout:** `IconButton` di `lib/ui` semuanya punya `tooltip` (scan otomatis); `_NavItem`/`_CreateButton`/`_PillChip`/`_Chip`/`_RoundButton` memakai `Semantics` + 48 dp `TapTarget`; tab bar 52 dp. Satu pengecualian: tombol tutup tab terminal (UI-06).
- **i18n layout:** `PillSegments` menumpuk bila label terjemahan tidak muat; `tr()` dipakai konsisten untuk `Text` literal; satu kebocoran terdeteksi di menu Files (UI-04). `tr` onboarding mempertahankan `\n` yang disengaja (`i18n.dart:1467-1472`).
