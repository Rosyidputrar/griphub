# Verifikasi — 15 Fungsi App-Level (FUNC-C-01…C-13 + matriks 56 baris)

- Repo: `/tmp/opencode/griphub-audit`. Working tree `e62a5a1`; `git diff --stat 9f6c700 e62a5a1` hanya menambah `audit/2026-12-13/**` (17 file), **tidak mengubah `lib/`, `android/`, `agent/`, `README.md`**. Jadi semua path:baris di laporan identik dengan HEAD `9f6c700`.
- Sumber: `/tmp/opencode/griphub-audit-findings/15-fungsi-app-level.md`.
- Metode: trace UI → controller/client → host/Kotlin; untuk klaim yang bergantung pada library/OS, dicek source resmi: `image_picker_android-v0.8.13+23` (versi di `pubspec.lock:281`) dan AOSP `frameworks/base` (`ActivityManager.checkComponentPermission`, `AccessibilityServiceConnection.bindLocked`). Tidak ada perubahan file repo.
- Hasil temuan: **10 VALID (termasuk C-13 yang kondisional), 1 PARTIAL, 2 INVALID, 0 TIDAK_TERVERIFIKASI**.
- Matriks: **44 Berfungsi, 11 Sebagian, 1 Tidak tersedia** (8 status dikoreksi; 0 "Perlu verifikasi" tersisa).

## Tabel Temuan

