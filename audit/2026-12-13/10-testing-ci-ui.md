# Audit QA/Rilis — Testing, CI/CD, UI/UX & Dokumentasi

Repo: `/tmp/opencode/griphub-audit` · HEAD `9f6c700` · READ-ONLY (tidak ada perubahan; `git status --porcelain` kosong).

## Metode & inventaris

- 92 file test Dart (`test/**/*_test.dart`), 401 `test/testWidgets` non-golden dan 474 kasus di `test/golden`, 105 `matchesGoldenFile`, 263 PNG (19 MB).
- 60 file `agent/test/*.test.mjs` (66 entri di `agent/test`, sisanya harness/fixture). `agent/node_modules` **tidak ada**, jadi `cd agent && npm test` tidak dijalankan (sesuai instruksi, tanpa install).
- Flutter SDK tidak terpasang; `flutter test/analyze` tidak dijalankan.
- Dibaca penuh: `.github/workflows/test.yml`, `release.yml`, `README.md`, `docs/privacy.html`, `CHANGELOG.md`, `RELEASE_NOTES.md`, `pubspec.yaml`, `fastlane/**`, `store/**`, harness golden, `lib/ui/i18n.dart`, `test/updater_test.dart`, `lib/ui/app_lock.dart`, `lib/agent/updater.dart`, `android/.../SecureKey.kt`, `Updater.kt`, `build.gradle.kts`.

---

## Temuan

### QA-01 — Rilis APK berjalan paralel dengan test, tanpa gate

- **Severity:** Tinggi
- **Lokasi:** `.github/workflows/release.yml:37-52`, `.github/workflows/release.yml:230-252`, `.github/workflows/test.yml:12-16`
- **Masalah:** `release.yml` terpicu pada **setiap** push ke `main` (kecuali docs/store/fastlane/`**.md`) dan langsung mempublikasikan release `--latest`; ia tidak punya dependensi ke `test.yml` dan tidak menjalankan `flutter test`/`flutter analyze`. Push yang mengubah `test/` atau `tool/` pun memicu rilis pengguna.
- **Bukti:** `release.yml:37-39` — `on: push: branches: [main]`; `release.yml:48-52` hanya `paths-ignore: docs/** store/** fastlane/** **.md` (tidak ada `test/**`, `tool/**`, `.github/**`). `release.yml:230` — `Publish release` dengan `if: github.event_name != 'pull_request'`, lalu `:248` `gh release create "$TAG" release/* ... --latest`. `test.yml:12-16` adalah workflow terpisah; job `release` hanya punya `needs: release` di job `finalize` (`release.yml:262-264`). Aplikasi memeriksa update otomatis tiap 6 jam (`lib/agent/updater.dart:72` — `_autoInterval = Duration(hours: 6)`).
- **Dampak:** Regresi test (mis. kontrak agent/backup) tidak menghalangi APK sampai ke semua pengguna; tidak ada rollout bertahap maupun langkah rollback/withdraw di workflow. Branch protection yang mewajibkan check "Test" tidak terverifikasi dari repo.
- **Perbaikan:** Jadikan build bagian dari pipeline yang sama setelah test (`needs: [test]`), atau picu lewat `workflow_run` hanya bila test hijau. Kecualikan `test/**`, `tool/**`, `.github/**` dari rilis. Tambahkan staged rollout/rollback (mis. release draft/`prerelease` dulu, lalu promosikan) dan job yang bisa menarik release buruk.
- **Confidence:** Tinggi (alur workflow), Sedang untuk dampak (bergantung branch protection).

### QA-02 — Klaim "SHA-256 diperiksa" bersifat best-effort; `SHA256SUMS.txt` tidak dipakai siapa pun

