# 05 — Android Manifest & Permission Audit

- Repo: `/tmp/opencode/griphub-audit`
- HEAD: `9f6c700` (Release v1.0.137)
- Mode: READ-ONLY (tidak ada perubahan pada repo)
- Lingkup: manifest & permission, exported component, NSC/cleartext, backup, signing, R8, Play policy. **Tidak** termasuk CVE dependency, secrets, prompt injection, kualitas UI.

**Ringkasan:** tidak bersih. 1 temuan High (release bisa ditandatangani dengan debug key), 3 Medium (install APK tanpa digest wajib, `MANAGE_EXTERNAL_STORAGE` di flavor `full`, layanan aksesibilitas/media-projection/overlay tetap ada di flavor `play`), sisanya Low/Info.

---

## AND-01

- **Severity:** High
- **Lokasi:** `android/app/build.gradle.kts:72-76` (fallback di baris 74); komentar niat di baris 9-10
- **Masalah:** Build `release` memakai debug keystore bila `android/key.properties` tidak ada. Tidak ada kegagalan build, tidak ada peringatan — artefak release tetap dihasilkan dan bisa diunggah/dibagikan.
- **Bukti:**
  ```kotlin
  // build.gradle.kts:9-10
  // Release signing comes from android/key.properties (not in git). Without it, release builds fall back to the
  // debug key so contributors can still build.
  // build.gradle.kts:72-76
  buildTypes {
      release {
          signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
      }
  }
  ```
- **Dampak:** Debug keystore (`~/.android/debug.keystore`, password `android`, alias `androiddebugkey`) bersifat publik dan dapat dibuat siapa pun. Jika APK release yang beredar ditandatangani debug key, penyerang bisa menandatangani APK berbahaya dengan sertifikat identik; Android hanya membandingkan sertifikat penandatangan, sehingga update jahat bisa dipasang di atas aplikasi sah (di flavor `full` yang memang mendukung self-update). Play Console juga akan menolak atau menolak update berikutnya karena sertifikat berubah.
- **Perbaikan:** Hentikan fallback. Gunakan `signingConfig = signingConfigs.findByName("release")` dan tambahkan `require(keyProperties.isNotEmpty()) { ... }` untuk build release, atau minimal `throw GradleException` saat release tanpa `key.properties`; pisahkan build debug/`full` lokal ke build type tersendiri.
- **Confidence:** High (kode terbaca langsung; hanya perlu verifikasi artefak rilis mana yang benar-benar dipublikasikan).

---

## AND-02

- **Severity:** Medium
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:17`; `android/app/src/main/kotlin/id/griphub/agent/Updater.kt:181-201` (cek digest di 185-189); `lib/agent/updater.dart:191`
- **Masalah:** Alur self-update (`REQUEST_INSTALL_PACKAGES`) menginstal APK hasil unduhan tanpa verifikasi integritas bila digest tidak tersedia. Pemeriksaan SHA-256 bersifat opsional: `if (!expected.isNullOrEmpty() && ...)`.
- **Bukti:**
  ```kotlin
  // Updater.kt:185-189
  val expected = prefs.getString("sha256", null)
  if (!expected.isNullOrEmpty() && sha256(file) != expected) {
      clear(context)
      return "corrupt"
  }
  // Updater.kt:194-199
  val uri = FileProvider.getUriForFile(context, "id.griphub.agent.files", file)
  context.startActivity(Intent(Intent.ACTION_VIEW)
      .setDataAndType(uri, "application/vnd.android.package-archive") ...)
  ```
  ```dart
  // lib/agent/updater.dart:191
  sha256: digest != null && digest.startsWith('sha256:') ? digest.substring(7) : null,
  ```
  Digest berasal dari field `asset['digest']` GitHub Releases, yang bisa `null` (rilis lama / API berubah), dan tidak ada penolakan unduhan bila `sha256 == null`.
- **Dampak:** Bila digest kosong, APK apa pun yang berada di path unduhan (mis. file tertimpa, sisa unduhan lain, atau URL aset yang diganti di sisi rilis) akan dipasang lewat izin `REQUEST_INSTALL_PACKAGES` tanpa pemeriksaan. Izin ini adalah permukaan serangan paling sensitif di manifest.
- **Perbaikan:** Wajibkan digest: `requireNotNull(sha256)` di handler `download`/`install` dan tolak instalasi (`"missing_digest"`) bila kosong; verifikasi signature APK terhadap sertifikat aplikasi sendiri (`PackageManager.getPackageArchiveInfo` + `signingInfo`) sebelum `ACTION_VIEW`; batasi skema URL ke `https`.
- **Confidence:** High untuk perilaku kode; Medium untuk eksploitabilitas praktis (butuh file di direktori unduhan atau kompromi aset rilis).

---

## AND-03

- **Severity:** Medium
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:12-13`; penghapusan hanya di `android/app/src/play/AndroidManifest.xml:6`
- **Masalah:** `MANAGE_EXTERNAL_STORAGE` (All files access) dideklarasikan di manifest utama, jadi ikut ke flavor `full`. Izin ini memberi akses baca/tulis hampir seluruh penyimpanan bersama dan merupakan izin yang sangat dibatasi Google Play.
- **Bukti:**
  ```xml
  <!-- main/AndroidManifest.xml:12-13 -->
  <!-- Lets sessions work in folders on shared storage (Download, Documents...). -->
  <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>
  ```
  ```xml
  <!-- play/AndroidManifest.xml:6 -->
  <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" tools:node="remove"/>
  ```
  Tidak ada gate lain: `storageAccessDeclared()` hanya membaca hasil merge manifest (`BridgeActivity.kt:649-654`) dan `requestStorageAccess` langsung membuka `ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION` (`BridgeActivity.kt:252-261`).
