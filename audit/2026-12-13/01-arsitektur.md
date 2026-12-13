# Audit Arsitektur & Struktur — GripHub AI Agent

- Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700`, branch `main`, audit READ-ONLY.
- Lingkup: modularitas, dependensi antar layer, coupling, dead code, duplikasi, konsistensi pola, batas tanggung jawab, siklus dependensi, god-object, organisasi folder.
- Di luar lingkup (tidak dinilai): secret, CVE/dependency, permission manifest, prompt injection, performa.

**Ringkasan:** 12 temuan — 0 Critical, 2 High, 5 Medium, 4 Low, 1 Info. Tidak ada siklus dependensi di `agent/src` (TypeScript), dan tidak ada impor `lib/agent -> lib/ui` (arah layer terjaga). Masalah utamanya adalah *god module/god class* di tiga titik (host, Integrations, AgentController), dua siklus dependensi Dart, dan duplikasi helper lintas layer.

---

## ARS-01
- **Severity:** High
- **Lokasi:** `agent/src/host.ts:2030`, `agent/src/host.ts:119-163`, `agent/src/host.ts:2038`
- **Masalah:** `host.ts` adalah god module: 3.334 baris, 81 fungsi top-level, 42 variabel `let` mutable di level modul, dan satu `handle()` sepanjang ±980 baris berisi 173 `case` perintah. Hampir semua state runtime (session, jobs, router, memory, subagent, container, preview, backup) hidup sebagai global modul, bukan objek/modul dengan batas jelas.
- **Bukti:**
  ```ts
  async function handle(cmd: Command): Promise<unknown> {   // :2030
      switch (cmd.type) {                                    // :2038
  ```
  ```ts
  let session: AgentSession | undefined;   // :121
  let integrations: Integrations;          // :122
  let container: Container;                // :123
  ```
- **Dampak:** Perubahan satu fitur menyentuh file yang sama dengan semua fitur lain; urutan inisialisasi global mudah rusak; unit test harus menyalakan seluruh host; sulit mengekstrak modul atau mengganti implementasi. Modul lain (`jobs.ts`, `router.ts`, dst.) hanya menjadi helper, sementara orkestrasi tetap terpusat di satu file.
- **Perbaikan:** Pecah `handle()` menjadi dispatcher per domain (mis. `commands/chat.ts`, `commands/git.ts`, `commands/backup.ts`) dengan registry `type -> handler`. Bungkus state global ke satu `AppContext`/`HostServices` yang di-inject (bukan `let` modul), lalu migrasikan domain satu per satu. Target antara: `host.ts` < 500 baris dan 0 `let` mutable di top-level.
- **Confidence:** Tinggi

## ARS-02
- **Severity:** High
- **Lokasi:** `agent/src/integrations.ts:351` (class 351–1702), `:656`, `:1102`, `:1176`, `:1526`
- **Masalah:** Class `Integrations` (≈1.350 baris, 33 method) menggabungkan tujuh tanggung jawab berbeda: pengaturan aplikasi, kredensial/search key, auth GitHub + device flow, repositori/clone, SSH host, Vercel, Cloudflare, deploy, dan CI watch. Ini god class dengan banyak alasan untuk berubah.
- **Bukti:**
  ```ts
  export class Integrations {                                                        // :351
  async githubLogin(token: string, grant?: GithubGrant & { clientId?: string }) {    // :656
  async deployPlan(target: string, dir: string, options: Record<string, any>) {      // :1526
  ```
- **Dampak:** Setiap integrasi baru menambah kondisi di file yang sama; test integrasi saling terkait; perubahan format settings berisiko ke alur auth/deploy. Batas tanggung jawab "akun" vs "settings" vs "deploy" tidak terlihat dari struktur.
- **Perbaikan:** Pecah menjadi `SettingsStore` (settings + DNS + search key), `GithubIntegration`, `SshHosts`, `DeployIntegration` (Vercel/Cloudflare/deploy/CI), dengan `Integrations` sebagai facade tipis yang mendelegasikan. Pindahkan `run/gitRun/walk` ke `process.ts`/`workspace.ts`.
- **Confidence:** Tinggi

## ARS-03
- **Severity:** Medium
- **Lokasi:** `lib/agent/agent_controller.dart:33`, `:429`, `:490`, `:755`, `:876`
- **Masalah:** `AgentController` adalah god object: 1.596 baris, ±136 anggota publik, dan sedikitnya 10 tanggung jawab (boot/lifecycle, transkrip & event, antrean offline, sesi/proyek, model/provider, jobs, subagent, memory, approval, notifikasi, vision, smart router). Delapan header seksi (`// Lifecycle`, `// Conversation`, dst.) menandai batas yang tidak pernah menjadi tipe/objek nyata.
- **Bukti:**
  ```dart
  class AgentController extends ChangeNotifier {   // :33
  Future<void> boot() async {                      // :429
  Future<bool> send(String text) async {           // :490
  ```
- **Dampak:** Seluruh UI bergantung pada satu `ChangeNotifier`; setiap perubahan memicu rebuild listener yang lebih luas dari kebutuhan; sulit menguji satu fitur tanpa menyalakan controller penuh; rawan konflik saat banyak fitur berubah bersamaan.
- **Perbaikan:** Ekstrak store per domain yang sudah ada benihnya (`Features`, `subagentStore`, `PlanStore`, `OfflinePromptStore`) menjadi objek mandiri yang di-inject; jadikan `AgentController` hanya koordinator tipis (boot + akses store). Pertahankan satu `Listenable` komposit untuk UI agar perubahan tidak besar.
- **Confidence:** Tinggi

## ARS-04
- **Severity:** Medium
- **Lokasi:** `lib/agent/agent_controller.dart:46`, `lib/agent/remote_mode.dart:22-24`, `:172`, `:431`
- **Masalah:** Siklus dependensi dua arah: `AgentController` membuat `RemoteMode`, dan `RemoteMode` menyimpan serta memanggil balik `AgentController`. Tidak ada antarmuka perantara, jadi keduanya tidak dapat dikonstruksi/diuji terpisah.
- **Bukti:**
  ```dart
  late final remote = RemoteMode(this);   // agent_controller.dart:46
  RemoteMode(this.agent);                // remote_mode.dart:22
  final AgentController agent;           // remote_mode.dart:24
  ```
- **Dampak:** `RemoteMode` mengakses `agent.client`, `agent.fs = RemoteFs(...)` (`:431`), dan `agent.restart()` (`:172`) — coupling ke seluruh controller, bukan hanya kebutuhan link/server. Perubahan pada controller berisiko memecahkan mode server dan sebaliknya.
- **Perbaikan:** Ubah `RemoteMode` agar bergantung pada `AgentClient` + callback sempit (`onRestart`, `setFs`) yang diberikan saat konstruksi, atau pindahkan kepemilikan `remote` ke lapisan di atas keduanya. Dengan begitu salah satu arah siklus hilang.
- **Confidence:** Tinggi

## ARS-05
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_screen.dart:28`, `lib/ui/panel_screen.dart:12`, `lib/ui/chat_extras.dart:34`, `lib/ui/tasks_screen.dart:8`, `lib/ui/message_views.dart:27`, `lib/ui/companion_screen.dart:11`, `lib/ui/read_only_chat.dart:6`
- **Masalah:** Tiga siklus impor antar layar UI: `chat_screen ⇄ panel_screen`; `chat_screen → chat_extras → tasks_screen → chat_screen`; dan `message_views → companion_screen → read_only_chat → message_views`. Siklus terjadi karena helper kecil (`PanelHandoff`, `LiveDot`, `isCompanionStep`, `hideCompanionPointer`) tidak diekstrak.
- **Bukti:**
  ```dart
  import 'panel_screen.dart' show PanelHandoff;   // chat_screen.dart:28
  import 'chat_screen.dart';                     // panel_screen.dart:12
  import 'tasks_screen.dart';                    // chat_extras.dart:34
  ```
- **Dampak:** Tidak ada hierarki komponen yang jelas; layar tidak dapat dipakai ulang/diuji terisolasi; perubahan pada satu layar berpotensi memicu impor melingkar baru dan memperlambat analisis/refactor.
- **Perbaikan:** Pindahkan model/helper bersama ke file netral: `panel_handoff.dart`, `companion_markers.dart` (untuk `LiveDot`, `isCompanionStep`, `hideCompanionPointer`), dan `attachment.dart` (model `Attachment`). Setelah itu layar hanya mengimpor widget anak satu arah.
- **Confidence:** Tinggi

## ARS-06
- **Severity:** Medium
- **Lokasi:** `android/.../BridgeActivity.kt:35`, `:168`; `AgentRuntime.kt:24`, `:60`, `:219`, `:276`
- **Masalah:** `BridgeActivity` (683 baris) mencampur lifecycle, registrasi kanal, dan satu `when (call.method)` dengan 35 cabang yang mencakup proses agent, share, download, clipboard, voice, companion, accessibility, panel, dan widget. `AgentRuntime` juga menggabungkan manajemen proses, ekstraksi aset, export CA, dan pembuatan symlink binary.
- **Bukti:**
  ```kotlin
  abstract class BridgeActivity : FlutterFragmentActivity() {   // :35
      when (call.method) {                                      // :168
  ```
- **Dampak:** Kelas dasar Android sulit diuji dan berisiko tinggi saat diubah; bug pada satu kanal (mis. clipboard) berada di file yang sama dengan kontrol proses agent. Pemisahan antara "jembatan Flutter" dan "runtime proses" tidak tegas meski `AgentRuntime` sudah ada.
- **Perbaikan:** Pecah handler kanal menjadi objek per domain (`AgentChannel`, `ShareChannel`, `CompanionChannel`, `PanelChannel`) yang didaftarkan dari `BridgeActivity`; pindahkan ekstraksi aset + CA + symlink dari `AgentRuntime` ke `RuntimeInstaller`/`Toolchain`.
- **Confidence:** Tinggi

## ARS-07
- **Severity:** Medium
- **Lokasi:** `lib/agent/agent_backend.dart:43`, `lib/agent/agent_client.dart:58`, `lib/agent/companion.dart:18`, `lib/agent/widget_sync.dart:49`, `lib/ui/companion_screen.dart:106`, `lib/ui/app_lock.dart:40`
- **Masalah:** Nama kanal `griphub/agent` dideklarasikan ulang di lima tempat, dan dua file UI memanggil `MethodChannel` langsung sehingga melewati abstraksi `AgentBackend`/`AgentClient`. Akibatnya `setSecure`, `a11yStatus`, dan `a11yOpenSettings` tidak dapat di-fake lewat backend pada test.
- **Bukti:**
  ```dart
  static const method = MethodChannel('griphub/agent');   // agent_backend.dart:43
  static const _method = MethodChannel('griphub/agent');  // companion_screen.dart:106
  const MethodChannel('griphub/agent')                    // app_lock.dart:40
  ```
- **Dampak:** Abstraksi backend yang dinyatakan untuk testability (`AgentBackend`) bocor; rename kanal harus menyentuh 5 file; test UI tidak mencakup jalur nyata untuk app lock/accessibility.
- **Perbaikan:** Jadikan satu konstanta (`PlatformChannels.agent`) dan pindahkan `setSecure`/`a11y*` ke method `AgentClient` (yang sudah memiliki `_method`). UI hanya memanggil client/controller, bukan kanal.
- **Confidence:** Tinggi

## ARS-08
- **Severity:** Low
- **Lokasi:** `lib/agent/updater.dart:349`, `lib/ui/transfer_dialog.dart:29`, `lib/ui/box_screen.dart:18`, `lib/ui/files_screen.dart:69`; `lib/ui/subagent_settings_screen.dart:24`, `lib/ui/image_settings_screen.dart:24`, `lib/ui/image_tool_card.dart:174`; `lib/agent/agent_fs.dart:288/315` vs `lib/ui/files_screen.dart:51/67`; `lib/agent/remote_mode.dart:402` vs `lib/ui/auto_backup.dart:289`
- **Masalah:** Logika utilitas yang sama disalin ke banyak file: format ukuran byte 4 kali dengan ambang/desimal berbeda, format kredit 3 kali identik, `baseName`/`joinPath` 2 kali, generator kunci hex 32-byte 2 kali identik, dan aturan ekstensi gambar 4 kali dengan isi berbeda.
- **Bukti:**
  ```dart
  String formatBytes(int bytes) {   // updater.dart:349
  String _size(int bytes) {         // transfer_dialog.dart:29
  String _formatSize(int bytes) {   // files_screen.dart:69
  ```
- **Dampak:** Tampilan ukuran/kredit tidak konsisten antar layar; penambahan format gambar baru harus diubah di 4 tempat; perbaikan bug pada satu salinan tidak menjalar ke salinan lain.
- **Perbaikan:** Satukan ke `lib/ui/format.dart` (ukuran, kredit, waktu) dan `lib/agent/path_utils.dart` (baseName/joinPath), lalu ganti semua salinan. Untuk gambar, pakai satu `imageTypes` bersama di layer agent.
- **Confidence:** Tinggi

## ARS-09
- **Severity:** Low
- **Lokasi:** `lib/agent/agent_fs.dart:303`; `agent/src/visiontranslate.ts:22`
- **Masalah:** Dead code: `freeCopyPath()` dideklarasikan publik tetapi tidak pernah dipanggil di `lib/`, `test/`, `agent/`, maupun skrip. Tipe `VisionMode` juga diekspor tetapi tidak direferensikan di mana pun.
- **Bukti:**
  ```dart
  Future<String> freeCopyPath(AgentFs fs, String path) async {   // agent_fs.dart:303
  ```
  ```ts
  export type VisionMode = "auto" | "ask" | "off";   // visiontranslate.ts:22
  ```
- **Dampak:** Permukaan API palsu; pembaca mengira fitur "copy with free name" ada padahal tidak dipakai; menambah beban pemeliharaan/analisis.
- **Perbaikan:** Hapus `freeCopyPath` dan `VisionMode`, atau jika memang direncanakan, gunakan pada alur copy/rename dan tambahkan test. Verifikasi dengan `flutter analyze`/`tsc --noUnusedLocals` bila toolchain tersedia.
- **Confidence:** Tinggi

## ARS-10
- **Severity:** Low
- **Lokasi:** `android/.../Notifications.kt:29-36`; `lib/ui/i18n.dart:8`
- **Masalah:** Lokalisasi punya dua sumber kebenaran: Dart `i18n.dart` (1.942 kunci) dan Kotlin `Notifications.t()` dengan 53 pasangan string Inggris/Indonesia yang dibaca dari `ui.json`. String notifikasi tidak melalui `tr()`/kunci i18n.
- **Bukti:**
  ```kotlin
  fun t(context: Context, en: String, id: String) = if (indonesian(context)) id else en   // :36
  ```
  ```dart
  String tr(String en) => Appearance.instance.language == 'id' ? (_id[en] ?? en) : en;   // i18n.dart:8
  ```
- **Dampak:** String baru harus ditambahkan di dua tempat dengan format berbeda; tidak ada test yang menjamin keduanya sinkron; istilah bisa berbeda antara notifikasi dan UI.
- **Perbaikan:** Kirim teks notifikasi jadi dari Dart (sudah berbahasa aplikasi) atau pindahkan pasangan string Kotlin ke resource tunggal yang di-generate dari i18n; minimal tambahkan test parity kunci yang dipakai notifikasi.
- **Confidence:** Tinggi

## ARS-11
- **Severity:** Low
- **Lokasi:** `lib/ui/message_views.dart` (1.978 baris, 32 class), `lib/ui/home_shell.dart` (1.954 baris, 23 class), `lib/ui/chat_extras.dart` (1.501 baris, 19 class)
- **Masalah:** Folder `lib/ui` berisi 83 file datar tanpa pengelompokan fitur, dan beberapa file menjadi "gudang widget" yang mencampur model, layar, komponen, dan dialog yang tidak berhubungan. Contoh: `message_views.dart` memuat bubble pesan, markdown, code block, thinking, tool call, compaction, job, notice, dan error.
- **Bukti:**
  ```dart
  class UserMessageView extends StatelessWidget {   // message_views.dart:36
  class TurnCostSheet extends StatelessWidget {     // :809
  class ToolCallView extends StatefulWidget {       // :1240
  ```
- **Dampak:** Sulit menemukan kode dan menetapkan ownership; konflik merge meningkat; daur hidup widget yang berbeda tercampur dalam satu file; tidak ada batas fitur untuk refactor.
- **Perbaikan:** Kelompokkan `lib/ui` per fitur (`chat/`, `settings/`, `files/`, `server/`, `widgets/`) dan pecah file gudang: `message/` (user/assistant/tool/notice/job), `markdown/`, `composer/`. Pindahkan model seperti `Attachment` keluar dari file widget.
- **Confidence:** Sedang

## ARS-12
- **Severity:** Info
- **Lokasi:** `lib/agent/updater.dart:66`, `lib/agent/panel.dart:7`, `lib/agent/companion.dart:16`, `lib/agent/sent_attachments.dart:34`, `lib/agent/drafts.dart:13`, `lib/agent/offline_prompts.dart:72`, `lib/agent/todos.dart:147`, `lib/ui/theme.dart:205`, `lib/ui/predictive_back.dart:26`
- **Masalah:** Pola kepemilikan state tidak konsisten: sebagian layanan di-inject lewat konstruktor (`AgentController`, `Features`, `Integrations`), sebagian menjadi singleton global (`*.instance`) dengan konstruktor privat.
- **Bukti:**
  ```dart
  late final remote = RemoteMode(this);        // agent_controller.dart:46
  static final instance = Updater._();         // updater.dart:66
  static final instance = PanelState._();      // panel.dart:7
  ```
- **Dampak:** Dependensi tersembunyi pada singleton menyulitkan test paralel dan penggantian implementasi; tidak jelas kapan sebuah layanan harus singleton versus di-inject. Dampaknya saat ini kecil karena singleton dipakai untuk store global, tetapi menjadi preseden yang bercampur.
- **Perbaikan:** Tetapkan aturan tertulis: store global boleh singleton, layanan yang berinteraksi dengan host/platform harus di-inject. Migrasikan `Updater`/`PanelState`/`ScreenCompanion` ke akses lewat `AgentController` atau provider eksplisit bila disentuh berikutnya.
- **Confidence:** Sedang

---

## Yang diperiksa dan hasilnya

- **Grafik impor Dart (`lib/`):** 5 siklus ditemukan (dirangkum di ARS-04/ARS-05); sisanya asiklik.
- **Grafik impor TypeScript (`agent/src/`):** 0 siklus; arah dependensi konsisten menuju helper (`state.ts`, `secure.ts`, `guard.ts`, `integrations.ts`).
- **Arah layer:** tidak ada `lib/agent -> lib/ui`; tidak ada `lib/ui -> agent/src` langsung. `lib/ui` hanya memakai `lib/agent` (64 file).
- **File yatim:** semua file Dart di `lib/` dapat dijangkau dari `main.dart` atau test (tidak ada file yang tidak pernah diimpor).
- **God object/file:** `host.ts` (3.334), `Integrations` (1.813), `AgentController` (1.596), `BridgeActivity` (683), `message_views.dart` (1.978), `home_shell.dart` (1.954), `chat_extras.dart` (1.501).
- **Duplikasi nyata (bukan sekadar mirip):** format byte (4 salinan), format kredit (3 salinan identik), `baseName`/`joinPath` (2 salinan), kunci hex 32-byte (2 salinan identik), aturan ekstensi gambar (4 himpunan), `_InfoRow` (3 varian).
- **Dead code:** `freeCopyPath` (0 call site), `VisionMode` (0 referensi).
- **Konsistensi pola:** singleton vs constructor injection (ARS-12); kanal platform dideklarasikan 5 kali (ARS-07).
- **Tidak ditemukan:** `TODO/FIXME/HACK`, `@Deprecated` produk (hanya `@Deprecated("Deprecated in Java")` di override Android), atau file uji yang mengimpor `agent/src` secara melawan arah.
- **Batasan metode:** toolchain Flutter/Dart tidak tersedia di environment ini, jadi `flutter analyze` tidak dijalankan; temuan deduplikasi/import diverifikasi dengan pembacaan kode dan skrip statis. Klaim perilaku dinamis (mis. dampak test) ditandai sebagai analisis struktural.