- **Severity:** Sedang
- **Lokasi:** `lib/agent/updater.dart:183-191`, `android/app/src/main/kotlin/id/griphub/agent/Updater.kt:185-186`, `release.yml:219`, `README.md:100-102`
- **Masalah:** Checksum hanya diambil dari field `asset['digest']` GitHub API. Jika field itu tidak ada/formatnya bukan `sha256:`, nilainya `null`, dan verifikasi native dilewati tanpa peringatan. `SHA256SUMS.txt` yang dibuat workflow tidak diunduh/dibandingkan oleh aplikasi.
- **Bukti:** `updater.dart:183` — `final digest = asset['digest'] as String?;`; `:191` — `sha256: digest != null && digest.startsWith('sha256:') ? ... : null`; `Updater.kt:185-186` — `if (!expected.isNullOrEmpty() && sha256(file) != expected)` (jika kosong, tidak ada pengecekan). `release.yml:219` — `(cd release && sha256sum *.apk > SHA256SUMS.txt)`. README `:100-102` — "its SHA-256 is checked before the installer opens."
- **Dampak:** Unduhan yang rusak/diubah bisa lolos bila digest API tidak tersedia; janji README tidak selalu benar. (Signature APK tetap diverifikasi Android saat instal/update, jadi ini lapisan pertahanan tambahan, bukan satu-satunya.)
- **Perbaikan:** Wajibkan checksum: fallback unduh `SHA256SUMS.txt` dari release yang sama, atau gagalkan update bila digest tidak ada. Tambahkan test untuk kasus digest hilang/format salah.
- **Confidence:** Tinggi.

### QA-03 — Jalur self-update hampir tidak diuji; `UpdateSheet` nol test

- **Severity:** Sedang
- **Lokasi:** `test/updater_test.dart:5-22`, `lib/agent/updater.dart:172-212`, `lib/ui/update_sheet.dart:16`
- **Masalah:** Hanya ada dua unit test untuk updater: `compareVersions` dan `download state`. Tidak ada test untuk parsing JSON release (`_fetchLatest`), pemilihan ABI (`_pickAsset`), digest, transisi fase, tombol download/install, maupun UI `UpdateSheet`.
- **Bukti:** `test/updater_test.dart:5` — `test('compareVersions orders numerically'...)`; `:14` — `test('download state'...)`; tidak ada test lain di file. `updater.dart:172` `_fetchLatest`, `:199` `_pickAsset`, `:219` `startDownload`. `grep -rn "UpdateSheet" test` → 0 hasil, padahal `update_sheet.dart:16` `showUpdateSheet` dipanggil dari `home_shell.dart:122,139,149,159,315`.
- **Dampak:** Perubahan format API GitHub, nama asset ABI, atau alur izin installer bisa lolos ke rilis; pengguna bisa terjebak pada update yang gagal/berulang.
- **Perbaikan:** Test `_fetchLatest` dengan fixture JSON (tag, assets, digest ada/tidak), `_pickAsset` per ABI, serta widget test `UpdateSheet` untuk available/downloading/ready/failed/permission. Uji juga alur "skipped version" dan `shouldPrompt`.
- **Confidence:** Tinggi.

### QA-04 — Flutter SDK tidak dipin, padahal golden bersifat pixel-exact

- **Severity:** Sedang
- **Lokasi:** `.github/workflows/test.yml:102-105`, `.metadata:9-11`, `test/golden/billing_test.dart:135` (contoh)
- **Masalah:** CI memakai `channel: stable` tanpa `flutter-version`, sementara repo menyimpan 263 golden PNG dan 105 perbandingan pixel. Perubahan rendering Flutter/Skia pada stable berikutnya dapat menggagalkan semua golden tanpa perubahan kode repo.
- **Bukti:** `test.yml:102-105` — `uses: subosito/flutter-action@... # v2`, `with: channel: stable`, `cache: true` (tidak ada `flutter-version`). `.metadata:9-11` justru mencatat SDK tertentu: `revision: "6a19cca56475dbfba1478ee68d7bd0c2ef891da1"`, `channel: "stable"`. Contoh golden: `billing_test.dart:135` — `matchesGoldenFile(golden('usage_account_${look.name}'))`.
- **Dampak:** PR bisa merah/hijau tidak deterministik setelah updater Flutter; developer lintas platform yang menjalankan `UPDATE_GOLDENS=1` (`test/golden/harness.dart:252`) dapat meng-commit golden hasil mesin lain.
- **Perbaikan:** Pin `flutter-version` ke revisi `.metadata` (atau versi eksplisit), perbarui sengaja bersama regenerasi golden di runner yang sama; dokumentasikan cara regenerate golden.
- **Confidence:** Tinggi.