- **Dampak:** (a) Permukaan data luas: agent lokal (yang menjalankan kode/perintah) dapat membaca/menulis file pengguna di luar sandbox, termasuk dokumen, unduhan, dan proyek lain. (b) Risiko kebijakan Play: bila AAB flavor `full` (atau universal yang tidak menghapus izin ini) pernah diunggah, peninjauan akan menolak karena aplikasi bukan file manager. (c) Tidak ada penjelasan justifikasi yang dapat diaudit di manifest.
- **Perbaikan:** Pindahkan izin ke manifest sumber khusus flavor `full` (`src/full/AndroidManifest.xml`) alih-alih manifest utama, sehingga build `play` tidak pernah membawanya secara tidak sengaja; pertimbangkan SAF (`ACTION_OPEN_DOCUMENT_TREE`) untuk kebutuhan folder; dokumentasikan justifikasi Play.
- **Confidence:** High (manifest & merge jelas); dampak kebijakan perlu verifikasi saat submit.

---

## AND-04

- **Severity:** Medium
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:153-184` (mediaProjection, accessibility, `specialUse` services); `android/app/src/main/res/xml/companion_accessibility.xml:4-11`; flavor `play` hanya menghapus 2 izin (`play/AndroidManifest.xml:6,8`)
- **Masalah:** Flavor `play` hanya menghapus `MANAGE_EXTERNAL_STORAGE` dan `REQUEST_INSTALL_PACKAGES`; `SYSTEM_ALERT_WINDOW`, `CAMERA`, `FOREGROUND_SERVICE_MEDIA_PROJECTION`, layanan aksesibilitas pembaca layar, dan dua FGS `specialUse` tetap ada di kedua flavor tanpa pembeda.
- **Bukti:**
  ```xml
  <!-- main/AndroidManifest.xml:159-168 -->
  <service android:name=".CompanionAccessibilityService" android:exported="false"
      android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">
      <intent-filter><action android:name="android.accessibilityservice.AccessibilityService"/></intent-filter>
  ```
  ```xml
  <!-- main/res/xml/companion_accessibility.xml:6-10 -->
  android:accessibilityEventTypes="typeWindowStateChanged"
  android:accessibilityFlags="flagDefault|flagRetrieveInteractiveWindows"
  android:canRetrieveWindowContent="true"
  ```
  ```xml
  <!-- main/AndroidManifest.xml:169-184 -->
  <service android:name=".BubbleService" ... android:foregroundServiceType="specialUse">
  <service android:name=".AgentService"  ... android:foregroundServiceType="specialUse">
  ```
- **Dampak:** (a) Kebijakan Play: AccessibilityService hanya boleh dipakai untuk membantu disabilitas; pemakaian untuk "AI membaca layar" berisiko ditolak/di-suspend, dan Play mewajibkan deklarasi serta justifikasi untuk `specialUse` FGS dan overlay. (b) Bila disetujui, `flagRetrieveInteractiveWindows` + `canRetrieveWindowContent` membaca isi semua jendela aplikasi lain (pinjaman OTP, chat, dokumen) setiap kali companion meminta; kode memang mengecualikan field password (`Companion.kt:441-455`) tetapi tidak membatasi `packageNames`.
- **Perbaikan:** Pisahkan fitur companion/overlay ke flavor `full`-only (atau feature module) sehingga build Play tidak mendeklarasikannya; tambahkan `android:packageNames` allowlist bila memungkinkan; siapkan deklarasi Play (AccessibilityService + `specialUse` FGS subtype) dan jelaskan consent per sesi.
- **Confidence:** Medium (konfigurasi pasti; tingkat risiko kebijakan perlu verifikasi dengan kebijakan Play terbaru).

---

## AND-05

- **Severity:** Low
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:137-142`; `android/app/src/main/kotlin/id/griphub/agent/Updater.kt:224-247`
- **Masalah:** `UpdateReceiver` diekspor tanpa `android:permission` dan menerima `DOWNLOAD_COMPLETE` dari pengirim mana pun. Satu-satunya penjaga adalah pencocokan `download id` yang tersimpan, dan ID DownloadManager bersifat bilangan kecil/berurutan sehingga mudah ditebak.
- **Bukti:**
  ```xml
  <receiver android:name=".UpdateReceiver" android:exported="true">
      <intent-filter><action android:name="android.intent.action.DOWNLOAD_COMPLETE"/></intent-filter>
  </receiver>
  ```
  ```kotlin
  // Updater.kt:224-227
  fun onDownloadComplete(context: Context, id: Long) {
      val prefs = prefs(context)
      if (id != prefs.getLong("id", -1)) return
  ```