| ID | Verdict | Lokasi dicek | Catatan bukti | Severity asli → koreksi |
|---|---|---|---|---|
| FUNC-C-01 | **VALID** | `README.md:26`; `lib/ui/settings_screen.dart:10-11,78-79`; `lib/ui/griphub_screen.dart:14-17`; `agent/src/host.ts:2433-2434`; `agent/src/providers.ts:180-201`; grep `custom_provider` | README tetap berbunyi “Other OpenAI-compatible endpoints can be added as custom providers.” UI menyatakan build hanya GripHub (tanpa tombol Add provider). `host.ts:2434` memanggil `fetchModels(GRIPHUB_API, GRIPHUB_BASE_URL, …)` dan `providers.ts:183-185` memaksa `id/api/baseUrl`; `save()` juga menimpa identitas. Tidak ada jalur lain yang membatalkan klaim. | High → **Medium**. Ini kontradiksi dokumentasi vs produk (fitur tidak pernah ada di build ini), bukan kerusakan fitur yang dikirim; tidak ada kehilangan data/keamanan. Dampak kepercayaan tetap nyata. |
| FUNC-C-02 | **INVALID** | `AndroidManifest.xml:7`; `lib/ui/chat_extras.dart:258-262`; `BridgeActivity.kt:252-259,397-404`; source `image_picker_android` 0.8.13+23 | Klaim inti (“tidak ada request CAMERA runtime; kamera bisa gagal”) salah. `ImagePickerDelegate.takeImageWithCamera()` memanggil `needRequestCameraPermission()`; `ImagePickerUtils.needRequestCameraPermission()` membaca `requestedPermissions` manifest, dan jika CAMERA terdeklarasi + belum granted, plugin menjalankan `ActivityCompat.requestPermissions(..., REQUEST_CAMERA_IMAGE_PERMISSION)` lalu melanjutkan setelah izin diberikan. `BridgeActivity.onActivityResult` memanggil `super` dan tidak menimpa `onRequestPermissionsResult`, jadi hasil izin sampai ke plugin. Fitur Camera/Scan berjalan dengan dialog izin normal. | High → **dihapus** (bukan temuan). Residual (bukan temuan baru): bila pengguna menolak, plugin melempar `camera_access_denied` dan `chat_screen._attach` tidak menampilkan pesan; itu UX kecil, bukan kegagalan yang diklaim. |
| FUNC-C-03 | **VALID** | `lib/agent/updater.dart:217-231,285-300`; `lib/ui/update_sheet.dart:141-168,221-247` | `startDownload()` hanya `invokeMethod('download')` + `_syncPhase()` + `notifyListeners()`, tanpa `_refreshDownload()`; `_poll` hanya dibuat di `_refreshDownload()` saat `download.active` (`:294-296`), dan `readyToInstall` hanya dikirim di sana (`:299`). Sheet hanya rebuild lewat `ListenableBuilder`; tidak ada timer/observer lain. Setelah “Update now”, UI tetap “Starting…”/indeterminate dan tombol Install tidak muncul sampai app di-resume (`home_shell.dart:183` → `Updater.onResume`) atau dibuka ulang. | High → **Medium**. Download tetap jalan di DownloadManager dan notifikasi sistem menawarkan install; tidak ada kehilangan data. Tetap cacat fungsional pada alur update in-app. |
| FUNC-C-04 | **VALID** | `lib/agent/widget_sync.dart:157,162`; `lib/agent/integrations.dart:656-664`; `lib/ui/usage_screen.dart:99,138`; `android/.../Widgets.kt:166` | `snapshot()` memakai `agent.integrations.router?.balance`; `router` hanya di-assign di `routerAccount()` dan satu-satunya pemanggil di `lib/` adalah `UsageScreen._loadAccount`. Tidak ada prefetch di boot, `integrations.refresh()`, atau `WidgetSync`. Setelah proses mati, `router` null lagi → `'credits': ''`. `Widgets.kt` hanya menampilkan string kosong. | Medium → **Medium** (dipertahankan). Informasi utama widget hilang untuk pengguna baru sampai Usage dibuka; tanpa data loss, tapi terlihat di setiap cold start. |
| FUNC-C-05 | **VALID** | `lib/ui/companion_screen.dart:25-36,167`; `lib/ui/panel_settings_screen.dart:101-120`; `agent_client.dart:300`; `BridgeActivity.kt:411-413`; `Panel.kt:69-88`; `Companion.kt` | `startCompanion` mengabaikan hasil `agent.client.panelOpen()`; `Overlay.openPanel` mengembalikan `false` tanpa `canDrawOverlays` dan tidak membuka apa pun. Tidak ada cek `overlayPermission()` sebelum `ScreenCompanion.start`; alur izin hanya ada di `PanelSettingsScreen`. Companion tetap aktif (foreground service + notifikasi Stop), tetapi tanpa panel/chat. | Medium → **Low**. Dampak nyata: tombol “Start in the panel” tampak tidak melakukan apa-apa. Namun capture tidak berjalan tanpa langkah dari panel (`ScreenCompanion.step` hanya dipanggil dari `panel`), dan pengguna bisa Stop dari notifikasi; tidak ada kehilangan data/privacy capture kontinu. |
| FUNC-C-06 | **VALID** | `lib/ui/home_shell.dart:117`; `BridgeActivity.kt:397-404`; `Notifications.kt:86-121`; grep `areNotificationsEnabled`/`NotificationManagerCompat` = 0 | Permintaan `POST_NOTIFICATIONS` hanya sekali di `HomeShell.initState`, hasilnya diabaikan (`catchError((_) {})`), Kotlin langsung `result.success(null)` tanpa callback. Tidak ada status izin di Settings dan tidak ada `areNotificationsEnabled`. `Notifications.post` tetap memanggil `notify()`; OS membuangnya diam-diam bila ditolak. | Medium → **Medium** (dipertahankan). Notifikasi approval/chat/task/update bisa mati permanen tanpa penjelasan; approval masih terlihat in-app/widget, jadi bukan kehilangan data. |
| FUNC-C-07 | **INVALID** | `AndroidManifest.xml:159-167`; `Companion.kt:393-470`; `BridgeActivity.kt:456-467`; AOSP `ActivityManager.java`, `AccessibilityServiceConnection.java` | Klaim “`exported=false` menghalangi system bind” salah. Accessibility service di-bind oleh `AccessibilityServiceConnection.bindLocked()` memakai `mContext.bindServiceAsUser(...)` dari **system_server**; `ActivityManager.checkComponentPermission()` memberi `PERMISSION_GRANTED` lebih dulu untuk `ROOT_UID`/`SYSTEM_UID` (`canAccessUnexportedComponents`), sebelum cek `exported`. Jadi `exported=false` tidak memblokir bind dan service tetap muncul di Accessibility Settings (query tidak memfilter `exported`). | Medium → **dihapus** (bukan temuan). Catatan residual (bukan temuan): `enabled()` hanya membaca `Settings.Secure`, sedangkan `a11yTree` memakai `instance?.tree() ?: emptyList()`, sehingga bila service gagal bind, UI bilang On tetapi tree kosong tanpa pesan. |
| FUNC-C-08 | **VALID** | `lib/agent/updater.dart:72,141-145`; `lib/ui/home_shell.dart:128-159,182-184`; grep `Timer` di `updater.dart` | `_autoInterval=6h` dan `dueForAutoCheck` hanya dievaluasi di `_startUpdates()` (dipanggil sekali dari `initState`). `onResume()` hanya `_refreshDownload()` + install resume; tidak memanggil `check()`. Tidak ada timer periodik selain `_poll` progres download. README `:100-101` menjanjikan “on its own every few hours”. | Medium → **Low**. Update tetap terdeteksi saat app dibuka berikutnya dan manual dari About; yang salah adalah janji kadensi saat app dibiarkan terbuka berhari-hari. |
| FUNC-C-09 | **PARTIAL** | `lib/ui/sync_screen.dart:83-88,188-196,213-216`; `agent/src/sync.ts:231-268`; `agent/src/host.ts:2400-2406` | Benar: `_syncNow()` tanpa `try/catch`, dan `syncNow()` bisa melempar untuk `unavailable`/sync off. Salah: kegagalan jaringan/git/GitHub **tidak** lolos sebagai exception — `sync.ts` menangkap semuanya ke `state.lastError` (dan `failures++`) lalu mengembalikan status; layar menampilkan `s.lastError` (`sync_screen.dart:213-216`) via `ListenableBuilder`. Jadi skenario utama “error hilang, status tetap Syncing…” tidak terbukti. | Low → **Low** (dipertahankan). Guard `try/catch` tetap kurang untuk kasus tepi (host unavailable), tetapi dampak yang diklaim dibantah jalur `lastError`. |
| FUNC-C-10 | **VALID** | `lib/ui/settings_hub.dart:612-638`; `lib/ui/i18n.dart:1521-1524`; grep `showLicensePage\|LicensePage\|'Licenses'` | About hanya berisi updates, changelog, workspace, Storyset, restart. Tidak ada `showLicensePage`/`LicensePage`; string `Licenses`/`Open-source licenses`/`Third-party`/`App license` hanya ada di i18n dan tidak dipakai. | Low → **Low**. Tidak ada halaman atribusi; README `:119` menyebut tool bundled “each under its own license”, jadi harapan wajar. |
| FUNC-C-11 | **VALID** | `android/app/src/main/res/values/strings.xml:7-12`; `Notifications.kt:29-36`; `ls res/` | Label widget (`Tanya Cepat`, `Status Agent`) dan label/deskripsi a11y (`GripHub Pendamping Layar`) ada di `values/` (default) dan **tidak ada `values-en/`**. Notifikasi native punya `t(en,id)` dari `ui.json`, widget/a11y statis tidak. Pengguna English melihat teks Indonesia di widget picker & Accessibility Settings. | Low → **Low**. Inkonsistensi bahasa pada integrasi OS. |
| FUNC-C-12 | **VALID** | `CHANGELOG.md:1-9`; `lib/ui/changelog_screen.dart:340-343`; `pubspec.yaml:42` | Asset changelog hanya `CHANGELOG.md` berbahasa Indonesia (`# Riwayat Perubahan GripHub`, `**Baru**`, dst.); hanya heading grup (`New/Improved/Fixed/Security`) yang lewat `tr()`. Tidak ada changelog English/asset per-locale. | Low → **Low**. Fitur changelog berfungsi, isinya tidak mengikuti bahasa app. |
| FUNC-C-13 | **VALID (kondisional)** | `lib/agent/updater.dart:183-191`; `Updater.kt:116-135,183-189`; `README.md:102`; `.github/workflows/release.yml:219` | `sha256` diisi hanya bila asset GitHub punya `digest` berawalan `sha256:`; `Updater.download` menyimpan `sha256?.lowercase()`, dan `install()` memverifikasi **hanya jika** `!expected.isNullOrEmpty()`. Workflow sudah membuat `SHA256SUMS.txt` tetapi app tidak mengunduhnya. Jadi pernyataan README “its SHA-256 is checked” bersifat best-effort. | Low → **Low**. Klaim kode benar; dampak praktis kecil karena asset rilis GitHub saat ini umumnya menyertakan `digest`. Status matriks dikoreksi menjadi “Sebagian (best-effort)”. |