### QA-05 — Fitur keamanan App Lock tidak punya test sama sekali

- **Severity:** Sedang
- **Lokasi:** `lib/ui/app_lock.dart:19,53-87`, `lib/main.dart:74`
- **Masalah:** Gate kunci aplikasi (relock setelah 2 menit, lifecycle pause/resume, perangkat tanpa biometrik, pembatalan auth, error) tidak direferensikan oleh satu test pun. Hanya ada test tidak langsung di `test/widget_sync_test.dart` tentang kerahasiaan widget.
- **Bukti:** `app_lock.dart:19` — `static const relockAfter = Duration(minutes: 2);`; `:61` — `if (away >= AppLockGate.relockAfter && !locked)`; `:75-83` — bypass bila `!await auth.isDeviceSupported()`, lalu `auth.authenticate(...)`. `grep -rn "AppLockGate\|appLock\|relockAfter" test` → 0 hasil. Gate dipasang di `main.dart:74`.
- **Dampak:** Regresi keamanan/UX (mis. tidak terkunci setelah background, layar terkunci permanen saat auth error, atau konten terlihat) tidak terdeteksi otomatis.
- **Perbaikan:** Widget test dengan `LocalAuthentication` palsu: mulai terkunci, resume <2 menit vs ≥2 menit, biometrik gagal/dibatalkan, perangkat tidak mendukung, error, dan pemanggilan `setSecure`.
- **Confidence:** Tinggi.

### QA-06 — Kode native kritis (Keystore & verifikasi checksum/install) tanpa unit/instrumentation test

- **Severity:** Sedang
- **Lokasi:** `android/app/src/main/kotlin/id/griphub/agent/SecureKey.kt:52-77`, `android/app/src/main/kotlin/id/griphub/agent/Updater.kt:183-220`
- **Masalah:** Tidak ada folder `androidTest`/`integration_test` dan tidak ada file `*Test*.kt`. Enkripsi AES-256-GCM pembungkus store key dan verifikasi/instalasi APK hanya diuji lewat build/CI kompilasi.
- **Bukti:** `find android -name "*Test*.kt"` dan `find . -type d -name androidTest -o -name integration_test` → kosong. `SecureKey.kt:67` — `Cipher.getInstance("AES/GCM/NoPadding")`; `:73` unwrap memakai `GCMParameterSpec(128, bytes, 0, 12)`. `Updater.kt:186` — perbandingan `sha256(file)`; `:210-220` menghitung digest.
- **Dampak:** Kesalahan pada IV/tag, kerusakan file, atau logika installer hanya ketahuan di perangkat; risiko data token tidak bisa dibuka atau APK korup diterima.
- **Perbaikan:** Tambahkan unit test JVM/Robolectric untuk `SecureKey` (wrap/unwrap, IV salah, data terpotong) dan `Updater` (checksum cocok/tidak, file hilang), plus instrumentation test untuk alur unduh→verifikasi→install.
- **Confidence:** Tinggi (keberadaan test); Sedang untuk cakupan yang layak.

### QA-07 — Signature APK tidak diverifikasi setelah build; Gradle diam-diam fallback ke debug key

