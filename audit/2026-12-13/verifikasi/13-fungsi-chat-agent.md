# Verifikasi Independen — Fungsi Chat & Agent (13)

- Repo: `/tmp/opencode/griphub-audit` @ `e62a5a1` (HEAD saat verifikasi). `git diff 9f6c700..HEAD` hanya menambah file `audit/`; kode yang diaudit identik dengan `9f6c700`.
- Sumber temuan: `/tmp/opencode/griphub-audit-findings/13-fungsi-chat-agent.md`.
- Metode: trace ulang UI → controller/client → `agent/src`/Android; untuk API pi, paket `@earendil-works/pi-coding-agent@1.3.0` diunduh ke `/tmp/opencode/pi-sdk` (di luar repo) lalu `getUserMessagesForForking()`/`reload()` dibaca. Tidak ada file repo yang diubah. Flutter/app tidak dijalankan.
- Verdict: **VALID 9, PARTIAL 2, INVALID 1, TIDAK_TERVERIFIKASI 0** (12 ID).

## A. Verifikasi Temuan

| ID | Verdict | Lokasi dicek | Catatan bukti | Severity asli → koreksi |
|---|---|---|---|---|
| FUNC-A-01 | **INVALID** | `lib/agent/agent_controller.dart:430-444`; `lib/main.dart:21-27`; `android/.../BridgeActivity.kt:97-101`; `android/.../Panel.kt:37-50`; `android/.../AgentRuntime.kt:115-116`; `agent/src/host.ts:2152-2154` | Premis “host lokal hidup, UI/controller dibuat ulang” tidak terjadi. (1) `AgentController` dibuat sekali di `main()` per Flutter engine. (2) `MainActivity`/`PanelActivity` memakai **cached engine** `EngineHolder` dan `shouldDestroyEngineWithHost() = false`; activity recreation (rotasi/config/destroy) memakai engine yang sama, jadi controller, `features.approvals`, dan kartu approval tetap hidup. (3) Host lokal ada di proses aplikasi yang sama; jika proses mati, host ikut mati dan tidak ada approval tertunda. `client.isRemote` pada `boot()` memang disengaja: hanya server yang host-nya bisa hidup melewati proses app. Jalur server diuji `test/remote_resync_test.dart` dan berfungsi. | High → **— (INVALID)** |
| FUNC-A-02 | **PARTIAL** | `lib/agent/agent_controller.dart:283-305`, `512-513`, `556-583`; `lib/agent/offline_prompts.dart`; `test/offline_queue_test.dart:180-210`; `test/resync_chat_test.dart:84-105` | Mekanisme filter `session` benar, tetapi skenario utama salah. Restart host server tidak menghilangkan sesi: `resync()` membuka kembali `sessionFile` lama (`open_session`), dan `sessionId` tersimpan di header sesi (pi `SessionManager.open`), jadi ID tidak berubah. Test “opening the chat its messages were kept for sends them” membuktikan prompt tampil dan terkirim saat chat-nya dibuka, juga setelah resync. Prompt hanya yatim bila file chat memang **dihapus** (atau sementara tak terlihat saat host sibuk di chat lain, lalu terkirim saat chat itu dibuka). | Medium → **Low** |
| FUNC-A-03 | **VALID** | `lib/ui/chat_screen.dart:1014`, `650-666`; `lib/agent/features.dart:445-449`; `agent/src/host.ts:2196-2202`; pi SDK `dist/core/agent-session.js:3396-3409`, `session-manager.js:1107` | SDK `getUserMessagesForForking()` memindai `sessionManager.getEntries()` — **seluruh entry file**, termasuk pesan yang sudah diringkas (compaction) dan cabang lama. UI membangun `entries` dari `s.messages` (konteks cabang aktif; pesan lama menjadi `CompactionEntry`), jadi ordinal `UserEntry` tidak 1:1 dengan `forkPoints`. Pada chat ter-compact, user pertama yang terlihat memetakan ke user tertua yang sudah diringkas; teks/entryId yang dipakai salah. Tidak perlu runtime. | Medium → **Medium** (keyakinan naik: High) |
| FUNC-A-04 | **VALID** | `lib/ui/chat_screen.dart:608-612`, `650-666`; `lib/agent/models.dart:149-160`; `agent/src/host.ts:2198-2209`; `lib/agent/sent_attachments.dart` | `edit_message`/`fork_session` hanya mengembalikan `editorText`; `_prefill(text)` hanya mengisi kolom teks. `attachments`/`images` tidak diisi ulang dari `SentAttachment`. File lama tetap ada di disk sehingga bisa dilampirkan manual, tetapi konteks visual/file hilang dari kiriman baru. | Medium → **Low** |
| FUNC-A-05 | **VALID** | `lib/ui/home_shell.dart:1527-1532`, `1567`; `lib/agent/models.dart` (`SessionSummary.title`) | Filter hanya `title` + `cwd`. `title` = nama chat atau baris pertama `firstMessage`, jadi pesan pertama ikut terbaca; isi pesan lain tidak. Tidak ada perintah host pencarian teks penuh (`session_read` hanya baca satu file). Hint “Search anything” overpromise. | Medium → **Low** |
| FUNC-A-06 | **VALID** | `lib/ui/chat_screen.dart:704-753`; `lib/ui/chat_extras.dart:1325`, `1352-1363`; `lib/ui/chat_export.dart:116`; grep `showChatExport` | Satu-satunya pemanggil `showChatExport` ada di sheet “Project tools”. Untuk `isChat`, app bar hanya `ConnectionChip` + `SizedBox.shrink()`; tidak ada overflow/menu lain. Chat mode tidak punya jalan ekspor Markdown. | Medium → **Low** |
| FUNC-A-07 | **VALID** | `lib/ui/chat_extras.dart:146-186`; `lib/ui/chat_screen.dart:242-250`, `837-842`; `agent/src/gitops.ts:68-80`; `agent/src/checkpoints.ts:18`/`77` | Lampiran disalin ke `$cwd/.attachments/<stamp>_<i>_<nama>`; tidak ada `.gitignore`/`info/exclude` aplikasi (daftar `EXCLUDES` checkpoint juga tidak memuatnya) dan tidak dibersihkan. `git status --porcelain -uall` menandai `??`; `ReviewBanner` memakai `st.files.length`, jadi folder lampiran tampil sebagai perubahan proyek dan bisa ikut di-commit. | Medium → **Medium** |
| FUNC-A-08 | **VALID** | `lib/ui/chat_extras.dart:158-186`; `lib/ui/chat_screen.dart:364-367`; `lib/ui/chat_extras.dart:253-264` | Tidak ada validasi ukuran. `length >= 0 && length < 8 MB` hanya memutuskan gambar dikirim sebagai `images` atau **diam-diam** masuk `paths`; file non-gambar tak dibatasi. Catatan: galeri/kamera di-resize `ImagePicker` (maxWidth 2048/2400), jadi pemicu realistis adalah “Files”/clipboard; tetap tanpa notice dan tanpa batas upload. | Medium → **Low** |
| FUNC-A-09 | **PARTIAL** | `agent/src/host.ts:2990-3004` vs `2776-2788`; `lib/ui/skills_screen.dart:82-120`; `lib/ui/home_shell.dart:393`, `506-511` | Asimetri kode benar: `skills_install`/`skills_remove` memanggil `await s.reload()` tanpa cek `isStreaming`, sedangkan `mcp_save`/`mcp_delete` menjaga `if (!s.isStreaming)`. Skills dapat dibuka lewat tab bawah saat agent bekerja, dan tidak ada guard `busy` di layar. Namun `Session.reload()` pi 1.3.0 **tidak** memanggil `abort`; ia membangun ulang extension/tool runtime. Dampak “turn berhenti/kacau” belum terbukti tanpa uji runtime pada turn aktif. | Medium → **Low** |
| FUNC-A-10 | **VALID** | `lib/ui/chat_screen.dart:550-592`; `lib/ui/chat_extras.dart:261-264` | `finally` menghapus file kamera apa pun hasilnya: consent ditolak (`return null`), hasil `null`, atau `scanDocument` melempar error → foto tetap dihapus, bertentangan dengan komentar “deleted once read”. File ini salinan sementara kamera (bukan galeri), jadi dampaknya pengguna harus memotret ulang. | Low → **Low** |
| FUNC-A-11 | **VALID** | `lib/ui/chat_screen.dart:308-316`, `328-334` | `_findMention` menelan error menjadi `[]`; `_loadSlash` memakai `catch (_) {}`. Tidak ada snackbar/status; menu hanya kosong/tidak muncul. `@` memang hanya untuk coding chat, tetapi kegagalan host tetap tak terlihat. | Low → **Low** |
| FUNC-A-12 | **VALID** | `README.md:55`; `lib/ui/chat_screen.dart:1010-1035`, `615-625`; `lib/ui/message_views.dart:37-62`, `436+` | Menu long-press hanya dipasang pada `UserEntry` (`_userMenu`); `AssistantEntry` memakai `AssistantMessageView` tanpa `onLongPress`, dan satu-satunya “Fork from here” ada di menu user. Klaim README “on any message” tidak terpenuhi. | Low → **Low** |