## Ringkasan Verdict

- **VALID (10):** C-01, C-03, C-04, C-05, C-06, C-08, C-10, C-11, C-12, C-13 (C-13 kondisional: verifikasi hanya bila `digest` ada).
- **PARTIAL (1):** **C-09** — guard `try/catch` memang tidak ada, tetapi error sync normal sudah ditangkap host ke `lastError` dan ditampilkan layar; klaim “error hilang / tetap Syncing…” tidak terbukti.
- **INVALID (2):**
  - **C-02** — `image_picker_android` 0.8.13+23 meminta izin CAMERA runtime sendiri saat manifest mendeklarasikannya; tidak ada kegagalan izin yang diklaim.
  - **C-07** — system_server dapat bind service `exported=false` (bypass `checkComponentPermission` untuk UID system); bukan penyebab a11y tree kosong.
- **TIDAK_TERVERIFIKASI (0).**
- Koreksi severity: C-01 High→Medium; C-02 High→dihapus; C-03 High→Medium; C-05 Medium→Low; C-07 Medium→dihapus; C-08 Medium→Low. C-04/C-06 tetap Medium; C-09/C-10/C-11/C-12/C-13 tetap Low.

## Tabel Matriks Fitur (56 baris)

Keterangan: “Diterima” = status laporan cocok dengan kode; “Dikoreksi” = status diganti.