- **Severity:** Sedang
- **Lokasi:** `android/app/build.gradle.kts:9-14,74`, `.github/workflows/release.yml:175-198,230-252`
- **Masalah:** Workflow memvalidasi keystore dengan `keytool`, tetapi tidak memeriksa APK hasil build dengan `apksigner verify`/fingerprint. Konfigurasi Gradle sengaja fallback ke debug signing key bila `key.properties` tidak terbaca.
- **Bukti:** `build.gradle.kts:9-10` — "Without it, release builds fall back to the debug key so contributors can still build."; `:74` — `signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")`. `release.yml:192` hanya `keytool -list -keystore ...`; job `Publish release` (`:230-252`) langsung mengunggah `release/*`.
- **Dampak:** Salah konfigurasi (flavor/`key.properties` tidak terpakai) dapat menerbitkan APK debug-signed; update berikutnya gagal dipasang di atas aplikasi pengguna, dan klaim `release.yml:28-29` ("Without the secrets the run fails instead of publishing an APK signed with another key") tidak sepenuhnya dijaga untuk kasus fallback.
- **Perbaikan:** Tambahkan langkah `apksigner verify --print-certs` dan bandingkan SHA-256 sertifikat dengan fingerprint release yang disimpan; gagalkan publish bila berbeda/debug. Tambahkan test/check untuk memastikan `signingConfig` release dipakai.
- **Confidence:** Tinggi untuk tidak adanya verifikasi; Sedang untuk probabilitas fallback.

### QA-08 — Test performa berbasis wall-clock ikut `flutter test` di CI

- **Severity:** Rendah
- **Lokasi:** `test/perf/streaming_perf_test.dart:52-66,87`, `.github/workflows/test.yml:114-117`
- **Masalah:** Test mengukur waktu `tester.pump()` dengan `Stopwatch` dan membandingkan rasio; ini sensitif terhadap beban runner/GC dan tidak deterministik, tetapi ikut dijalankan oleh `flutter test` tanpa tag/skip.
- **Bukti:** `streaming_perf_test.dart:53` — `final sw = Stopwatch();`; `:60` — `await tester.pump();`; `:87` — `expect(at[30]!.inMicroseconds, lessThan(at[2]!.inMicroseconds * 2 + 5000));`. `test.yml:117` — `run: flutter test` (semua test).
- **Dampak:** Flaky CI yang tidak berhubungan dengan perubahan PR; dapat memicu `cancel-in-progress`/retry dan mengaburkan kegagalan nyata.
- **Perbaikan:** Pisahkan test perf (tag `perf`, job terjadwal/opsional) atau longgarkan ambang & ulangi beberapa kali; jangan jadikan gate PR.
- **Confidence:** Tinggi bahwa test berbasis waktu; Sedang bahwa cukup flaky untuk gagal.

### QA-09 — Kebijakan privasi tidak menyebut pemeriksaan update otomatis ke GitHub

- **Severity:** Rendah
- **Lokasi:** `docs/privacy.html:34,71`, `lib/agent/updater.dart:168-171,142`
- **Masalah:** Policy menyatakan data keluar "when you chat ... or when you connect another service ... or ask the agent to use the internet", dan baris GitHub dibatasi "When you sign in and use git or GitHub features". Padahal aplikasi otomatis memanggil `api.github.com` untuk cek rilis (tanpa login) dan mengirim User-Agent berisi versi aplikasi.
- **Bukti:** `privacy.html:34` — "Data leaves your phone when you chat ... or when you connect another service (GitHub, Vercel, your own servers) or ask the agent to use the internet"; `:71` — baris GitHub "When you sign in and use git or GitHub features". `updater.dart:168` — `client.getUrl(Uri.parse('https://api.github.com/repos/$repo/releases/latest'))`; `:171` — `set(HttpHeaders.userAgentHeader, 'GripHub/$currentVersion')`; `:142` — cek otomatis bila `lastCheck` lebih dari 6 jam.
- **Dampak:** Ketidaksesuaian dokumen privasi vs perilaku nyata (IP + versi aplikasi dikirim ke GitHub tanpa aksi pengguna); risiko kepatuhan/store review.
- **Perbaikan:** Tambahkan baris tabel "GitHub Releases — update check — IP, versi aplikasi, tanpa isi chat" atau nyatakan di ringkasan bahwa update dicek otomatis.
- **Confidence:** Tinggi.

### QA-10 — Tidak ada halaman lisensi/atribusi pihak ketiga, meski kunci i18n-nya ada