## B. Verifikasi Matriks Fitur

Status dipertahankan kecuali dua koreksi (tebal).

| Fitur | Status asli | Status verifikasi | Bukti/catatan |
|---|---|---|---|
| Kirim pesan | Berfungsi | Berfungsi | `chat_screen:364-425`; `agent_controller:490-503`; `host:2054-2090`. Kosong ditolak; server putus → `_hold`. |
| Streaming balasan | Berfungsi | Berfungsi | `_applyDelta` menangani text/thinking/toolcall (`agent_controller:1470-1505`); UI live. |
| Stop/abort | Berfungsi | Berfungsi | `chat_screen:1397-1405`; `host:2136-2145`; offline memberi pesan. |
| Retry | Berfungsi | Berfungsi | `chat_screen:1109-1112`; `host:2092-2129` (lanjut turn gagal / kirim ulang prompt yang tak masuk history). |
| Edit-and-resend | Sebagian | Sebagian | A-03 (entryId salah) dan A-04 (lampiran tak kembali). |
| Fork chat | Sebagian | Sebagian | A-03/A-12; hanya dari pesan user. |
| Message queue | Berfungsi | Berfungsi | `host:2079-2085`; `promptqueue.ts`; `chat_screen:1082-1091`; `prompt_queue_remove` + cancel. |
| Plan mode | Berfungsi | Berfungsi | `guard.ts:380-400` memblokir non-read; `host:2063-2066`, `2182-2193`; hanya coding (PlanBar disembunyikan untuk chat). |
| Approval modes | Berfungsi | Berfungsi | `settings_hub:343-345` (`auto` dikonfirmasi); `guard.ts:398-410`; `host:2974`. |
| Kartu approval + Always/Deny | Berfungsi | Berfungsi | `chat_extras:717-881`; `features.dart:406-419` (disable + reinsert saat gagal); `guard.ts:309-317`. |
| Restore approval (server/HP) | Sebagian | **Berfungsi** | A-01 INVALID: HP memakai cached engine/controller yang sama; server restore di `resync()`/`boot()` diuji `remote_resync_test.dart`. |
| Lampiran file/gambar | Sebagian | Sebagian | A-07 (`.attachments` masuk git status) dan A-08 (tanpa batas/notice). |
| Paste gambar/teks | Berfungsi | Berfungsi | `chat_screen:475-533`; `chat_extras:79-131`; keyboard insertion `BridgeActivity.kt:352-365`. |
| Voice input | Berfungsi | Berfungsi* | `BridgeActivity.kt:334-349`; `agent_client:211`; error `unavailable` ditampilkan. *Perlu uji perangkat untuk recognizer. |
| Vision (baca gambar) | Perlu verifikasi | Perlu verifikasi | UI consent `chat_screen:553-593`; `host:2289-2305`; hasil bergantung model/router — belum dijalankan. |
| Batas ukuran lampiran | Tidak berfungsi | Tidak berfungsi | Hanya cutoff 8 MB untuk memilih image vs path; tanpa validasi/notice; file non-gambar bebas (A-08). |
| Markdown/kode/highlight | Berfungsi | Berfungsi | `message_views:929-1023` (`flutter_markdown_plus`); `code_view.dart:92-149` (`highlight`). |
| Live HTML preview | Berfungsi | Berfungsi | `message_views:1315-1342`, `1436-1448`; `preview_screen.dart:64-110`; debounce 1,5 s. |
| Tool call cards | Berfungsi | Berfungsi | `message_views:1240-1477`: status, args live, diff, output, gambar hasil tool, stop job. |
| Error/loading/empty state | Sebagian | Sebagian | Empty/retry/spinner ada (`chat_screen:770-795`, `1109-1112`); error @-mention/slash ditelan (A-11). |
| Tool read/write/edit/bash | Berfungsi | Berfungsi | `host.ts:113` `TOOLS`; `guard.ts:196-214` menilai risiko per tool. |
| Background job | Berfungsi | Berfungsi | `jobs.ts:289-327`; `host.ts:856-916` (`sendCustomMessage` + triggerTurn); `message_views:1461-1476`. |
| Web search/fetch | Berfungsi | Berfungsi | `host.ts:509-511`; `web.ts:508-533`, `657`; fallback DuckDuckGo/Brave/HTML. |
| Checkpoint & undo | Berfungsi | Berfungsi | `guard.ts:485`; `checkpoints.ts:155-203`; `changes_screen.dart:115-145` (restore menyimpan checkpoint pembalik). |
| Subagent | Berfungsi | Berfungsi | `host.ts:2172-2181` (stop/queue/approval); `subagent.ts:971-1013`; `subagent_card.dart:454-563`. |
| Skills install/catalog | Sebagian | Sebagian | `skills_screen:82-120`; `host:2990-3004`; `skills.ts:137-155`. Instal/cari/hapus tersambung; risiko reload saat streaming (A-09, butuh runtime). |
| MCP server (stdio/http) | Berfungsi | Berfungsi | `mcp.ts:74-176`; `mcp_screen:422-457`; `host:2776-2788` menunda rebuild saat streaming. |
| Memory | Berfungsi | Berfungsi | `host:2307-2360`; `memory.ts`; `memory_screen:110-121`; snapshot per chat di system prompt. |
| Schedules | Berfungsi | Berfungsi | `tasks_screen:145-200`, `693-747`; `runs.ts:246-296`; interval minimum 15 menit; run now; trigger GitHub. |
| Offline prompts | Sebagian | **Berfungsi** | A-02: restart server membuka file sesi lama (ID tetap) dan prompt terkirim saat chat dibuka (test). Edge: chat yang dihapus meninggalkan prompt yatim di JSON. |
| Chat search/export | Sebagian | Sebagian | A-05 (hanya judul/cwd) dan A-06 (export hanya di Project tools, tak ada di chat). |
| Model fallback | Berfungsi | Berfungsi | `host:924-952`; `settings_hub:121-173`; `integrations:250-251`. Catatan: `tryFallback` memakai alternatif pertama yang bukan model aktif; rantai tidak diiterasi otomatis dalam satu kegagalan. |
| Smart router | Berfungsi | Berfungsi | `host:958-1060`, `2368-2380`; `smartrouter_screen:84-188`; pilih model manual mematikan `auto`; log keputusan. |