- **Dampak:** Aplikasi lain dapat memicu notifikasi "update siap dipasang" palsu (dengan `launch` map ber-token internal, jadi tombolnya berfungsi) saat ada unduhan tertunda. Tidak ada eksekusi/instalasi otomatis, tetapi bisa dipakai untuk menipu pengguna agar membuka alur update/instal.
- **Perbaikan:** Tambahkan `android:permission` signature-level khusus app (mis. `id.griphub.agent.permission.INTERNAL`) pada receiver dan kirim broadcast internal dengan izin itu; atau jadikan `exported="false"` dan andalkan `DownloadManager` query saat app dibuka; tetap pertahankan cek ID (sudah ada).
- **Confidence:** High untuk konfigurasi; dampak praktis rendah.

---

## AND-06

- **Severity:** Low
- **Lokasi:** `android/app/build.gradle.kts:72-76`; tidak ada `proguard-rules.pro` di repo
- **Masalah:** Build `release` tidak mengaktifkan R8/minify/shrink dan tidak punya aturan ProGuard. `buildTypes.release` hanya menyetel `signingConfig`.
- **Bukti:**
  ```kotlin
  buildTypes {
      release {
          signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
      }
  }
  ```
  `grep -rn "minifyEnabled|isMinifyEnabled|proguard|shrinkResources" android/` → tidak ada hasil; `find . -name "proguard*"` → kosong. (Catatan: Flutter umumnya meng-obfuscate Dart lewat `--obfuscate`, tetapi itu tidak diatur di repo.)
- **Dampak:** Kode Kotlin (nama kelas kanal MethodChannel, string aksi internal seperti `id.griphub.agent.PANEL`, `griphub/updater`, endpoint, dsb.) tetap mudah dibaca dari APK, mempermudah pemetaan permukaan serangan. Bukan kerentanan langsung.
- **Perbaikan:** Aktifkan `isMinifyEnabled = true`, `isShrinkResources = true` dengan `proguard-rules.pro` yang meng-keep kelas yang dipakai refleksi/Flutter plugin, dan dokumentasikan `--obfuscate --split-debug-info` untuk build rilis.
- **Confidence:** High (konfigurasi); dampak Low.