- **Severity:** Rendah
- **Lokasi:** `lib/ui/i18n.dart:1520-1524`, `README.md:115-122`, `tool/bundle_runtime.py` (runtime Termux)
- **Masalah:** Aplikasi mendistribusikan runtime Termux (Node, git, OpenSSH, proot, dll.), font Geist, ikon Lucide/Simple Icons, dan ilustrasi Storyset, tetapi tidak ada `showLicensePage`/layar lisensi. README hanya menyebut kredit; tidak ada teks lisensi pihak ketiga yang ikut didistribusikan.
- **Bukti:** `i18n.dart:1522` — `'Open-source licenses': 'Lisensi open-source'` (dan `'Licenses'`, `'Third-party'`, `'App license'`) tetapi `grep -rn "showLicensePage\|LicensePage" lib` → 0. README `:115-122` hanya daftar kredit ("each under its own license"). Build mengemas runtime dari Termux (`README.md:74-75`).
- **Dampak:** Kewajiban notice lisensi (mis. GPL/OFD/CC) untuk binary/font/ikon yang didistribusikan berpotensi tidak terpenuhi. **Perlu verifikasi hukum.**
- **Perbaikan:** Sertakan `NOTICE`/`THIRD_PARTY_LICENSES` di repo dan APK, plus layar "Open-source licenses" (gunakan `showLicensePage` + entri lisensi aset non-pub).
- **Confidence:** Sedang (kode); Rendah untuk kesimpulan legal.

### QA-11 — README tidak akurat soal repo rilis dan pemicu rilis

- **Severity:** Rendah
- **Lokasi:** `README.md:94,100-102`, `.github/workflows/release.yml:40-52,65`
- **Masalah:** README menyebut "Every push to `main` runs release.yml" dan "checks this repository's latest release", padahal (a) ada `paths-ignore` untuk docs/store/fastlane/md, dan (b) update dibaca dari repo publik terpisah `seseegy/griphub-releases`, bukan repo sumber.
- **Bukti:** `README.md:94` — "Every push to `main` runs ..."; `:100` — "checks this repository's latest release". `release.yml:40-44` — `paths-ignore: docs/** store/** fastlane/** **.md`; `:65` — `RELEASES_REPO: seseegy/griphub-releases`.
- **Dampak:** Kontributor/distributor salah memahami kapan rilis terjadi dan dari mana APK diambil; membingungkan saat debug update.
- **Perbaikan:** Ubah menjadi "every push to main outside docs/store/fastlane/markdown" dan "checks the latest release of `seseegy/griphub-releases` (set at build time via `UPDATE_REPO`)".
- **Confidence:** Tinggi.

### QA-12 — Metadata Play Store/fastlane basi dan aset store tidak reproducible

- **Severity:** Rendah
- **Lokasi:** `fastlane/metadata/android/en-US/changelogs/3.txt:1`, `fastlane/metadata/android/id/changelogs/3.txt:1`, `store/feature-en.html:6-8`, `store/feature-id.html`, `pubspec.yaml:4`, `CHANGELOG.md:20`
- **Masalah:** Satu-satunya changelog fastlane adalah untuk versionCode 3 dan isinya fitur lama; tidak ada changelog untuk versi sekarang. HTML sumber aset store memakai path absolut Windows `file:///C:/Users/Administrator/...`, sehingga tidak bisa dirender ulang di mesin/CI lain. Workflow rilis juga hanya membangun APK, bukan AAB/upload Play, meski README mendokumentasikan flavor `play`.
- **Bukti:** `fastlane/.../changelogs/3.txt:1-3` — "Fixed the pi is done notification ... pi's install telemetry ..."; direktori changelogs hanya berisi `3.txt`. `store/feature-en.html:6` — `src: url('file:///C:/Users/Administrator/Documents/PROJECT/GripHub/assets/fonts/Geist-SemiBold.ttf')` (16 kemunculan path serupa). `pubspec.yaml:4` — `version: 1.0.35+37`; `CHANGELOG.md:20` — `## v1.0.137 (8 November 2026)`.
- **Dampak:** Play listing menampilkan changelog usang/kosong; aset promosi tidak dapat diregenerasi kecuali di satu mesin; kesiapan rilis Play tidak lengkap.
- **Perbaikan:** Generate changelog fastlane per versionCode dari `CHANGELOG.md`, tambahkan job `bundle`/`supply` (manual/terjadwal), dan ubah path aset store menjadi relatif (`../assets/...` atau salin aset).
- **Confidence:** Tinggi.

