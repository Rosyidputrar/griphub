# Audit Fungsional App-Level — GripHub AI Agent

- Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700` (`Release v1.0.137`).
- Mode: **READ-ONLY** (tidak ada perubahan/hapus/push).
- Metode: trace kode statis (Flutter `lib/ui`, `lib/agent`, Kotlin `android/.../kotlin`, resource Android, `pubspec.yaml`, workflow rilis, `agent/src`, test terkait). **Flutter SDK/perangkat tidak tersedia**; semua perilaku Android runtime ditandai *perlu verifikasi runtime*.
- Fokus: fungsi fitur level aplikasi sesuai README.md. Keamanan/arsitektur/performa/animasi/desain tidak dinilai.

---

## A. Matriks Fitur

| # | Fitur | Status | Bukti path:baris | Catatan |
|---|-------|--------|------------------|---------|
| 1 | Onboarding first run (3 slide, Skip) | Berfungsi | `lib/ui/onboarding.dart:26-38`, `:171`, `lib/main.dart:85-86` | `onboarded` disimpan di `ui.json` (`lib/ui/theme.dart:180`, `:312-316`). |
| 2 | Simpan API key dari onboarding | Berfungsi | `lib/ui/onboarding.dart:50-55`; `lib/ui/griphub_screen.dart:56-89` | Sukses → `pop(true)` → `finishOnboarding()`. |
| 3 | Layar connecting/starting | Berfungsi | `lib/main.dart:87-92`, `:100-123` | Teks berbeda untuk agen lokal vs server (`isRemote`). |
| 4 | Boot gagal + retry | Berfungsi | `lib/main.dart:126-201`; `lib/agent/agent_controller.dart:429-469` | Error runtime ditampilkan; tombol `Try again` memanggil `agent.boot`. |
| 5 | Reset saved keys | Berfungsi | `lib/main.dart:166-196`; `SecureKey.kt:43-50` | Hanya muncul di layar boot gagal agen ponsel. Rotasi key lalu boot ulang. |
| 6 | GripHub Router key/balance | Berfungsi | `lib/ui/griphub_screen.dart:233-262`; `lib/ui/usage_screen.dart:132-145`; `agent/src/router.ts:6-13` | Key disimpan via host; saldo dari `/api/user-usage` dengan fallback `/v1/credits`. |
| 7 | Custom provider OpenAI-compatible | **Tidak berfungsi** | `README.md:26`; `lib/ui/settings_screen.dart:10-11`, `:78-79`; `lib/ui/griphub_screen.dart:17`; `agent/src/host.ts:2433-2434` | README mengklaim bisa menambah endpoint lain; build mengunci hanya GripHub (lihat FUNC-C-01). |
| 8 | GitHub (device flow + token) | Berfungsi | `lib/ui/accounts_screen.dart:94-121`, `:262-448`; `agent/src/integrations.ts` | Device code disalin, dibuka di browser; fallback token tersedia. |
| 9 | Vercel | Berfungsi | `lib/ui/accounts_screen.dart:122-138` | Token disimpan host; status user ditampilkan. |
| 10 | Cloudflare | Berfungsi | `lib/ui/accounts_screen.dart:139-179` | Multi-akun via dropdown; deploy account disimpan. |
| 11 | SSH key & server | Berfungsi | `lib/ui/accounts_screen.dart:180-198`, `:771-848`, `:898-981` | Generate/copy public key, tambah/edit/hapus server, test koneksi. |
| 12 | Search keys (Brave/Tavily/S1/Tinyfish) | Berfungsi | `lib/ui/network_screen.dart:507-744`; `lib/agent/integrations.dart:636-645` | Multi-key, deteksi/daftar/ hapus key, validasi kredit opsional. |
| 13 | MCP server config | Berfungsi | `lib/ui/mcp_screen.dart:110`, `:156`, `:422-595`; `lib/agent/features.dart:591` | Tambah/edit/enable/disable server; host `mcp_*`. |
| 14 | Skills catalogue/config | Berfungsi | `lib/ui/skills_screen.dart:85`, `:105`, `:158`; `lib/agent/integrations.dart:599-620` | Install dari katalog/URL dan hapus. |
| 15 | Model sheet + favourites | Berfungsi | `lib/ui/model_sheet.dart:99-176`, `:260-278` | Favorit di-pin; bintang terpisah dari aksi pilih model. |
| 16 | Model board/status | Berfungsi | `lib/ui/model_board_screen.dart:109-140`, `:176-180`; `lib/agent/model_board.dart` | Tab status/ranking, rentang waktu, pull-to-refresh, stale/error state. |
| 17 | Fallback model | Berfungsi | `lib/ui/settings_hub.dart:121-177`; `agent/src/host.ts:925-951` | Urutan model disimpan; host mencoba chain saat error. |
| 18 | Smart router | Berfungsi | `lib/ui/smart_router_screen.dart:103-113`; `lib/ui/model_sheet.dart:159-160`; `agent/src/smartrouter.ts` | Toggle, daftar "never pick", baris Automatic di model sheet. |
| 19 | Usage/credits/rupiah/expiry | Berfungsi | `lib/ui/usage_screen.dart:132-145`, `:604-730`; `lib/agent/pricing.dart:7` | Saldo, pemakaian hari ini, expiry terdekat, estimasi Rp (1 kredit = Rp 300). |
| 20 | Daily limit offer | Berfungsi | `lib/ui/daily_limit_offer.dart:22-69`; `lib/ui/griphub_screen.dart:87` | Muncul setelah key pertama; pilihan kredit + rupiah; host menegakkan `dailyBudget`. |
| 21 | Theme/accent/light-dark | Berfungsi | `lib/ui/settings_hub.dart:522-600`; `lib/main.dart:62-64`; `lib/ui/theme.dart:376-388` | Light/dark/system, 6 accent. |
| 22 | Language en/id | **Sebagian** | `lib/ui/i18n.dart:8`; `lib/ui/settings_hub.dart:604-609`; `res/values/strings.xml:7-12`; `CHANGELOG.md:1-9` | String Dart diterjemahkan; label widget/aksesibilitas Android dan isi changelog tetap Indonesia (FUNC-C-11, C-12). |
| 23 | Low-RAM/reduce animations | Berfungsi | `lib/main.dart:28-31`; `lib/ui/settings_hub.dart:550-563`; `BridgeActivity.kt:211-214` | `isLowRamDevice` mematikan animasi default; bisa di-override user. |
| 24 | Text size/compact | Berfungsi | `lib/main.dart:69`; `lib/ui/settings_hub.dart:529-548` | Skala teks dibatasi `maxTextScale`; compact layout. |
| 25 | App lock/biometric | Berfungsi | `lib/ui/app_lock.dart:12-124`; `lib/ui/settings_hub.dart:103-119`; `AndroidManifest.xml:6` | Konfirmasi biometrik sebelum aktif; relock 2 menit; FLAG_SECURE. |
| 26 | Backup/restore manual | Berfungsi | `lib/ui/backup_screen.dart:55-180`; `lib/agent/features.dart:602-610`; `agent/src/host.ts:2830-2833` | Zip chats/skills/templates/schedules/memory; restore dengan konfirmasi; dukung workspace. |
| 27 | Auto-backup ponsel | Berfungsi | `lib/ui/auto_backup.dart:252-425`; `agent/src/autobackup.ts:23-25`, `:590-600`; `agent/src/host.ts:3135-3146` | `.ghb` terenkripsi, recovery code, backup pertama langsung, retensi 3. |
| 28 | Auto-backup server + pull/restore | Berfungsi | `lib/ui/auto_backup.dart:21-170`, `:204-248`; `lib/agent/remote_mode.dart:283-380` | Snapshot inkremental `.ghs`, fetch tiap jam, restore ke ponsel. |
| 29 | Sync screen (GitHub) | **Sebagian** | `lib/ui/sync_screen.dart:46-119`, `:165-211`; `agent/src/sync.ts` | Fitur utama tersambung; "Sync now" tanpa penanganan error (FUNC-C-09). |
| 30 | Cek update otomatis/manual | Berfungsi | `lib/ui/home_shell.dart:128-159`; `lib/agent/updater.dart:141-163`; `release.yml:203-207` | `UPDATE_REPO` diisi CI (`seseegy/griphub-releases`); manual dari About. |
| 31 | Download progress + completion | **Sebagian** | `lib/agent/updater.dart:217-231`, `:290-300`; `lib/ui/update_sheet.dart:141-168` | Poll progres tidak dimulai saat download (FUNC-C-03). |
| 32 | Digest SHA-256 | **Perlu verifikasi** | `lib/agent/updater.dart:183-191`; `Updater.kt:185-189`; `README.md:102` | Verifikasi hanya jika `digest` ada (FUNC-C-13). |
| 33 | Izin install + resume | Berfungsi | `Updater.kt:190-208`; `lib/ui/update_sheet.dart:37-61`; `lib/agent/updater.dart:263-274` | Buka setting "install unknown apps"; resume saat kembali. |
| 34 | Skipped version | Berfungsi | `lib/ui/update_sheet.dart:233-240`; `lib/agent/updater.dart:144-145`, `:276-280` | Disimpan di prefs; tidak memicu sheet otomatis. |
| 35 | Changelog / "What's new" | **Sebagian** | `lib/ui/changelog_screen.dart:54-109`, `:340-343`; `lib/ui/update_sheet.dart:174-193` | Layar & markdown berfungsi; isi changelog hanya Indonesia (FUNC-C-12). |
| 36 | Izin notifikasi & state | **Sebagian** | `lib/ui/home_shell.dart:117`; `BridgeActivity.kt:397-404`; `Notifications.kt:87-90` | Diminta sekali; penolakan tidak pernah ditampilkan/dipulihkan (FUNC-C-06). |
| 37 | Channel notifikasi per jenis | Berfungsi | `Notifications.kt:46-62` | approvals/chats/tasks/app_updates/sync/agent. |
| 38 | Stop action notifikasi | Berfungsi | `AgentService.kt:82-89`, `:94-109`; `Notifications.kt:123-128` | Tombol Stop → broadcast → `abort` ke host. |
| 39 | Notifikasi subagent | Berfungsi | `lib/agent/subagent_notifications.dart:58-117`; `agent_controller.dart:160-227` | Running summary, selesai/gagal, approval; privat (tanpa isi/title chat). |
| 40 | Notifikasi background job | **Perlu verifikasi** | `lib/agent/jobs.dart:3-5`, `:55-80`; `agent_controller.dart:1230-1233`; `lib/ui/home_shell.dart:199-221` | Tidak ada notifikasi khusus job; hanya notifikasi "agent done" saat turn hasil job selesai di background. |
| 41 | Notifikasi background task/schedule | Berfungsi | `lib/ui/home_shell.dart:92-108` | `runFinished` → channel tasks, tap ke chat/tasks. |
| 42 | Home widget "Ask" | Berfungsi | `Widgets.kt:93-136`; `lib/ui/home_shell.dart:331-333` | Field bukan input teks (memang by design); tap → panel atau chat baru. |
| 43 | Home widget "Status" | **Sebagian** | `Widgets.kt:140-220`; `lib/agent/widget_sync.dart:154-167` | Baris kredit kosong sampai Usage dibuka (FUNC-C-04). |
| 44 | Quick Settings tile | **Sebagian** | `Shortcuts.kt:32-43`; `lib/ui/home_shell.dart:312-313` | Tile "New chat" hanya membuka Home + menu plus, bukan langsung chat baru. |
| 45 | Share sheet | Berfungsi | `AndroidManifest.xml:55-72`, `:40-48`; `Panel.kt:244-285` | Satu share → panel/app; banyak file → MainActivity. |
| 46 | Process Text ("Tanya GripHub") | Berfungsi | `AndroidManifest.xml:74-83`; `Panel.kt:205-238` | Panel jika diizinkan; jika tidak, app + teks terpilih. |
| 47 | Floating panel | Berfungsi | `lib/ui/panel_screen.dart:25-81`; `Panel.kt:97-198`; `lib/ui/panel_settings_screen.dart` | Satu engine dengan app; permission overlay dijelaskan dan diminta dari layar ini. |
| 48 | Screen companion | **Sebagian** | `lib/ui/companion_screen.dart:25-36`, `:164-168`; `lib/agent/companion.dart:63-121`; `Companion.kt` | Consent Android, capture per langkah, highlight, Stop; "Start in the panel" tidak memastikan izin overlay (FUNC-C-05). |
| 49 | Accessibility tree opsional | **Perlu verifikasi** | `AndroidManifest.xml:159-167`; `Companion.kt:393-470`; `res/xml/companion_accessibility.xml` | `android:exported="false"` diduga menghalangi system bind (FUNC-C-07). |
| 50 | Voice input | Berfungsi | `lib/ui/chat_screen.dart:595-607`; `BridgeActivity.kt:334-350` | Lewat recognizer sistem; tidak butuh RECORD_AUDIO. |
| 51 | Kamera untuk attachment/scan | **Perlu verifikasi** | `AndroidManifest.xml:7`; `lib/ui/chat_extras.dart:258-263`; `BridgeActivity.kt:252-259`, `:397-404` | CAMERA dideklarasikan tapi tidak pernah diminta runtime (FUNC-C-02). |
| 52 | Image generation | Berfungsi | `lib/ui/image_gen_screen.dart:197-263`; `lib/ui/home_shell.dart:849-852`; `agent/src/host.ts:2450-2468` | Prompt/model/size, progres waktu, history, save/share; limit harian host. |
| 53 | Image daily limit & settings | Berfungsi | `lib/ui/image_settings_screen.dart:115-122`, `:293-330`; `agent/src/integrations.ts:69-90` | Batas per panggilan/harian, perilaku over-limit, tool agent, unattended. |
| 54 | Vision translator | Berfungsi | `lib/ui/vision_translator_screen.dart:57-90`, `:111-115`; `agent/src/host.ts:2231` | Mode auto/ask/off, model & allow-list; biaya tampil. |
| 55 | Verify settings | Berfungsi | `lib/ui/verify_settings_screen.dart:36-46`, `:63-127`; `agent/src/verify.ts` | Switch, jumlah ronde, verify-always; error via snackbar. |
| 56 | About (versi, update, changelog, lisensi) | **Sebagian** | `lib/ui/settings_hub.dart:612-638`; `lib/ui/i18n.dart:1521-1524` | Versi/update/changelog ada; halaman lisensi tidak ada meski string-nya ada (FUNC-C-10). |

**Ringkasan matriks:** Berfungsi **42**, Sebagian **9**, Tidak berfungsi **1**, Perlu verifikasi **4** (total 56 baris).

---

## B. Temuan

### FUNC-C-01 — README menjanjikan custom provider, build mengunci hanya GripHub
- **Severity:** High
- **Lokasi:** `README.md:26`; `lib/ui/settings_screen.dart:10-11`, `:78-79`; `lib/ui/griphub_screen.dart:14-17`; `agent/src/host.ts:2433-2434`; `agent/src/providers.ts:180-186`
- **Masalah:** README menyatakan "Other OpenAI-compatible endpoints can be added as custom providers", tetapi UI hanya punya GripHub dan host memaksa `GRIPHUB_API`/`GRIPHUB_BASE_URL` bahkan saat diminta fetch model provider lain. Tidak ada tombol/menu untuk menambah provider.
- **Bukti:**
  - `README.md:26`: “Other OpenAI-compatible endpoints can be added as custom providers.”
  - `lib/ui/settings_screen.dart:10-11`: “Models & providers for this build: GripHub Router is the only provider”.
  - `lib/ui/settings_screen.dart:78-79`: “This build only connects to GripHub Router. One API key unlocks every model it serves.”
  - `lib/ui/griphub_screen.dart:17`: “There is nothing else to configure — this build has no other provider.”
  - `agent/src/host.ts:2434`: `return fetchModels(GRIPHUB_API, GRIPHUB_BASE_URL, cmd.apiKey || customProviders.key(GRIPHUB_ID));` — `cmd.baseUrl`/`cmd.api` diabaikan.
  - `agent/src/providers.ts:183-185`: `const id = GRIPHUB_ID; const api = GRIPHUB_API; const baseUrl = GRIPHUB_BASE_URL;`.
- **Dampak pengguna:** Pengguna yang mengikuti README tidak menemukan cara menambah endpoint OpenAI-compatible; klaim fitur tidak benar untuk build ini.
- **Perbaikan:** (a) koreksi README agar menyebut build GripHub-only, atau (b) tambahkan layar "Add provider" + izinkan `custom_provider_fetch_models` memakai `cmd.api`/`cmd.baseUrl` dan `providers.save` tidak hardcode identitas. Jika sengaja dikunci, hapus klaim dari README.
- **Confidence:** Tinggi (trace statis).

### FUNC-C-02 — Izin CAMERA dideklarasikan tetapi tidak pernah diminta; kamera/scan berisiko gagal
- **Severity:** High
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:7`; `lib/ui/chat_extras.dart:258-263`; `android/.../BridgeActivity.kt:252-259`, `:397-404`
- **Masalah:** Manifest mendeklarasikan `android.permission.CAMERA`, dan fitur "Camera"/"Scan a document" meluncurkan `ImageSource.camera`. Di Android, bila aplikasi mendeklarasikan CAMERA tetapi belum diberi izin runtime, intent `ACTION_IMAGE_CAPTURE` dapat melempar `SecurityException`/Permission Denial. Tidak ada satu pun `requestPermissions(arrayOf(Manifest.permission.CAMERA), ...)` di kode.
- **Bukti:**
  - `AndroidManifest.xml:7`: `<uses-permission android:name="android.permission.CAMERA"/>`
  - `lib/ui/chat_extras.dart:258-262`: `case 'camera': ... ImageSource.camera`; `case 'scan': ... ImageSource.camera`.
  - `BridgeActivity.kt:258`: hanya `requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 1)`; `:397-402` hanya `POST_NOTIFICATIONS`.
  - `grep CAMERA` di `lib/`/Kotlin: tidak ada request runtime.