**Ringkasan matriks setelah verifikasi:** Berfungsi **25**, Sebagian **6**, Tidak berfungsi **1**, Perlu verifikasi **1** (total 33).
Koreksi status: Restore approval `Sebagian → Berfungsi`; Offline prompts `Sebagian → Berfungsi`. Skills tetap `Sebagian` karena A-09 belum tervalidasi runtime.

## C. Ringkasan

- **INVALID:** FUNC-A-01 — bug approval lokal tidak ada karena cached Flutter engine + controller hidup bersama host; host lokal tidak bisa hidup tanpa controller/proses yang sama. Matriks “Restore approval” dikoreksi ke **Berfungsi**.
- **PARTIAL:** FUNC-A-02 — filter sesi benar, tetapi restart server tidak menghilangkan sesi; prompt tetap tampil/terkirim saat chat dibuka. Hanya chat yang dihapus yang meninggalkan prompt yatim. Severity Medium → Low; matriks “Offline prompts” → **Berfungsi**.
- **PARTIAL:** FUNC-A-09 — asimetri guard `reload()` benar, tetapi dampak terhadap turn aktif belum terbukti (pi `reload()` tidak abort). Perlu uji runtime: install skill saat streaming.
- **VALID dengan koreksi severity:** A-03 tetap Medium (bahkan keyakinan naik: mapping indeks terbukti dari SDK); A-04 Low; A-05 Low; A-06 Low; A-07 Medium; A-08 Low; A-10/A-11/A-12 Low.
- **Tidak ada** temuan baru/fix yang ditambahkan; hanya verifikasi klaim dan status.
