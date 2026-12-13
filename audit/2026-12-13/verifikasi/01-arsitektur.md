# Verifikasi Independen — 01-arsitektur.md (ARS-01 s/d ARS-12)

- Repo: `/tmp/opencode/griphub-audit`, branch `audit/2026-12-13`.
- **Catatan HEAD:** `HEAD = e62a5a1`, bukan `9f6c700`. `git diff --stat 9f6c700..HEAD` menunjukkan **hanya 17 file di `audit/` yang ditambahkan**; tidak ada perubahan pada `lib/`, `agent/`, `android/`, `test/`. Jadi kode yang diverifikasi identik dengan 9f6c700.
- Metode: baca path:baris, cocokkan kutipan, baca konteks, cari call site/mitigasi/test. Tanpa runtime (Flutter/Kotlin toolchain tidak dijalankan).
- Read-only: tidak ada file repo yang diubah.

## Tabel verdict

| ID | Verdict | Lokasi dicek | Catatan bukti | Severity asli → koreksi |
|---|---|---|---|---|
| ARS-01 | VALID | `agent/src/host.ts:2030`, `:2038`, `:119-163`, `:121`; hitung seluruh file | 3.334 baris ✓; 81 `function` top-level ✓; 42 `^let ` ✓. `handle()` :2030, `switch` :2038, berakhir sebelum `taskLog` :3012 → ±982 baris ✓. `case "` di dalam handle = **174**, klaim 173 (selisih 1, tidak material). State :119-163 (session/jobs/router/memory/subagents/container/preview/autobackup) cocok. Dampak "test harus menyalakan seluruh host" didukung `agent/test/router-host.mjs` + `build-harness.mjs` yang membundel `host.ts` utuh. | High → **High** (tetap) |
| ARS-02 | VALID | `agent/src/integrations.ts:351`, `:656`, `:1102`, `:1176`, `:1526`, `:1702`; hitung method | File 1.813 baris ✓; `class Integrations` :351, tutup :1702 → 1.351 baris ✓; **33 method + constructor** ✓. Method mencakup settings (:383/:441), search key (:525-557), GitHub+device flow (:656-953), repo/clone (:978/:1049), SSH (:1093-1146), Vercel (:1176), Cloudflare (:1193-1210), deploy (:1291/:1526), CI watch (:1429/:1492). `run/gitRun/walk` di :1713/:1759/:1779 ✓. Klaim "tujuh tanggung jawab" padahal daftar 9 domain — retoris, bukan salah material. | High → **High** (tetap) |
| ARS-03 | VALID | `lib/agent/agent_controller.dart:33`, `:429`, `:490`, `:755`, `:876`; banner seksi; anggota kelas | 1.596 baris ✓; `class AgentController` :33 ✓; `boot()` :429, `send()` :490, `newSession()` :755, `decideMemory()` :876 ✓. Tepat **8 banner seksi** (Lifecycle, Conversation, Offline, Browsing, Memory, Models, Follow-ups, Event handling) ✓. Anggota publik terhitung **±114–136** (klaim ±136 masuk rentang). 50 `notifyListeners()` dan 39 file UI memakai `ListenableBuilder`/`AnimatedBuilder` mendukung dampak rebuild luas. | Medium → **High** — API publik & blast radius lebih besar dari `Integrations` yang diberi High; kalibrasi tidak konsisten. |
| ARS-04 | VALID | `lib/agent/agent_controller.dart:46`; `lib/agent/remote_mode.dart:22`, `:24`, `:172`, `:431` | `late final remote = RemoteMode(this)` ✓; `RemoteMode(this.agent)` :22 ✓; `final AgentController agent` :24 ✓; `agent.restart()` :172 ✓ (juga :241/:389/:418); `agent.fs = RemoteFs(...)` :431 ✓; akses `agent.client` :60/:75/:137/:197. Siklus dua arah nyata dan `RemoteMode` tidak bisa dikonstruksi tanpa controller. | Medium → **Medium** (tetap) |
| ARS-05 | PARTIAL | `lib/ui/chat_screen.dart:28`, `panel_screen.dart:12`, `chat_extras.dart:34`, `tasks_screen.dart:8`, `message_views.dart:27`, `companion_screen.dart:11`, `read_only_chat.dart:6` | Semua baris impor **cocok persis**; 3 siklus terbukti: `chat ⇄ panel`, `chat → chat_extras → tasks → chat`, `message_views → companion → read_only → message_views`. Namun dampak "layar tidak dapat dipakai ulang/diuji terisolasi" **tidak benar untuk Dart**: impor melingkar legal dan tidak menghalangi impor/test; efeknya refactor/analisis, bukan kegagalan fungsi. Catatan kecil: `LiveDot` didefinisikan di `read_only_chat.dart:99`, bukan `companion_screen.dart`. | Medium → **Low** — siklus impor UI tanpa dampak runtime; masalah nyata tetapi severity/dampak berlebihan. |
| ARS-06 | VALID | `android/.../BridgeActivity.kt:35`, `:168`; `AgentRuntime.kt:24`, `:60`, `:219`, `:276` | `BridgeActivity` 683 baris ✓; class :35 ✓; **`when (call.method)` ada di :172, bukan :168** (:168 adalah `}` penutup override, meleset 4 baris). Cabang `->` dalam switch ≈**38**, klaim 35 (undercount). `AgentRuntime` object :24, `prepareEnvironment` :60, `extractAssets` :219, `linkBinaries` :276, `exportTrustedCerts` :258 ✓ — empat tanggung jawab tercampur benar. | Medium → **Medium** (tetap) |
| ARS-07 | VALID | `agent_backend.dart:43`, `agent_client.dart:58`, `companion.dart:18`, `widget_sync.dart:49`, `companion_screen.dart:106`, `app_lock.dart:40`; grep seluruh `lib/` | Tepat **5 deklarasi literal** `MethodChannel('griphub/agent')`: agent_backend, companion, widget_sync, companion_screen, app_lock ✓. `agent_client.dart:58` bukan deklarasi ulang melainkan `static const _method = PlatformBackend.method` (referensi) — daftar 6 path berisi 1 path yang salah kategori, tetapi jumlah 5 tetap benar. 2 file UI memanggil kanal langsung ✓. Catatan: `setSecure` sudah ada di `AgentClient:259`, tetapi `_method`-nya juga channel statis, sehingga perbaikan "pindah ke AgentClient" tidak otomatis membuatnya fakeable. | Medium → **Medium** (tetap) |
| ARS-08 | VALID | 13 path:baris pada `updater/transfer_dialog/box_screen/files_screen/subagent_settings/image_settings/image_tool_card/agent_fs/remote_mode/auto_backup` | Semua baris kutipan **cocok**. Format byte 4 salinan dengan ambang/desimal berbeda ✓ (updater 1 desimal MB, transfer 1, box melewati B, files 1 desimal KB+GB). `_newKey()` 32-byte di remote_mode:402 & auto_backup:289 **identik byte-per-byte** ✓. `baseName/joinPath` vs `_baseName/_join` duplikat ✓. 4 himpunan ekstensi gambar: `sent_attachments.dart:11`, `chat_extras.dart:134`, `git_screen.dart:1067`, `files_screen.dart:20` — isi berbeda ✓. Nuansa: 3 `_credits` identik hanyalah wrapper satu baris atas `formatCredits` bersama, jadi dampak "kredit tidak konsisten" berlebihan; duplikasi ukuran/gambar tetap nyata. | Low → **Low** (tetap) |
| ARS-09 | VALID | `lib/agent/agent_fs.dart:303`; `agent/src/visiontranslate.ts:22` | `freeCopyPath` :303 ada, dan grep seluruh repo (di luar dokumen audit) = **0 call site** ✓. `VisionMode` :22 ada, **0 referensi** di `lib/`, `test/`, `agent/src` ✓. Keduanya benar-benar dead code. | Low → **Low** (tetap) |
| ARS-10 | PARTIAL | `android/.../Notifications.kt:29-36`; `lib/ui/i18n.dart:8` | `t()` :36 dan `indonesian()` :29-34 cocok; `tr()` i18n :8 cocok; dua sumber kebenaran nyata (Kotlin `t()` vs Dart `tr()`). Tetapi angka **"53 pasangan" salah**: hanya **16 call site `Notifications.t(...)`** + 6 label kanal via helper lokal = **±22 pasangan** (grep literal bilingual di seluruh Kotlin ±23). Jumlah kunci i18n juga bukan 1.942: map `_id` berisi **±2.011 entri** (1.942 di antaranya berkutip tunggal); 1.942 adalah undercount, bukan salah besar. | Low → **Low** (tetap) |
| ARS-11 | VALID | `lib/ui/message_views.dart`, `home_shell.dart`, `chat_extras.dart`; `lib/ui` | 1.978 / 1.954 / 1.501 baris ✓; 32 / 23 / 19 class ✓; **83 file `.dart` datar** di `lib/ui` ✓. Kutipan :36 `UserMessageView`, :809 `TurnCostSheet`, :1240 `ToolCallView` cocok ✓. Isi `message_views.dart` memang mencampur bubble, markdown, code block, thinking, tool call, compaction, job, notice, error ✓. Model `Attachment` berada di `chat_extras.dart:42` (file widget) ✓. | Low → **Low** (tetap) |
| ARS-12 | VALID | `updater.dart:66`, `panel.dart:7`, `companion.dart:16`, `sent_attachments.dart:34`, `drafts.dart:13`, `offline_prompts.dart:72`, `todos.dart:147`, `theme.dart:205`, `predictive_back.dart:26`; `agent_controller.dart:46` | 9 baris singleton `static final instance = X._()` **semua cocok** ✓. `AgentController(this.client)` dan `Features(this.client)` memakai konstruktor ✓. Nuansa: `Integrations` Dart (`lib/agent/integrations.dart:309`) juga dibuat di dalam controller (`late final integrations = Integrations(client)`), jadi bukan contoh "di-inject" murni; pola campuran tetap terbukti. | Info → **Info** (tetap) |