- **Dampak pengguna:** Menekan "Camera" atau "Scan a document" pertama kali bisa gagal tanpa pernah ada dialog izin; pengguna tidak bisa memotret dokumen/gambar. *Perlu verifikasi runtime* (perilaku plugin `image_picker` pada versi SDK perangkat).
- **Perbaikan:** Minta `CAMERA` saat pertama memilih camera/scan (dengan penjelasan + fallback bila ditolak), atau hapus deklarasi CAMERA jika tidak diperlukan dan andalkan intent kamera. Tambahkan penanganan error yang menawarkan "Open settings".
- **Confidence:** Sedang–Tinggi (statis jelas; kegagalan runtime perlu dikonfirmasi di perangkat).

### FUNC-C-03 — Progres download update tidak pernah di-poll setelah "Update now"
- **Severity:** High
- **Lokasi:** `lib/agent/updater.dart:217-231`; `lib/agent/updater.dart:290-300`; `lib/ui/update_sheet.dart:141-168`
- **Masalah:** `startDownload()` hanya memanggil `download` dan menyetel `download`/`_syncPhase()`, tetapi **tidak** memanggil `_refreshDownload()`. Timer `_poll` hanya dibuat di `_refreshDownload()` saat status aktif. Akibatnya setelah menekan "Update now", sheet tetap di "Starting…"/indeterminate dan tidak pernah menampilkan progres/`ready`, sampai app di-resume atau dibuka ulang (`onResume` → `_refreshDownload`).
- **Bukti:**
  - `updater.dart:221-230`: `download = UpdateDownload((await _channel.invokeMapMethod('download', {...}))!); _syncPhase(); notifyListeners();` — tanpa `_refreshDownload`.
  - `updater.dart:294-295`: `if (download.active) { _poll ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick()); }`.
  - `updater.dart:299`: `if (wasActive && download.status == 'done') readyToInstall.add(null);` — event "siap install" juga hanya dari `_refreshDownload`.
  - `update_sheet.dart:145`: `LinearProgressIndicator(value: d.status == 'running' ? d.progress : null)` — bergantung pada pembaruan state yang tak terjadi.