| # | Fitur | Status laporan | Status verifikasi | Catatan bukti |
|---|---|---|---|---|
| 1 | Onboarding first run (3 slide, Skip) | Berfungsi | **Diterima** | `onboarding.dart:26-38` 3 slide; `Skip :79,92`; `theme.dart:312-316` menyimpan `onboarded`; `main.dart:85-86` memilih layar. |
| 2 | Simpan API key dari onboarding | Berfungsi | **Diterima** | `onboarding.dart:50-55` push `GripHubScreen`, `pop(true)` → `finishOnboarding`; `griphub_screen.dart:56-89` simpan via host. |
| 3 | Layar connecting/starting | Berfungsi | **Diterima** | `main.dart:100-123` `_Boot`; teks `isRemote` benar. |
| 4 | Boot gagal + retry | Berfungsi | **Diterima** | `main.dart:126-201`; tombol `Try again` → `agent.boot`; server punya `ServerBootFailed` terpisah. |
| 5 | Reset saved keys | Berfungsi | **Diterima** | `main.dart:166-196` hanya di `_BootFailed` (bukan server); `SecureKey.kt` ada; reset lalu boot. |
| 6 | GripHub Router key/balance | Berfungsi | **Diterima** | `griphub_screen.dart:233-270`; `usage_screen.dart:132-145`; `router.ts:6-13` (`/api/user-usage` → fallback `/v1/credits`). |
| 7 | Custom provider OpenAI-compatible | Tidak berfungsi | **Dikoreksi → Tidak tersedia (build GripHub-only; klaim README salah)** | `host.ts:2433-2434` + `providers.ts:180-201` hardcode identitas; UI `settings_screen.dart:10-11,78-79` menolak provider lain. Bukan “rusak”, memang tidak ada. |
| 8 | GitHub (device flow + token) | Berfungsi | **Diterima** | `accounts_screen.dart:94-121,262-448`; device code + fallback token ada. |
| 9 | Vercel | Berfungsi | **Diterima** | `accounts_screen.dart:122-138`; token + status user. |
| 10 | Cloudflare | Berfungsi | **Diterima** | `accounts_screen.dart:139-179`; multi-akun dropdown + simpan akun deploy. |
| 11 | SSH key & server | Berfungsi | **Diterima** | `accounts_screen.dart:180-198,207-227,771-981`; generate/copy, tambah/edit/hapus, `_testHost`. |
| 12 | Search keys (Brave/Tavily/S1/Tinyfish) | Berfungsi | **Diterima** | `network_screen.dart:213-300,507-760`; 4 layanan; `integrations.dart:636-650` add/remove; cek kredit Search1API. |
| 13 | MCP server config | Berfungsi | **Diterima** | `mcp_screen.dart:182,263,397-447,564-595`; `features.dart:587-600`; `host.ts:2777-2786`. |
| 14 | Skills catalogue/config | Berfungsi | **Diterima** | `skills_screen.dart:17-37,76,104-105,158,227-260`; katalog + URL + hapus. |
| 15 | Model sheet + favourites | Berfungsi | **Diterima** | `model_sheet.dart:99-176,259-268`; favorit dipin; bintang tombol terpisah dari pilih model. |
| 16 | Model board/status | Berfungsi | **Diterima** | `model_board_screen.dart:109-140,176-214,280-293`; tab status/ranking, rentang, pull-to-refresh, stale/error. |
| 17 | Fallback model | Berfungsi | **Diterima** | `settings_hub.dart:121-177` urutan chain; `host.ts:925-951 tryFallback` hanya pada error rate/limit/5xx/timeout. |
| 18 | Smart router | Berfungsi | **Diterima** | `smart_router_screen.dart:80,95-120,154`; `model_sheet.dart:159-160` baris Automatic; `agent/src/smartrouter.ts`. |
| 19 | Usage/credits/rupiah/expiry | Berfungsi | **Diterima** | `usage_screen.dart:604-730`; `pricing.dart`; `1 credit = Rp 300` (`:724`); expiry terdekat. |
| 20 | Daily limit offer | Berfungsi | **Diterima** | `griphub_screen.dart:84-87` setelah key pertama; `daily_limit_offer.dart:22-69` pilihan kredit/rupiah; `host.ts:1620,1633` menegakkan `dailyBudget`. |
| 21 | Theme/accent/light-dark | Berfungsi | **Diterima** | `settings_hub.dart:522-600`; `theme.dart:162-171` 6 accent; `main.dart:62-64`. |
| 22 | Language en/id | Sebagian | **Diterima** | `i18n.dart:8,75`; `settings_hub.dart:604-609`; C-11/C-12 valid. |
| 23 | Low-RAM/reduce animations | Berfungsi | **Diterima** | `main.dart:28-31`; `settings_hub.dart:550-563`; `BridgeActivity.kt:211-214`; override user tersimpan. |
| 24 | Text size/compact | Berfungsi | **Diterima** | `main.dart:69,205-210` clamp `maxTextScale`; `settings_hub.dart:529-548` pilihan + compact. |
| 25 | App lock/biometric | Berfungsi | **Diterima** | `app_lock.dart:19,26,61` relock 2 menit; `settings_hub.dart:103-119`; FLAG_SECURE via `setSecure` (`BridgeActivity.kt:106`). Catatan: sitasi “manifest:6” keliru (itu `USE_BIOMETRIC`), bukan cacat fitur. |
| 26 | Backup/restore manual | Berfungsi | **Diterima** | `backup_screen.dart:55-180`; `features.dart:602-610`; `host.ts:2830-2833`; `includeWorkspace` didukung. |
| 27 | Auto-backup ponsel | Berfungsi | **Diterima** | `auto_backup.dart:252-330`; `autobackup.ts:188-247,415` (AES-256-GCM, recovery key, retensi `keep ?? 3`); `host.ts:3135-3146`; backup pertama langsung. |
| 28 | Auto-backup server + pull/restore | Berfungsi | **Diterima** | `auto_backup.dart:15-60,200-248`; `remote_mode.dart`; `host.ts:3131+` (server incremental, fetch ke ponsel, restore). |
| 29 | Sync screen (GitHub) | Sebagian | **Dikoreksi → Berfungsi** | `sync_screen.dart:40-119,160-216`; `sync.ts:231-268` menyimpan kegagalan ke `lastError` dan layar menampilkannya (`:213-216`). Kekurangan `try/catch` hanya kasus tepi (C-09 PARTIAL). |
| 30 | Cek update otomatis/manual | Berfungsi | **Dikoreksi → Sebagian (otomatis hanya saat app dibuka)** | `home_shell.dart:155-159` hanya di `_startUpdates`; resume tidak `check()` (C-08 valid). Manual dari About berfungsi. |
| 31 | Download progress + completion | Sebagian | **Diterima** | C-03 valid: tidak ada poll setelah `startDownload`; progres/install baru muncul setelah resume. |
| 32 | Digest SHA-256 | Perlu verifikasi | **Dikoreksi → Sebagian (best-effort)** | `updater.dart:191` + `Updater.kt:185-186` hanya verifikasi bila `digest`/pref ada; workflow punya `SHA256SUMS.txt` (`release.yml:219`) tetapi tidak dipakai app. |
| 33 | Izin install + resume | Berfungsi | **Diterima** | `Updater.kt:190-208` (`permission` + settings); `update_sheet.dart:37-61`; `updater.dart:263-274` resume saat `onResume`. |
| 34 | Skipped version | Berfungsi | **Diterima** | `update_sheet.dart:230-238`; `updater.dart:144-145,275-280`; `shouldPrompt` mengecualikan versi di-skip. |
| 35 | Changelog / “What’s new” | Sebagian | **Diterima** | `changelog_screen.dart:54-109,340-343`; `update_sheet.dart:174-193`; C-12 valid (isi Indonesia). |
| 36 | Izin notifikasi & state | Sebagian | **Diterima** | C-06 valid: minta sekali, hasil diabaikan, tidak ada status/pemulihan. |
| 37 | Channel notifikasi per jenis | Berfungsi | **Diterima** | `Notifications.kt:46-62`: approvals/chats/tasks/app_updates/sync/agent. |
| 38 | Stop action notifikasi | Berfungsi | **Diterima** | `AgentService.kt:82-89,94-109`; `Notifications.kt:123-128`; `StopReceiver` → `{"type":"abort"}`. |
| 39 | Notifikasi subagent | Berfungsi | **Diterima** | `subagent_notifications.dart:58-117`; `agent_controller.dart:160-227`; running/finished/failed/approval; tanpa isi chat. |
| 40 | Notifikasi background job | Perlu verifikasi | **Dikoreksi → Sebagian (tidak ada kanal job; hanya “agent done”)** | `jobs.dart:3-5,55-80` hanya state; `home_shell.dart:199-221` notifikasi `agent done`/approval; tidak ada notifikasi khusus job. Tidak ada bukti spec mewajibkan kanal terpisah. |
| 41 | Notifikasi background task/schedule | Berfungsi | **Diterima** | `home_shell.dart:92-108` `runFinished` → channel `tasks`, tap ke chat/tasks. |
| 42 | Home widget “Ask” | Berfungsi | **Diterima** | `Widgets.kt:93-136` field bukan input (by design); tap → `Overlay.openPanel` atau app `new_plain_chat`. |
| 43 | Home widget “Status” | Sebagian | **Diterima** | C-04 valid: `widget_sync.dart:157-162`; saldo kosong sampai Usage dibuka. |
| 44 | Quick Settings tile | Sebagian | **Diterima** | `Shortcuts.kt:32-43` → `ACTION_NEW_CHAT`; `home_shell.dart:312-313` membuka menu plus (bukan langsung chat). Deskripsi “sebagian” adil; bukan kerusakan. |
| 45 | Share sheet | Berfungsi | **Diterima** | `AndroidManifest.xml:40-72`; `Panel.kt:244-285`: satu share teks/gambar → panel, banyak file → MainActivity. |
| 46 | Process Text (“Tanya GripHub”) | Berfungsi | **Diterima** | `AndroidManifest.xml:74-83`; `Panel.kt:205-238`: panel bila overlay diizinkan, jika tidak app + teks. |
| 47 | Floating panel | Berfungsi | **Diterima** | `panel_screen.dart:25-81,237-263`; `Panel.kt:97-198`; `panel_settings_screen.dart` menjelaskan/meminta izin. |
| 48 | Screen companion | Sebagian | **Diterima** | C-05 valid: `companion_screen.dart:25-36,167` mengabaikan hasil `panelOpen`. |
| 49 | Accessibility tree opsional | Perlu verifikasi | **Dikoreksi → Berfungsi** | C-07 INVALID: `exported=false` tidak menghalangi bind system_server; AOSP `AccessibilityServiceConnection.bindLocked` + `checkComponentPermission` bypass UID system. Uji perangkat tetap disarankan untuk memastikan toggle & instance. |
| 50 | Voice input | Berfungsi | **Diterima** | `chat_screen.dart:595-607`; `BridgeActivity.kt:334-350` `RecognizerIntent`; tidak butuh RECORD_AUDIO. |
| 51 | Kamera untuk attachment/scan | Perlu verifikasi | **Dikoreksi → Berfungsi** | C-02 INVALID: `image_picker_android` 0.8.13+23 meminta CAMERA runtime saat manifest mendeklarasikannya (`takeImageWithCamera` → `requestPermissions`). Dialog izin normal; penolakan menghasilkan error plugin. |
| 52 | Image generation | Berfungsi | **Diterima** | `image_gen_screen.dart:197-263`; `home_shell.dart:849-852`; `host.ts:2450-2468`; progres, history, save/share, limit host. |
| 53 | Image daily limit & settings | Berfungsi | **Diterima** | `image_settings_screen.dart:115-122,285-335`; `integrations.ts:69-90`; per panggilan/harian, over-limit, dan unattended. |
| 54 | Vision translator | Berfungsi | **Diterima** | `vision_translator_screen.dart:50-115`; `host.ts:2231`; mode auto/ask/off, model/allow-list, biaya tampil. |
| 55 | Verify settings | Berfungsi | **Diterima** | `verify_settings_screen.dart:36-46,63-127`; `agent/src/verify.ts`; switch, ronde, verify-always; error via snackbar. |
| 56 | About (versi, update, changelog, lisensi) | Sebagian | **Diterima** | `settings_hub.dart:612-638`; `i18n.dart:1521-1524`; halaman lisensi tidak ada (C-10 valid). |