### QA-13 — Tidak ada gate bahwa catatan rilis berisi; HEAD mengirim body rilis generik

- **Severity:** Rendah
- **Lokasi:** `RELEASE_NOTES.md:1-7`, `.github/workflows/release.yml:243-251`
- **Masalah:** `RELEASE_NOTES.md` saat HEAD kosong (hanya komentar dan heading), dan workflow diam-diam memakai body satu baris "GripHub <versi>" bila `has-notes` gagal. Tidak ada langkah yang menolak rilis tanpa catatan pengguna.
- **Bukti:** `RELEASE_NOTES.md:1` — `<!-- Catatan rilis: ... -->`, `:3-7` hanya `## Bahasa Indonesia` / `## English` tanpa entri. `release.yml:243` — `if python3 tool/release_notes.py has-notes; then cp RELEASE_NOTES.md notes.md; else echo "GripHub ..." > notes.md; fi`.
- **Dampak:** Rilis pengguna bisa terbit tanpa penjelasan perubahan; pengguna tidak tahu apa yang berubah, dan store/release page terlihat tidak terawat.
- **Perbaikan:** Pada push `main`, gagalkan/peringatkan publish bila `has-notes` false (kecuali label "maintenance"), atau isi otomatis dari bagian `CHANGELOG.md` "Belum dirilis" yang sudah dilokalisasi.
- **Confidence:** Tinggi.

### QA-14 — Tidak ada test regresi kelengkapan terjemahan

- **Severity:** Rendah
- **Lokasi:** `test/i18n_literals_test.dart:53-77`, `lib/ui/i18n.dart:9,77`
- **Masalah:** Test i18n hanya memindai literal yang ditulis langsung di widget (`Text`, `tooltip`, dll.). Tidak ada test yang memastikan setiap key `tr('...')` ada di map `_id`; `tr()` diam-diam fallback ke bahasa Inggris. Key dinamis juga tidak tercakup.
- **Bukti:** `i18n_literals_test.dart:54-77` — test memindai `lib/ui/*.dart` dan membandingkan dengan `_allowed`, bukan dengan `_id`. `i18n.dart:9` — `(_id[en] ?? en)`. Saat audit, semua literal `tr()` punya terjemahan kecuali 12 istilah brand/teknis (mis. "GitHub", "GripHub Router", "Regex") yang memang sama; namun tidak ada penjaga agar tetap begitu.
- **Dampak:** Penambahan string baru tanpa terjemahan lolos review; UI Indonesia kembali menampilkan bahasa Inggris sebagian.
- **Perbaikan:** Ekstrak semua `tr('literal')`/`tr("literal")` dan `Msg.en` dari `lib/` lalu assert ada di `_id`; beri allowlist eksplisit untuk brand/technical terms. Untuk key dinamis, gunakan katalog typed alih-alih string bebas.
- **Confidence:** Tinggi.

### QA-15 — Tidak ada suite pedoman aksesibilitas (touch target/label/contrast) menyeluruh