- **Dampak pengguna:** Progress download terlihat macet; tombol "Install now" tidak muncul selama app tetap di foreground. Download tetap berjalan di DownloadManager dan notifikasi sistem bisa dipakai, tetapi UI in-app menyesatkan. *Perlu verifikasi runtime* untuk memastikan tidak ada polling lain.
- **Perbaikan:** Panggil `await _refreshDownload()` (atau mulai `_poll`) di akhir `startDownload()`; tangani kegagalan `invokeMethod`; saat `done` tanpa `wasActive`, tetap kirim `readyToInstall`.
- **Confidence:** Tinggi (trace statis).

### FUNC-C-04 — Widget "Status Agent" tidak menampilkan kredit sampai layar Usage pernah dibuka
- **Severity:** Medium
- **Lokasi:** `lib/agent/widget_sync.dart:157`, `:162`; `lib/agent/integrations.dart:656-661`; `lib/ui/usage_screen.dart:99`, `:138`
- **Masalah:** Snapshot widget mengambil `agent.integrations.router?.balance`. `router` hanya diisi oleh `routerAccount()` yang dipanggil dari `UsageScreen`. Tidak ada prefetch saat boot/`integrations.refresh()`. Setelah proses app mati, `router` kembali null dan snapshot berikutnya mengosongkan baris kredit.
- **Bukti:**
  - `widget_sync.dart:157`: `final balance = agent.integrations.router?.balance;`
  - `widget_sync.dart:162`: `'credits': balance == null ? '' : ...`.
  - `integrations.dart:656-660`: `Future<RouterAccount> routerAccount(...) { ... router = r; ... }`.
  - `usage_screen.dart:138`: satu-satunya pemanggil `routerAccount` di `lib/` (grep).