---

## AND-07

- **Severity:** Low
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:76-89`; `android/app/src/main/kotlin/id/griphub/agent/Panel.kt:205-237` (khususnya 227-235), `Panel.kt:189`
- **Masalah:** `ProcessTextActivity` diekspor dan dapat dipanggil aplikasi mana pun dengan `ACTION_PROCESS_TEXT`. Ia meneruskan hasil ke `PanelActivity` dengan `FLAG_ACTIVITY_FORWARD_RESULT`, sehingga jawaban asisten dikembalikan ke *pemanggil*, dan tidak ada pembatas ukuran teks masuk maupun rate limit.
- **Bukti:**
  ```kotlin
  // Panel.kt:227-235
  val own = callingPackage == packageName
  if (!own && Overlay.allowed(this)) {
      startActivity(selection.setClass(this, PanelActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_FORWARD_RESULT))
  } else { ... }
  ```
  ```kotlin
  // Panel.kt:185-190
  "panelReplaceText" -> { ... setResult(RESULT_OK, Intent().putExtra(Intent.EXTRA_PROCESS_TEXT, arguments as? String ?: ""))
  ```
  Validasi yang ada: hanya `ACTION_PROCESS_TEXT`, hanya `EXTRA_PROCESS_TEXT`, intent baru tanpa extra lain (`Panel.kt:210-224`) — bagus, tapi tidak ada batas panjang `text`.
- **Dampak:** (a) Aplikasi lain dapat memakai kuota/kredit pengguna untuk menjalankan asisten dan menerima output-nya sebagai result (di luar model UX "pilih teks lalu Tanya GripHub"); (b) `EXTRA_PROCESS_TEXT` ~500 KB dapat menyebabkan `TransactionTooLargeException` saat diteruskan (DoS ringan, tetapi tetap butuh aksi foreground). `ShareActivity` (`Panel.kt:244-286`) punya validasi serupa dan membatasi stream ke `content://` bukan milik sendiri — baik — namun `EXTRA_TEXT` juga tanpa batas.
- **Perbaikan:** Batasi panjang `text` (mis. 64 KB) dan tolak lebih; tambahkan throttle per `callingPackage`; pertimbangkan `android:permission` custom atau verifikasi `callingActivity` untuk panel-result.
- **Confidence:** Medium (perilaku kode jelas; apakah panel benar-benar mengembalikan output otomatis perlu verifikasi di Dart `panel_selection`).

---

## AND-08

- **Severity:** Low
- **Lokasi:** `android/app/src/main/kotlin/id/griphub/agent/BridgeActivity.kt:103-111`, `310-318`; tidak ada `filterTouchesWhenObscured` di seluruh repo
- **Masalah:** Tidak ada proteksi tapjacking (`android:filterTouchesWhenObscured` / `setFilterTouchesWhenObscured`) pada activity mana pun, termasuk panel yang menampilkan tombol aksi agent (persetujuan tool, kirim, instal update). Aplikasi ini sendiri memakai overlay (`SYSTEM_ALERT_WINDOW`) dan mengizinkan window lain di atasnya.
- **Bukti:**
  ```kotlin
  // BridgeActivity.kt:310-317
  "setSecure" -> {
      secure = call.arguments as? Boolean == true
      if (secure) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE) else window.clearFlags(...)
  ```
  `grep -rn "filterTouchesWhenObscured" .` → tidak ada hasil.
- **Dampak:** Aplikasi lain dengan izin overlay dapat menutupi tombol persetujuan/kirim dengan UI transparan dan meneruskan tap (klasik tapjacking), sehingga aksi sensitif (menyetujui perintah agent, mengirim pesan, memulai instalasi) dapat dipicu tanpa niat pengguna. Android 12+ membatasi opacity overlay penuh, tetapi tidak menghapus risiko sepenuhnya.
- **Perbaikan:** Set `android:filterTouchesWhenObscured="true"` pada `MainActivity`, `PanelActivity`, `ShareActivity`, `ProcessTextActivity` (atau `window.setFilterTouchesWhenObscured(true)`), dan untuk dialog persetujuan periksa `MotionEvent.FLAG_WINDOW_IS_OBSCURED` sebelum menerima tap.
- **Confidence:** Medium (tidak ada mitigasi di kode; eksploitabilitas bergantung pada UI persetujuan yang perlu verifikasi).

---

## AND-09

- **Severity:** Low
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:7`; tidak ada `<uses-feature>` di manifest mana pun
- **Masalah:** `CAMERA` dideklarasikan (dipakai `image_picker` untuk `ImageSource.camera`, lihat `lib/ui/chat_extras.dart:258-259`) tetapi tidak ada `<uses-feature android:name="android.hardware.camera" android:required="false"/>`. Deklarasi izin CAMERA secara implisit menandai fitur kamera sebagai *required*.
- **Bukti:**
  ```xml
  <uses-permission android:name="android.permission.CAMERA"/>
  ```
  `grep -rn "uses-feature" android/` → kosong.
- **Dampak:** Perangkat tanpa kamera (emulator/tablet/Chromebook tertentu) tersaring dari Play; juga tidak ada justifikasi eksplisit untuk peninjau Play. Bukan kerentanan keamanan, tetapi kesalahan konfigurasi manifest yang berdampak distribusi.
- **Perbaikan:** Tambahkan `<uses-feature android:name="android.hardware.camera" android:required="false"/>` dan (bila perlu) `android.hardware.camera.autofocus` required=false.
- **Confidence:** High.

---

## AND-10

- **Severity:** Low
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:19-25` (baris 21)
- **Masalah:** `allowBackup="false"` sudah diset, tetapi tidak ada `android:dataExtractionRules` (Android 12+) maupun `android:fullBackupContent`. Tidak ada aturan eksplisit untuk device-to-device transfer, dan tidak ada dokumentasi mengapa data agent tidak boleh ikut transfer.
- **Bukti:**
  ```xml
  <application
      android:label="GripHub AI Agent"
      android:allowBackup="false"
      android:networkSecurityConfig="@xml/network_security_config"
      android:extractNativeLibs="true"
  ```
  `grep -rn "dataExtractionRules|fullBackupContent" android/` → kosong.
- **Dampak:** Bergantung pada implementasi OEM, `allowBackup="false"` umumnya mematikan cloud backup; perilaku D2D di beberapa perangkat/OEM bisa berbeda. Jika suatu saat `allowBackup` diubah atau ada manifest library yang meng-override, sesi chat, token, dan kunci store (`SecureKey`) bisa ikut tersalin tanpa aturan pengecualian.
- **Perbaikan:** Tambahkan `android:dataExtractionRules="@xml/data_extraction_rules"` (cloud-backup & device-transfer `disableIfNoEncryptionCapabilities`/exclude `files/sessions`, `shared_prefs`, `no_backup`) plus `android:fullBackupContent="false"` untuk API lama. **Perlu verifikasi** perilaku D2D pada target OEM.
- **Confidence:** Medium (konfigurasi pasti; dampak bergantung OEM/versi).

---

## AND-11

- **Severity:** Low
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:33-61`; `android/app/src/main/kotlin/id/griphub/agent/BridgeActivity.kt:517-527`; `android/app/src/main/kotlin/id/griphub/agent/MainActivity.kt:5-11`
- **Masalah:** `MainActivity` diekspor (perlu untuk launcher + `SEND_MULTIPLE`, dan itu wajar), tetapi ia juga memproses aksi internal non-publik tanpa autentikasi: `id.griphub.agent.NEW_CHAT`, `id.griphub.agent.VOICE`, `id.griphub.agent.UPDATE`. Hanya `ACTION_OPEN` yang dijaga token per-instal (`Notifications.launchOf`).
- **Bukti:**
  ```kotlin
  // BridgeActivity.kt:518-522
  val launch: Map<String, Any?> = when (intent?.action) {
      MainActivity.ACTION_NEW_CHAT -> mapOf("action" to "new_chat")
      MainActivity.ACTION_VOICE -> mapOf("action" to "voice")
      MainActivity.ACTION_UPDATE -> mapOf("action" to "update")
      MainActivity.ACTION_OPEN -> Notifications.launchOf(this, intent) ?: return
  ```
  `ACTION_VOICE` di Dart memulai sesi baru dan langsung `listen: true` (`lib/ui/home_shell.dart:327-329`), `ACTION_UPDATE` membuka update sheet (`home_shell.dart:314-315`).
- **Dampak:** Aplikasi lain dapat membuka app ke mode mikrofon/voice, memulai chat baru, atau memunculkan sheet update tanpa aksi pengguna (tetap butuh activity masuk foreground; Android 10+ membatasi background launch). Tidak ada aksi destruktif, tetapi aksi "voice" dapat memicu perekaman suara lewat recognizer jika pengguna tidak waspada.
- **Perbaikan:** Pindahkan aksi internal ke komponen non-exported (mis. `Intent` eksplisit ke activity internal) atau wajibkan token/`callingPackage == packageName` untuk `NEW_CHAT`/`VOICE`/`UPDATE` seperti `ACTION_OPEN`; sisakan hanya `MAIN/LAUNCHER` + `SEND_MULTIPLE` untuk publik.
- **Confidence:** High untuk konfigurasi; dampak praktis Low karena butuh foreground.

---

## AND-12

- **Severity:** Info
- **Lokasi:** `android/app/src/main/kotlin/id/griphub/agent/BridgeActivity.kt:104-106`, `309-318` (`setSecure`); tidak ada `FLAG_SECURE` default di manifest/activity
- **Masalah:** `FLAG_SECURE` hanya dipasang saat app lock diaktifkan (`secure` flag dari Dart, `setSecure`). Tanpa app lock, layar chat (yang memuat isi percakapan, path proyek, kredensial yang tercetak di output tool) tetap bisa di-screenshot dan muncul di thumbnail Recents.
- **Bukti:**
  ```kotlin
  // BridgeActivity.kt:104-106
  // App lock is on for the engine, so for this window too ...
  if (secure) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
  ```
- **Dampak:** Kebocoran informasi visual lewat screenshot/Recents/preview task pada perangkat yang dipakai bersama atau saat screen sharing. Bukan permission/manifest murni, tetapi termasuk item "FLAG_SECURE untuk layar sensitif".
- **Perbaikan:** Terapkan FLAG_SECURE secara default untuk layar chat/terminal/secret, atau sediakan opsi "selalu lindungi" yang terpisah dari app lock.
- **Confidence:** High (perilaku kode); relevansi risiko perlu verifikasi produk.

---

## AND-13

- **Severity:** Info
- **Lokasi:** `android/app/build.gradle.kts:36`; `android/app/build.gradle.kts:18`
- **Masalah:** `targetSdk` (dan `compileSdk`) tidak dipatok, melainkan diambil dari Flutter SDK (`flutter.targetSdkVersion`). Nilai efektif tidak dapat dipastikan dari repo karena `android/local.properties` tidak ada di checkout ini.
- **Bukti:**
  ```kotlin
  compileSdk = flutter.compileSdkVersion
  ...
  targetSdk = flutter.targetSdkVersion
  ```
- **Dampak:** Perilaku runtime sensitif (pembatasan FGS Android 14/15, media projection per sesi, background activity launch, scoped storage) berubah diam-diam saat Flutter di-upgrade, tanpa perubahan yang terlihat di diff aplikasi. Tidak bisa dinilai apakah targetSdk sudah memenuhi requirement Play terbaru.
- **Perbaikan:** Patok `targetSdk`/`compileSdk` secara eksplisit (dengan komentar alasan) agar upgrade Flutter tidak mengubah semantik izin/FGS tanpa disadari. **Perlu verifikasi** nilai efektif pada build CI.
- **Confidence:** Medium.

---

## AND-14

- **Severity:** Info
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:23`; `android/app/build.gradle.kts:45-51`
- **Masalah:** `android:extractNativeLibs="true"` + `packaging.jniLibs.useLegacyPackaging = true` membuat native lib diekstrak ke direktori aplikasi, bukan di-*map* langsung dari APK. Ini disengaja karena binary agent di-`exec` dari `nativeLibraryDir`.
- **Bukti:**
  ```xml
  android:extractNativeLibs="true"
  ```
  ```kotlin
  // build.gradle.kts:45-51
  // Binaries in jniLibs are exec'd from nativeLibraryDir, so they must be extracted on install rather than mapped from the APK.
  packaging { jniLibs { useLegacyPackaging = true } }
  ```
- **Dampak:** Ekstraksi menambah ukuran instalasi dan memberi salinan lib yang dapat ditimpa bila sandbox aplikasi sudah ditembus (root/kerentanan lain) — namun direktori tetap app-private sehingga bukan eskalasi langsung. Keduanya duplikatif (useLegacyPackaging sudah menyiratkan ekstraksi).
- **Perbaikan:** Pertahankan bila `exec` memang dibutuhkan, tetapi dokumentasikan sebagai keputusan sadar dan pertimbangkan `android:extractNativeLibs` dihapus (cukup `useLegacyPackaging`) agar tidak ada dua sumber kebenaran.
- **Confidence:** High.

---

## Diperiksa dan dinilai baik (tanpa temuan)

- **PendingIntent mutability:** semua `FLAG_IMMUTABLE` — `Panel.kt:342-347` (`BubbleService`), `Notifications.kt:65-78`, `Widgets.kt:123-127`, `Updater.kt` (tidak membuat PendingIntent), `AgentService.kt:141-143`.
- **FileProvider:** `exported="false"`, `grantUriPermissions="true"`, dan `file_paths.xml` hanya `files-path`/`cache-path`/`external-files-path` — tidak ada `external-path`/`root-path` (`res/xml/file_paths.xml:5-8`).
- **Network security config:** `base-config cleartextTrafficPermitted="false"`, hanya `127.0.0.1`/`localhost` yang dikecualikan untuk preview dev server (`res/xml/network_security_config.xml:6-10`). Tidak ada `usesCleartextTraffic="true"`, tidak ada trust-anchor kustom.
- **Backup:** `allowBackup="false"` (lihat AND-10 untuk saran tambahan).
- **Debug build:** tidak ada `android:debuggable="true"` di manifest; manifest `debug`/`profile` hanya menambah `INTERNET` (`src/debug/AndroidManifest.xml:6`, `src/profile/AndroidManifest.xml:6`).
- **Task hijacking dasar:** `MainActivity` memakai `android:taskAffinity=""` (`main/AndroidManifest.xml:37`); `PanelActivity`/`WidgetActionActivity` memakai affinity sendiri dan `exported="false"`; tidak ada `allowTaskReparenting`.
- **Exported service protection:** `NewChatTile` dilindungi `android.permission.BIND_QUICK_SETTINGS_TILE` (`main/AndroidManifest.xml:148`); `CompanionAccessibilityService` dilindungi `BIND_ACCESSIBILITY_SERVICE` (`:163`) dan `exported="false"`; `BubbleService`, `AgentService`, `CompanionService`, `StopReceiver`, ketiga widget receiver semuanya `exported="false"`.
- **Validasi share/selection:** `ShareActivity.cleanShare` hanya meneruskan `ACTION_SEND` baru, membatasi `EXTRA_STREAM` ke `content://` yang bukan milik provider sendiri (`Panel.kt:268-284`); `copyShared` menolak `file://` dan authority sendiri (`BridgeActivity.kt:585-602`); `ProcessTextActivity` hanya meneruskan `EXTRA_PROCESS_TEXT` (`Panel.kt:210-224`).
- **Token notifikasi:** `ACTION_OPEN` diverifikasi dengan token per-instal (`Notifications.kt:81-85`), `ACTION_OPEN` tanpa token diabaikan (`BridgeActivity.kt:522`).
- **Deep link:** tidak ada intent-filter `VIEW`/`BROWSABLE`/custom scheme, sehingga tidak ada deep-link entry point yang dapat dipicu tautan.
- **Dokumentasi izin bertingkat:** `FOREGROUND_SERVICE_SPECIAL_USE` dengan `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` terisi untuk kedua FGS specialUse (`main/AndroidManifest.xml:173-175`, `181-183`).

**Tidak diaudit (di luar lingkup):** CVE dependency, secrets/`key.properties`, prompt injection, kualitas UI, isi ProGuard rules (tidak ada), dan implementasi native agent.