- **Severity:** Rendah
- **Lokasi:** `test/contrast_test.dart:8-17`, `test/golden/model_board_test.dart:366-378`, `test/golden/plus_menu_test.dart:88-93`
- **Masalah:** Aksesibilitas diuji secara ad-hoc: warna kontras dihitung manual untuk beberapa palet, dan `Semantics` diperiksa di 11 file golden. Tidak ada test yang memakai `meetsGuideline(androidTapTargetGuideline)`, `labeledTapTargetGuideline`, atau `textContrastGuideline` untuk layar-layar utama, sehingga tombol ikon baru tanpa label/target <48 dp bisa lolos.
- **Bukti:** `contrast_test.dart:8-13` mendefinisikan `contrast()` sendiri; `model_board_test.dart:366-378` memakai `ensureSemantics()`/`isSemantics(...)`; `grep -rn "meetsGuideline\|androidTapTargetGuideline\|labeledTapTargetGuideline" test` → 0 hasil. (Audit manual menemukan `TapTarget` 48 dp di `lib/ui/kit.dart:620-637` dan tooltip pada semua `IconButton`, jadi belum ada defect konkret.)
- **Dampak:** Regresi aksesibilitas (ikon tanpa nama, target kecil, teks tidak terbaca) tidak tertangkap otomatis pada layar yang belum punya assertion.
- **Perbaikan:** Tambahkan test per layar utama dengan `tester.meetsGuideline(androidTapTargetGuideline)` dan `labeledTapTargetGuideline`, plus snapshot semantics tree untuk alur kunci (chat, approval, backup, settings).
- **Confidence:** Tinggi (tidak ada suite); Rendah untuk risiko saat ini.

---

## Diperiksa dan tidak ditemukan masalah

- **CI permission/pinning/cache:** `test.yml:18-19` dan `release.yml:61-62` memakai `permissions: contents: read`; semua `uses:` di kedua workflow dipin ke commit SHA; `setup-node` memakai cache `agent/package-lock.json` + `npm ci`. Test berjalan di PR (`test.yml:15`, `release.yml:46-52`).
- **Skip test:** Tidak ada `skip: true` hardcoded. Skip remote/sshd bersyarat environment dan CI memaksa gagal (`GRIPHUB_REQUIRE_NODE_SIDE=1`, `test.yml:114-117`; `GRIPHUB_REQUIRE_SSHD=1`, `test.yml:56-58`; lihat `test/support/daemon.dart:38-43`, `agent/test/ssh-chain.test.mjs:32-33`). `test/release_notes_script_test.dart:75,86,98,108` hanya skip bila `python3` tidak ada; CI punya Python.
- **Area approval/backup:** approval UI punya test offline/duplikat/retry (`test/approval_cards_test.dart:20,89,169,185,202`), guard rahasia di Node (`agent/test/guard-secrets.test.mjs:103-127`), backup/restore end-to-end nyata (`test/auto_backup_test.dart`, `test/backup_screen_test.dart`, `agent/test/autobackup.test.mjs:66-470`), termasuk incremental, kunci salah, dan restore.
- **i18n saat ini:** Semua literal `tr()` memiliki entri `_id`; 12 yang tidak ada adalah nama brand/istilah teknis yang memang tidak diterjemahkan. Pemindaian hardcoded text di `lib/ui` berjalan (`test/i18n_literals_test.dart`) dan tidak menemukan pelanggaran.
- **Kontras/semantics/font scale:** `test/contrast_test.dart` memeriksa WCAG 4.5:1 untuk palet, accent, danger, dan pill; golden memakai `textScale` 1.3/1.6/2.0 pada sejumlah layar; `TapTarget` memberi area 48 dp; tooltip/Semantics tersedia pada kontrol ikon.
- **Klaim privasi inti:** Tidak ditemukan SDK analytics/crash/ads (`telemetry` hanya `PI_TELEMETRY=0` di `AgentRuntime.kt:88-89`); backup otomatis nonaktif sampai kunci dibuat pengguna (`agent/src/autobackup.ts:210,365-370`); notifikasi ntfy memakai judul generik (`agent/src/host.ts:285-323`); klaim enkripsi kredensial sesuai `SecureKey.kt`/`agent/src/secure.ts`.
- **Release checksum/artifact:** APK per ABI dibuat dan diberi nama ABI (`release.yml:209-219`), `SHA256SUMS.txt` dihasilkan dan ikut diunggah lewat `release/*`; tag/versi naik monoton dengan floor (`release.yml:94-121`).
- **Store images:** `store/en|id` identik dengan `fastlane/.../phoneScreenshots` (SHA-256 sama) — tidak ada drift gambar.