- **Dampak pengguna:** Widget status yang dijanjikan menampilkan kredit justru kosong bagi pengguna yang belum membuka Usage pada sesi app tersebut.
- **Perbaikan:** Prefetch ringan `routerAccount()` setelah boot/key tersedia (mis. di `HomeShell` atau `WidgetSync` dengan throttle), atau simpan saldo terakhir secara persisten untuk widget; tampilkan "—" yang jelas saat belum ada data.
- **Confidence:** Tinggi (statis).

### FUNC-C-05 — "Start in the panel" memulai companion tanpa memastikan izin overlay/panel benar-benar terbuka
- **Severity:** Medium
- **Lokasi:** `lib/ui/companion_screen.dart:25-36`; `lib/ui/panel_settings_screen.dart:101-120`; `lib/agent/companion.dart:63-82`
- **Masalah:** `startCompanion` menjalankan `ScreenCompanion.start(agent)` (consent + capture) lalu memanggil `agent.client.panelOpen()` tetapi **mengabaikan hasil boolean**. `panelOpen()` mengembalikan `false` bila "Display over other apps" belum diizinkan. Companion tetap aktif tanpa panel/chat, hanya terlihat lewat notifikasi foreground.
- **Bukti:**
  - `companion_screen.dart:30-32`: `final ok = await ScreenCompanion.instance.start(agent); if (!ok) return; if (openPanel) await agent.client.panelOpen();`
  - `agent_client.dart:300`: `Future<bool> panelOpen() async => await _method.invokeMethod<bool>('panelOpen') ?? false;`
  - `Panel.kt:70-74`: `fun openPanel(...): Boolean { if (!allowed(context)) return false; ... }`.
  - `panel_settings_screen.dart:116-119` menunjukkan alur izin terpisah yang tidak dipakai companion.