## Koreksi Status Matriks

| # | Sebelum | Sesudah | Alasan |
|---|---|---|---|
| 7 | Tidak berfungsi | **Tidak tersedia** | Build memang GripHub-only; yang salah klaim README, bukan fungsi rusak. |
| 29 | Sebagian | **Berfungsi** | Error sync normal ditangkap host → `lastError` ditampilkan; kekurangan hanya guard kasus tepi. |
| 30 | Berfungsi | **Sebagian** | Cek otomatis hanya saat app dibuka (C-08 valid); manual tetap berfungsi. |
| 32 | Perlu verifikasi | **Sebagian** | Verifikasi SHA-256 kondisional pada `digest`/pref (best-effort). |
| 40 | Perlu verifikasi | **Sebagian** | Tidak ada notifikasi job khusus; hanya notifikasi “agent done”/approval. |
| 49 | Perlu verifikasi | **Berfungsi** | C-07 INVALID; `exported=false` bukan penghalang bind system. |
| 51 | Perlu verifikasi | **Berfungsi** | C-02 INVALID; plugin meminta izin CAMERA runtime. |

Rekap: Berfungsi **44**, Sebagian **11** (22, 30, 31, 32, 35, 36, 40, 43, 44, 48, 56), Tidak tersedia **1** (7). Tidak ada lagi status “Perlu verifikasi”.

## Batas Verifikasi / Uji yang Masih Perlu

1. **C-02/51:** uji perangkat: tekan Camera pertama kali → harus muncul dialog izin CAMERA; setujui → kamera terbuka. Ini mengonfirmasi jalur plugin pada build nyata.
2. **C-07/49:** uji perangkat: aktifkan “GripHub Pendamping Layar” → cek `a11yStatus` On dan minta satu langkah → `a11yTree` tidak kosong. (Manifest bukan penghalang menurut AOSP.)
3. **C-03/31:** uji perangkat: “Update now” lalu biarkan app foreground >10 detik → progres harus bergerak; jika tidak, temuan terkonfirmasi di runtime.
4. **C-13/32:** cek respons `api.github.com/repos/seseegy/griphub-releases/releases/latest` bahwa setiap asset punya `digest: sha256:…`; jika selalu ada, dampak praktis ~nol.
5. **C-05/48:** uji perangkat dengan overlay **belum** diizinkan → “Start in the panel” tidak membuka panel (temuan valid); dengan izin → panel terbuka.