## Ringkasan

- **VALID: 10** — ARS-01, 02, 03, 04, 06, 07, 08, 09, 11, 12.
- **PARTIAL: 2** — ARS-05 (dampak/severity berlebihan; siklus tetap nyata), ARS-10 (jumlah "53 pasangan" salah; isu dua sumber kebenaran nyata).
- **INVALID: 0.**
- **TIDAK_TERVERIFIKASI: 0.**

### Daftar masalah

- **PARTIAL:** ARS-05, ARS-10.
- **INVALID:** tidak ada.
- **Severity naik:** ARS-03 Medium → High (god object terbesar; konsisten dengan ARS-02).
- **Severity turun:** ARS-05 Medium → Low (impor melingkar legal di Dart, tanpa dampak runtime).

### Kesalahan kutipan/angka yang dicatat (tidak mengubah verdict)

| ID | Klaim | Aktual |
|---|---|---|
| ARS-01 | 173 `case` | 174 `case` di dalam `handle()` |
| ARS-06 | `when (call.method)` di `:168`; 35 cabang | `:172` (meleset 4 baris); ±38 cabang |
| ARS-07 | `agent_client.dart:58` disebut deklarasi ulang | Itu `PlatformBackend.method`, bukan deklarasi literal; total deklarasi tetap 5 |
| ARS-10 | 53 pasangan string; 1.942 kunci i18n | ±22 pasangan; ±2.011 entri `_id` |
| ARS-05 | `LiveDot` di `companion_screen.dart` (implisit dari saran) | Didefinisikan di `read_only_chat.dart:99` |
| ARS-08 | Kredit tidak konsisten | 3 wrapper identik memakai `formatCredits` bersama; duplikasi sepele |

### Batasan

Verifikasi statis (baca kode + hitung grep); tidak ada `flutter analyze`, `dart test`, `tsc`, atau build Android. Klaim yang murni butuh runtime (mis. jumlah rebuild aktual) tidak dinilai sebagai temuan baru, hanya dicek dukungan strukturalnya.