- **Dampak pengguna:** Menekan "Start in the panel" bisa memulai capture layar tanpa UI panduan; pengguna bingung dan hanya bisa Stop dari notifikasi.
- **Perbaikan:** Sebelum `ScreenCompanion.start`, cek `overlayPermission()`; jika false, tampilkan penjelasan + tombol ke `PanelSettingsScreen`/`requestOverlayPermission` dan jangan mulai capture. Jika `panelOpen()` false setelah start, hentikan companion dan tampilkan error.
- **Confidence:** Tinggi (statis).

### FUNC-C-06 — Penolakan izin notifikasi tidak pernah terdeteksi; semua notifikasi mati tanpa penjelasan
- **Severity:** Medium
- **Lokasi:** `lib/ui/home_shell.dart:117`; `android/.../BridgeActivity.kt:397-404`; `android/.../Notifications.kt:87-90`
- **Masalah:** App meminta `POST_NOTIFICATIONS` sekali di `HomeShell.initState`, tetapi tidak pernah memeriksa `areNotificationsEnabled()`/hasil request, tidak menampilkan status di Settings, dan tidak menawarkan jalan ke pengaturan notifikasi. Setelah penolakan (apalagi "Don't allow" permanen di Android 13+), `Notifications.post` hanya "silently skipped".
- **Bukti:**
  - `home_shell.dart:117`: `agent.client.requestNotifications().catchError((_) {});` — satu kali, hasil diabaikan.
  - `BridgeActivity.kt:397-403`: hanya `requestPermissions(...)` lalu `result.success(null)`; tidak ada callback hasil.
  - `Notifications.kt:88-89`: “Silently skipped when the user has not allowed notifications.”
  - Tidak ada pemakaian `areNotificationsEnabled`/`NotificationManagerCompat` di repo (grep).
- **Dampak pengguna:** Notifikasi approval/chat/task/update bisa tidak muncul tanpa penjelasan atau cara memperbaikinya dari app.
- **Perbaikan:** Simpan status izin, tampilkan row/empty-state "Notifications are off" dengan tombol ke pengaturan sistem, dan/atau cek `areNotificationsEnabled` sebelum mengandalkan notifikasi; beri tahu setelah penolakan.
- **Confidence:** Tinggi (statis; perilaku OS perlu verifikasi).

### FUNC-C-07 — Accessibility service `exported="false"` kemungkinan tidak bisa di-bind oleh sistem
- **Severity:** Medium
- **Lokasi:** `android/app/src/main/AndroidManifest.xml:159-167`; `android/.../Companion.kt:393-470`; `res/xml/companion_accessibility.xml`
- **Masalah:** `CompanionAccessibilityService` dideklarasikan `android:exported="false"` dengan `BIND_ACCESSIBILITY_SERVICE`. Layanan aksesibilitas di-bind oleh `system_server` (UID berbeda); `exported=false` membatasi binding hanya untuk UID yang sama. Deklarasi lazim untuk accessibility service adalah `android:exported="true"` (dengan permission signature tersebut). Jika benar, fitur "More precise pointing" tidak pernah aktif walau muncul di pengaturan.
- **Bukti:**
  - `AndroidManifest.xml:160-163`: `android:name=".CompanionAccessibilityService" android:exported="false" ... android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE"`.
  - `companion_screen.dart:176-196` menjanjikan pembacaan elemen bila layanan diaktifkan.
  - `Companion.kt:400-405` hanya mengecek `ENABLED_ACCESSIBILITY_SERVICES`, bukan apakah service benar-benar ter-bind (`instance != null`).
- **Dampak pengguna:** Sorotan tidak presisi; `a11yTree` selalu kosong; pengguna mengaktifkan layanan yang tampak "On" tetapi tidak berfungsi.
- **Perbaikan:** Ubah `android:exported="true"` (tetap dengan permission `BIND_ACCESSIBILITY_SERVICE`), lalu verifikasi `onServiceConnected` benar-benar terpanggil. *Perlu verifikasi runtime di perangkat.*
- **Confidence:** Sedang (perlu konfirmasi perilaku binding Android).

### FUNC-C-08 — Cek update "otomatis tiap beberapa jam" sebenarnya hanya saat app dibuka
- **Severity:** Medium
- **Lokasi:** `lib/agent/updater.dart:72`, `:141-145`; `lib/ui/home_shell.dart:128-159`, `:182-186`
- **Masalah:** `_autoInterval` 6 jam dan `dueForAutoCheck` hanya dievaluasi di `_startUpdates()` yang berjalan sekali dari `HomeShell.initState`. `Updater.onResume()` hanya me-refresh status download, tidak memanggil `check()`. Tidak ada timer periodik.
- **Bukti:**
  - `updater.dart:72`: `static const _autoInterval = Duration(hours: 6);`
  - `home_shell.dart:155-159`: `if (!updater.dueForAutoCheck) return; ... await updater.check();` — hanya di `_startUpdates`.
  - `home_shell.dart:182-183`: `if (state == AppLifecycleState.resumed) { Updater.instance.onResume()... }` — tidak ada cek update.
- **Dampak pengguna:** README `README.md:100-101` "on its own every few hours" tidak benar bila app tidak di-restart; update hanya terdeteksi saat cold start.
- **Perbaikan:** Tambahkan timer periodik (mis. cek saat resume jika `dueForAutoCheck`) atau panggil `check()` dari `onResume` dengan throttle; perbarui README bila memang hanya saat buka.
- **Confidence:** Tinggi (statis).

### FUNC-C-09 — "Sync now" tidak menangani kegagalan; error hilang tanpa feedback
- **Severity:** Low
- **Lokasi:** `lib/ui/sync_screen.dart:83-88`, `:188-196`
- **Masalah:** `_syncNow()` melakukan `await it.syncNow()` dan `await it.refreshSync()` tanpa `try/catch`. Baris "Sync now" memanggilnya langsung. Jika host gagal (offline, token kedaluwarsa, GitHub error), exception menjadi unhandled async error; UI tidak menampilkan snackbar/error state dan status bisa tetap "Syncing…".
- **Bukti:**
  - `sync_screen.dart:83-85`: `Future<void> _syncNow() async { await it.syncNow(); await it.refreshSync().catchError((_) {});`
  - `sync_screen.dart:196`: `onTap: s.running ? null : _syncNow`.
- **Dampak pengguna:** Menekan "Sync now" tampak tidak terjadi apa-apa saat gagal; pengguna tidak tahu penyebabnya.
- **Perbaikan:** Bungkus di `try/catch/finally`, tampilkan `friendlyError`, refresh status di `finally`, dan tampilkan error di layar seperti `lastError`.
- **Confidence:** Tinggi (statis).

### FUNC-C-10 — Halaman lisensi/open-source tidak ada meski string dan maksudnya ada
- **Severity:** Low
- **Lokasi:** `lib/ui/settings_hub.dart:612-638`; `lib/ui/i18n.dart:1521-1524`
- **Masalah:** Bagian About hanya berisi App updates, Changelog, info workspace, Storyset credit, dan Restart. String `Licenses`, `Open-source licenses`, `Third-party`, `App license` ada di i18n tetapi tidak dipakai di mana pun; tidak ada `showLicensePage`/`LicensePage`.
- **Bukti:**
  - `settings_hub.dart:612-638`: item About tanpa baris lisensi.
  - `i18n.dart:1521-1524`: `'Licenses'`, `'Open-source licenses'`, `'Third-party'`, `'App license'`.
  - `grep -rn "'Licenses'" lib --include=*.dart` hanya menemukan `i18n.dart`.
- **Dampak pengguna:** Tidak ada halaman atribusi/lisensi open-source (termasuk pi, Termux, Lucide, Storyset) yang biasanya diwajibkan; harapan "About/licenses" pada scope tidak terpenuhi.
- **Perbaikan:** Tambahkan baris "Licenses" di About yang membuka `showLicensePage` dan/atau halaman lisensi pihak ketiga; gunakan string yang sudah ada.
- **Confidence:** Tinggi (statis).

### FUNC-C-11 — Label widget/a11y Android selalu Bahasa Indonesia, tidak mengikuti bahasa app
- **Severity:** Low
- **Lokasi:** `android/app/src/main/res/values/strings.xml:7-12`; `android/.../Notifications.kt:29-36`
- **Masalah:** Label/description widget ("Tanya Cepat", "Status Agent", "GripHub Pendamping Layar") dan deskripsi aksesibilitas ditulis Indonesia di `values/` tanpa `values-en/`. Sementara notifikasi native sudah punya mekanisme `t(en, id)` yang membaca `ui.json`. Untuk pengguna English, widget picker dan pengaturan aksesibilitas tetap menampilkan teks Indonesia.
- **Bukti:**
  - `strings.xml:7-12`: `widget_ask_label` = “Tanya Cepat”, `widget_status_label` = “Status Agent”, `companion_a11y_label` = “GripHub Pendamping Layar”.
  - `Notifications.kt:30-36`: `fun t(context, en, id) = if (indonesian(context)) id else en`.
  - Tidak ada direktori `res/values-en/`.
- **Dampak pengguna:** Inkonsistensi bahasa pada integrasi OS untuk pengguna English (fitur "English and Bahasa Indonesia").
- **Perbaikan:** Tambahkan `values-en/strings.xml`, atau pilih teks dari snapshot/`ui.json` untuk widget; untuk label statis Android gunakan resource per-locale.
- **Confidence:** Tinggi (statis).

### FUNC-C-12 — Isi changelog tetap Bahasa Indonesia saat UI English
- **Severity:** Low
- **Lokasi:** `CHANGELOG.md:1-9`; `lib/ui/changelog_screen.dart:340-343`
- **Masalah:** Hanya label grup (`New/Improved/Fixed/Security`) yang diterjemahkan lewat `tr()`. Judul, deskripsi, dan seluruh bullet changelog ada dalam Bahasa Indonesia; pengguna English membaca changelog Indonesia.
- **Bukti:**
  - `CHANGELOG.md:1-9`: `# Riwayat Perubahan GripHub`, `**Baru**`, `**Ditingkatkan**`, dst.
  - `changelog_screen.dart:340-343`: `ChangeKind.added => (... tr('New'))` — hanya heading grup yang di-`tr`.
- **Dampak pengguna:** Fitur changelog (setelah update, dan Settings → Changelog) tidak konsisten dengan bahasa app.
- **Perbaikan:** Sediakan changelog English (asset terpisah atau struktur per-bahasa) dan pilih berdasarkan `Appearance.instance.language`; minimal tandai bahwa changelog hanya tersedia dalam Indonesia.
- **Confidence:** Tinggi (statis).

### FUNC-C-13 — Verifikasi SHA-256 APK update bersifat opsional; bisa tidak terjadi sama sekali
- **Severity:** Low
- **Lokasi:** `lib/agent/updater.dart:183-191`; `android/.../Updater.kt:185-189`; `README.md:102`
- **Masalah:** Hash hanya diambil dari field `digest` GitHub; jika field tidak ada/bukan `sha256:`, `sha256` menjadi `null`. Sisi Kotlin hanya memverifikasi bila `expected` tidak kosong. README menjanjikan "its SHA-256 is checked before the installer opens", tetapi jalur tanpa digest tetap membuka installer tanpa verifikasi.
- **Bukti:**
  - `updater.dart:191`: `sha256: digest != null && digest.startsWith('sha256:') ? digest.substring(7) : null,`
  - `Updater.kt:185-186`: `val expected = prefs.getString("sha256", null); if (!expected.isNullOrEmpty() && sha256(file) != expected) { ... }`
  - `README.md:102`: “its SHA-256 is checked before the installer opens.”
- **Dampak pengguna:** Pada release/asset yang tidak menyediakan `digest`, update terpasang tanpa pemeriksaan integritas yang dijanjikan. *Perlu verifikasi runtime/API* apakah semua asset rilis saat ini punya `digest`.
- **Perbaikan:** Wajibkan digest (batalkan/peringatkan bila tidak ada) atau unduh `SHA256SUMS.txt` yang sudah dipublikasikan workflow dan bandingkan di sana; ubah README bila verifikasi bersifat best-effort.
- **Confidence:** Sedang (statis jelas; ketersediaan digest di API perlu dicek).

---

## C. Catatan Verifikasi Runtime

Hal yang tidak bisa dipastikan tanpa perangkat/SDK dan harus diuji di Android:

1. **Camera (FUNC-C-02):** apakah `ImageSource.camera` benar-benar melempar SecurityException dengan manifest saat ini.
2. **Accessibility service (FUNC-C-07):** apakah `exported=false` menghalangi bind system; cek `instance` setelah toggle di Settings → Accessibility.
3. **Update digest (FUNC-C-13):** apakah `digest` selalu ada pada asset `seseegy/griphub-releases` dan apakah SHA-256 benar-benar dibandingkan sebelum installer.
4. **Download progress (FUNC-C-03):** konfirmasi tidak ada mekanisme lain yang memicu `_refreshDownload` selama sheet terbuka.
5. **Background job notification:** apakah notifikasi "agent done" setelah hasil job dianggap cukup oleh spec; tidak ada notifikasi job khusus di kode.
