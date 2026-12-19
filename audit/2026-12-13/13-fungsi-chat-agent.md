# Audit Fungsi Chat & Agent — GripHub AI Agent

- Repo: `/tmp/opencode/griphub-audit` (READ-ONLY, tidak ada perubahan)
- HEAD: `9f6c700` (“Release v1.0.137: version the changelog, empty the release notes”)
- Metode: trace statis README → `lib/ui` → `lib/agent` → `agent/src` → test terkait. Flutter SDK tidak tersedia; app/test tidak dijalankan. Klaim yang butuh perangkat/runtime ditandai **perlu verifikasi runtime**.
- Spesifikasi: `README.md` baris 37–66 (khususnya 53–58 “Agent controls”, 59–60 “Everyday use”, 63, 66).

## A. Matriks Fitur

| Fitur | Status | Bukti path:baris | Catatan |
|---|---|---|---|
| Kirim pesan | Berfungsi | `lib/ui/chat_screen.dart:364-425`, `lib/agent/agent_controller.dart:490-503`, `agent/src/host.ts:2054-2090` | Teks kosong/attachment kosong ditolak; pada server yang putus pesan disimpan sebagai offline prompt. |
| Streaming balasan | Berfungsi | `lib/agent/agent_controller.dart:1297-1315`, `1470-1505`; `lib/ui/message_views.dart:606-688` | Delta teks/thinking/toolcall diterapkan; typewriter hanya saat live. |
| Stop/abort | Berfungsi | `lib/ui/chat_screen.dart:1397-1405`, `agent/src/host.ts:2138-2144` | Offline: tombol memberi pesan, tidak pura-pura berhasil. |
| Retry | Berfungsi | `lib/ui/chat_screen.dart:1109-1112`, `lib/agent/agent_controller.dart:1061-1080`, `agent/src/host.ts:2092-2129` | Retry turn gagal atau prompt yang tidak sempat masuk history. |
| Edit-and-resend | Sebagian | `lib/ui/chat_screen.dart:650-666`; `agent/src/host.ts:2198-2202` | Teks kembali ke composer, tetapi lampiran pesan lama tidak ikut dikembalikan (FUNC-A-04). |
| Fork chat | Sebagian | `lib/ui/chat_screen.dart:615-625`, `1010-1017`; `agent/src/host.ts:2196-2210` | Hanya dari pesan user, bukan “any message” seperti `README.md:55`; pemetaan indeks berisiko setelah compaction (FUNC-A-03, FUNC-A-12). |
| Message queue | Berfungsi | `agent/src/host.ts:2079-2085`; `agent/src/promptqueue.ts:48-100`; `lib/ui/chat_screen.dart:1082-1091` | Follow-up masuk `prompt_queue`, tampil sebagai bubble, bisa dibatalkan; UI tidak pernah “steer”. |
| Plan mode | Berfungsi | `lib/ui/chat_extras.dart:933-963`; `agent/src/host.ts:2063-2066`, `2182-2193`; `agent/src/guard.ts:380-400` | Tool non-read diblokir; “Approve & run” mengirim prompt pelaksanaan. Hanya coding chat. |
| Approval modes (ask all / risky / bypass) | Berfungsi | `lib/ui/settings_hub.dart:343-345`; `agent/src/guard.ts:398-410`; `agent/src/host.ts:2970-2975` | `ask_all`, `ask_risky`, `auto` disimpan host; `auto` minta konfirmasi di UI. |
| Kartu approval + Always/Deny | Berfungsi | `lib/ui/chat_extras.dart:717-881`; `lib/agent/features.dart:406-419`; `agent/src/guard.ts:309-317` | Tombol disable saat request berjalan; “Always” mengirim key; jawaban gagal mengembalikan kartu. |
| Restore approval (server/HP) | Sebagian | `lib/agent/agent_controller.dart:441-442`, `314-333`; `lib/agent/features.dart:394-401`; `agent/src/host.ts:2152-2154` | Server OK: restore saat resync/boot. HP: host lokal yang tetap hidup setelah UI restart tidak meminta `approvals_pending` (FUNC-A-01). |
| Lampiran file/gambar | Sebagian | `lib/ui/chat_extras.dart:146-186`; `lib/ui/chat_screen.dart:400-418` | File dikopi ke `.attachments` proyek; tidak ada batas ukuran; gambar ≥8 MB diam-diam hanya path (FUNC-A-07, FUNC-A-08). |
| Paste gambar/teks | Berfungsi | `lib/ui/chat_screen.dart:475-533`; `lib/ui/chat_extras.dart:79-131`; `android/.../BridgeActivity.kt:352-365` | Clipboard image & keyboard insertion terhubung; paste panjang menjadi attachment. |
| Voice input | Berfungsi | `lib/ui/chat_screen.dart:595-606`; `lib/agent/agent_client.dart:211`; `android/.../BridgeActivity.kt:334-349` | Recognizer sistem; error “unavailable” ditampilkan. Perlu verifikasi di perangkat. |
| Vision (baca gambar) | Perlu verifikasi | `lib/agent/agent_controller.dart:100-111`; `lib/ui/chat_screen.dart:553-593`; `agent/src/host.ts:2289-2305` | Alur consent & `scan_document` tersambung, tetapi hasil bergantung model/router berbayar dan runtime. |
| Batas ukuran lampiran | Tidak berfungsi | `lib/ui/chat_extras.dart:177-183` | Satu-satunya cutoff adalah 8 MB untuk vision, tanpa validasi/notice; file non-gambar tak dibatasi. |
| Markdown/kode/highlight | Berfungsi | `lib/ui/message_views.dart:929-1023`; `lib/ui/code_view.dart:92-149` | `flutter_markdown_plus` + highlight.js; blok kode punya copy/line numbers/preview HTML. |
| Live HTML preview | Berfungsi | `lib/ui/message_views.dart:1315-1342`, `1436-1448`; `lib/ui/preview_screen.dart:64-110` | Tool `write/edit` html/svg menampilkan “Live” saat streaming; reload dibatasi 1,5 detik. |
| Tool call cards | Berfungsi | `lib/ui/message_views.dart:1240-1477` | Status running/done/failed, args live, diff approval, output, gambar hasil tool. |
| Error/loading/empty state | Sebagian | `lib/ui/chat_screen.dart:770-795`, `1109-1112`; `chat_screen.dart:308-316`, `328-334` | Empty state/retry/spinner ada; error `@`-mention & slash ditelan tanpa pesan (FUNC-A-11). |
| Tool read/write/edit/bash | Berfungsi | `agent/src/host.ts:113`, `505-519`; `agent/src/guard.ts:196-211` | Semua tool inti terdaftar untuk coding chat; `guard` menilai risiko per tool. |
| Background job | Berfungsi | `agent/src/jobs.ts:289-327`; `agent/src/host.ts:856-916`; `lib/ui/message_views.dart:1461-1476` | Tool mengembalikan segera; hasil dikirim sebagai custom message dan memicu turn baru. |
| Web search/fetch | Berfungsi | `agent/src/host.ts:509-511`; `agent/src/web.ts:508-533`, `657`; `agent/src/dns.ts` | Fallback DuckDuckGo/Brave/HTML; DoH dipasang saat boot. |
| Checkpoint & undo | Berfungsi | `agent/src/guard.ts:167-168`; `agent/src/checkpoints.ts:155-203`; `lib/ui/changes_screen.dart:115-145` | Snapshot otomatis sebelum perubahan pertama; restore membuat checkpoint pembalik. |
| Subagent | Berfungsi | `agent/src/host.ts:506-519`; `agent/src/subagent.ts:971-1013`; `lib/ui/subagent_card.dart:454-563` | Tool menunggu report; kartu live, queue, stop graceful/force, approval sendiri. |
| Skills install/catalog | Sebagian | `lib/ui/skills_screen.dart:82-120`; `agent/src/host.ts:2990-3004`; `agent/src/skills.ts:137-155` | Install/cari/remove tersambung; install saat turn berjalan memanggil `s.reload()` tanpa guard (FUNC-A-09). |
| MCP server (stdio/http) | Berfungsi | `agent/src/mcp.ts:74-140`, `150-176`; `lib/ui/mcp_screen.dart:422-457`; `agent/src/host.ts:2776-2788` | Server disimpan aman, connect, tools jadi `mcp_*`; perubahan saat streaming ditunda rebuild. |
| Memory | Berfungsi | `agent/src/host.ts:2307-2355`; `agent/src/memory.ts`; `lib/ui/memory_screen.dart:110-121` | CRUD, proposal Save/Edit/Refuse, snapshot per chat, inject ke system prompt. |
| Schedules | Berfungsi | `lib/ui/tasks_screen.dart:145-200`, `693-747`; `agent/src/runs.ts:246-296` | Interval/daily/GitHub trigger; validasi minimal 15 menit; `run now`; keep-alive. |
| Offline prompts | Sebagian | `lib/agent/agent_controller.dart:512-513`, `283-300` | Prompt offline terikat `sessionId`; setelah server restart dan sesi lama hilang, prompt tidak tampil/terkirim (FUNC-A-02). |
| Chat search/export | Sebagian | `lib/ui/home_shell.dart:1532`, `1567`; `lib/ui/chat_extras.dart:1356-1363` | Pencarian hanya judul/cwd; export hanya lewat “Project tools” yang disembunyikan di plain chat (FUNC-A-05, FUNC-A-06). |
| Model fallback | Berfungsi | `agent/src/host.ts:924-952`; `lib/ui/settings_hub.dart:121-173`; `lib/agent/integrations.dart:250-251` | Chain fallback disimpan & dipakai untuk error rate/limit/5xx; notice ditampilkan. |
| Smart router | Berfungsi | `agent/src/host.ts:958-965`, `2368-2375`; `lib/ui/smart_router_screen.dart:84-188`; `agent/src/smartrouter.ts` | Auto per chat, daftar model yang dilarang, log keputusan; pilih model manual mematikan auto. |

**Ringkasan status:** Berfungsi **23**, Sebagian **8**, Tidak berfungsi **1**, Perlu verifikasi **1** (total 33 fitur/ subfitur).

## B. Temuan

### FUNC-A-01
- **Severity:** High
- **Lokasi:** `lib/agent/agent_controller.dart:441-442`; terkait `lib/agent/agent_controller.dart:314-320`, `lib/agent/agent_client.dart:108-115`, `android/app/src/main/kotlin/id/griphub/agent/AgentRuntime.kt:115-116`, `agent/src/host.ts:2152-2154`
- **Masalah:** Pemulihan approval setelah UI/app dibuka ulang hanya dilakukan untuk agent server (`client.isRemote`). Pada HP, host lokal bisa tetap hidup (foreground service), tetapi approval yang sedang menunggu tidak pernah diminta ulang; event `approval` lama sudah lewat dan backend lokal tidak punya replay.
- **Bukti:**
  - `agent_controller.dart:442`: `unawaited(refreshSubagents().then((_) => client.isRemote ? restoreApprovals() : null).catchError((_) {}));`
  - `agent_controller.dart:316-317`: `Future<void> restoreApprovals() async { final pending = (await client.call<List>('approvals_pending'))...`
  - `AgentRuntime.kt:115-116`: `fun start(...) { if (isRunning) return ... }` — Activity baru tidak memulai host baru.
  - `host.ts:2153-2154`: `case "approvals_pending": return [...guard.pendingApprovals(), ...subagents.pendingApprovals()];` — host sudah mampu.
- **Dampak pengguna:** Setelah UI di-recreate (Activity mati, service/host tetap hidup), agent menunggu jawaban yang kartunya tidak ada. Pengguna hanya bisa melihat “Working”/menekan Stop; pekerjaan turn hilang. Approval subagent juga hilang.
- **Perbaikan:** Panggil `restoreApprovals()` tanpa syarat `isRemote` setelah `refreshSubagents()` di `boot()` (dan pada reconnect lokal bila ada). Tambahkan test widget/controller untuk boot lokal dengan record approval yang tidak direplay.
- **Confidence:** High untuk logika; **perlu verifikasi runtime** bahwa host lokal memang bertahan saat Activity di-recreate (AgentService foreground).

### FUNC-A-02
- **Severity:** Medium
- **Lokasi:** `lib/agent/agent_controller.dart:512-513`, `283-300`, `555-583`
- **Masalah:** Pesan offline disimpan dengan `session` = `sessionId`. Saat resync server, bila sesi lama tidak bisa dibuka, controller mengadopsi sesi host yang baru. Prompt lama tidak dipindahkan/ditampilkan, dan `flushOffline()` hanya memproses prompt yang `session == sessionId` sekarang.
- **Bukti:**
  - `:512-513`: `List<OfflinePrompt> get offlineForCurrent => [for (final p in offlinePrompts) if (p.session == null || p.session == sessionId) p];`
  - `:289-299`: resync mencoba `open_session`; jika gagal, komentar `// Gone, or the host is busy in another chat: show what it has.` lalu `_applyState(state)`.
  - `:556`: `if (_flushing || _linkDown || offlineForCurrent.isEmpty) return;`
- **Dampak pengguna:** Pesan yang diketik saat server putus bisa “hilang” dari UI dan tidak pernah terkirim, padahal masih tersimpan di `offline_prompts.json`; tidak ada cara menghapus/melihatnya.
- **Perbaikan:** Saat `_applyState` mengganti sesi setelah resync, pindahkan prompt dengan sesi lama ke sesi baru (atau tampilkan daftar “menunggu” lintas chat dan beri aksi kirim/hapus); jangan biarkan prompt yatim.
- **Confidence:** High (alur kode), kondisi butuh server restart.

### FUNC-A-03
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_screen.dart:662-665`, `1014`; `lib/agent/agent_controller.dart:836-840`, `1440-1444`, `1455-1457`; `agent/src/host.ts:2196-2202`
- **Masalah:** `edit`/`fork` memetakan pesan yang ditekan ke `forkPoints` **berdasarkan indeks** jumlah `UserEntry` yang terlihat. `forkPoints` berasal dari host (`s.getUserMessagesForForking()`), sedangkan `entries` dibangun dari `messages` (konteks model): turn yang sudah diringkas hanya muncul sebagai `CompactionEntry`, dan teks lamanya hanya bisa dibaca lewat `summarized_messages`. Asumsi 1:1 ini bisa bergeser dan memilih `entryId` pesan yang salah.
- **Bukti:**
  - `chat_screen.dart:1014`: `_userMenu(bubble, e, entries.take(i).whereType<UserEntry>().length)`
  - `chat_screen.dart:662-665`: `final points = await agent.features.forkPoints(); if (userIndex >= points.length) throw ...; final entryId = points[userIndex].entryId;`
  - `agent_controller.dart:836-837`: `Future<void> loadHistory() async { final messages = await client.call<List>('messages'); _resetTranscript();`
  - `agent_controller.dart:1440-1444`: `case 'compactionSummary': entries.add(CompactionEntry(...));`
  - `agent_controller.dart:1455-1457`: `/// The open chat's older turns that a summary replaced: the model no longer gets them, but the chat's file keeps them...` → `client.call<List>('summarized_messages')`
  - `host.ts:2196-2197`: `case "fork_points": return s.getUserMessagesForForking();`
- **Dampak pengguna:** Pada chat yang pernah di-compact (atau punya cabang lama), “Edit & resend/Fork” dapat memundurkan ke pesan lain: teks yang muncul salah, dan pesan setelahnya dihapus tanpa undo.
- **Perbaikan:** Bawa `entryId` pada setiap `UserEntry` dari host, lalu kirim `entryId` itu langsung; jangan memetakan lewat indeks. Bila perlu, host mengembalikan daftar fork point beserta teks agar UI mencocokkan dengan aman.
- **Confidence:** Medium; **perlu verifikasi runtime** dengan chat yang sudah di-compact untuk memastikan isi `getUserMessagesForForking()` (SDK pi tidak ada di repo).

### FUNC-A-04
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_screen.dart:650-666`; `lib/agent/models.dart:149-160`
- **Masalah:** “Edit & resend” dan “Fork from here” hanya mengembalikan teks ke composer (`_prefill(text)`); lampiran gambar/file dari pesan asli tidak dipulihkan ke `attachments`.
- **Bukti:**
  - `chat_screen.dart:665-666`: `final text = how == 'edit' ? await agent.editMessage(entryId) : await agent.forkAt(entryId); _prefill(text.isEmpty ? entry.text : text);`
  - `models.dart:149-160`: `UserEntry(this.text, {this.images = 0, this.attachments = const [], ...}); final List<SentAttachment> attachments;`
- **Dampak pengguna:** Mengedit lalu mengirim ulang pesan berisi foto/berkas kehilangan konteks visual/file; model menjawab tanpa gambar yang sebelumnya dikirim. Fork juga kehilangan konteks tersebut.
- **Perbaikan:** Kembalikan metadata lampiran dari host (`edit_message`/`fork_session`) atau salin dari `SentAttachments` berdasarkan ordinal, lalu isi `attachments`/`images` composer sebelum `_prefill`.
- **Confidence:** High.

### FUNC-A-05
- **Severity:** Medium
- **Lokasi:** `lib/ui/home_shell.dart:1532`, `1567`
- **Masalah:** Pencarian daftar chat hanya mencocokkan `title` dan `cwd`, bukan isi pesan, walaupun hint menyebut “Search anything”. Tidak ada perintah host untuk pencarian teks penuh chat.
- **Bukti:**
  - `home_shell.dart:1532`: `.where((s) => q.isEmpty || s.title.toLowerCase().contains(q) || s.cwd.toLowerCase().contains(q))`
  - `home_shell.dart:1567`: `hintText: tr('Search anything'),`
- **Dampak pengguna:** Kalimat/kode yang diingat dari isi chat tidak bisa ditemukan; pengguna harus membuka chat satu per satu.
- **Perbaikan:** Tambah perintah host (mis. `sessions_search`) yang memindai file sesi/indeks FTS, lalu gabungkan hasil judul + potongan pesan; atau ubah label menjadi “Search chat titles”.
- **Confidence:** High.

### FUNC-A-06
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_screen.dart:708-710`, `748-753`; `lib/ui/chat_extras.dart:1325`, `1352-1363`
- **Masalah:** “Share this chat” hanya ada di sheet “Project tools”. Sheet itu tidak ditampilkan untuk plain conversation (`agent.isChat`), sehingga chat mode tidak punya jalan ke export Markdown sama sekali. `showChatExport` hanya dipanggil dari sana.
- **Bukti:**
  - `chat_screen.dart:709-710`: `if (agent.isChat) const SizedBox.shrink() else if (_compactBar(context)) ...`
  - `chat_extras.dart:1352-1363`: `SettingsRow(... title: tr('Share this chat'), ... await showChatExport(context, agent);`
  - `grep showProjectTools`: hanya `chat_screen.dart:720`, `751` (dua-duanya di cabang non-chat).
- **Dampak pengguna:** Pengguna yang memakai Chat (bukan Coding) tidak bisa membagikan/mengekspor percakapan.
- **Perbaikan:** Tempatkan aksi export di app bar/overflow semua jenis chat, atau tambahkan menu chat yang memanggil `showChatExport` tanpa lewat Project tools.
- **Confidence:** High.

### FUNC-A-07
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_extras.dart:158-173`; `lib/ui/chat_screen.dart:242-250`; `agent/src/gitops.ts:73`
- **Masalah:** Setiap lampiran coding chat disalin ke `$cwd/.attachments/<stamp>_<i>_<nama>`. Folder itu tidak masuk `.gitignore`/exclude dan tidak pernah dibersihkan. `git_status` menghitung file `??` sebagai perubahan, lalu `ReviewBanner` menghitung `st.files.length`, sehingga lampiran tampil sebagai perubahan proyek dan bisa ikut di-commit.
- **Bukti:**
  - `chat_extras.dart:158`: `final dir = '$cwd/.attachments';`
  - `chat_extras.dart:169`: `final target = '$dir/${stamp}_${i}_${a.name}';`
  - `chat_extras.dart:173`: `await fs.upload(a.path, target, ...);`
  - `chat_screen.dart:246-247`: `final st = await agent.features.gitStatus(); n = st.isRepo ? st.files.length : 0;`
  - `gitops.ts:73`: `untracked: code === "??",`
- **Dampak pengguna:** Banner “N files changed” muncul hanya karena mengirim lampiran; “Review & commit” dapat memasukkan folder lampiran ke repo; salinan lama menumpuk dan memakan ruang.
- **Perbaikan:** Simpan lampiran di luar proyek (app storage) dan kirim path sementara/absolut; bila harus di proyek, tulis `.attachments/` ke `.git/info/exclude` dan bersihkan setelah sesi/turn.
- **Confidence:** High.

### FUNC-A-08
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_extras.dart:177-183`; `lib/ui/chat_screen.dart:400-418`
- **Masalah:** Tidak ada validasi ukuran lampiran yang terlihat. Satu-satunya batas adalah `length < 8 * 1024 * 1024` untuk mengirim gambar sebagai `images`; bila lebih besar, gambar **diam-diam** dimasukkan ke daftar `paths` (teks), jadi model tidak melihat gambarnya. File non-gambar tidak dibatasi sama sekali.
- **Bukti:**
  - `chat_extras.dart:179`: `if (a.isImage && length >= 0 && length < 8 * 1024 * 1024) { images.add(...) } else { paths.add(target); }`
  - `chat_extras.dart:185`: `final note = paths.isEmpty ? '' : '\n\nAttached files:\n...'`
  - `chat_screen.dart:367`: hanya memeriksa `text.trim().isEmpty && attachments.isEmpty`, bukan ukuran.
- **Dampak pengguna:** Foto besar tampak terlampir tetapi tidak bisa “dilihat” model; pengguna tidak tahu kenapa jawaban tidak memahami gambar. File besar bisa memenuhi storage/transfer tanpa peringatan.
- **Perbaikan:** Terapkan batas eksplisit (mis. 8 MB/gambar, batas total), kompres gambar besar, dan tampilkan error/notice alih-alih fallback senyap ke path; tolak file yang melewati batas.
- **Confidence:** High.

### FUNC-A-09
- **Severity:** Medium
- **Lokasi:** `agent/src/host.ts:2996-3004`; pembanding `agent/src/host.ts:2779-2787`
- **Masalah:** `skills_install`/`skills_remove` memanggil `await s.reload()` tanpa memeriksa `s.isStreaming`. Jalur MCP yang juga membangun ulang sesi secara eksplisit menjaga `if (!s.isStreaming) await reopenSession();`. UI Skills dapat diakses saat agent sedang bekerja, sehingga instalasi/penghapusan skill di tengah turn dapat memuat ulang sesi yang aktif.
- **Bukti:**
  - `host.ts:2996-2998`: `case "skills_install": { const added = await skills.install(...); await s.reload(); return added; }`
  - `host.ts:3001-3003`: `case "skills_remove": { skills.remove(cmd.path); await s.reload(); ... }`
  - `host.ts:2779-2781`: `case "mcp_save": { const out = await mcp.upsert(...); if (!s.isStreaming) await reopenSession();`
- **Dampak pengguna:** Memasang skill saat agent menjawab berisiko menghentikan/mengacaukan turn dan kehilangan balasan; tidak ada peringatan.
- **Perbaikan:** Tunda `s.reload()` sampai idle (set flag dan reload pada `agent_settled`), atau tolak dengan pesan “stop the agent first”; samakan dengan guard MCP.
- **Confidence:** Medium; **perlu verifikasi runtime** apakah `s.reload()` pi membatalkan stream.

### FUNC-A-10
- **Severity:** Low
- **Lokasi:** `lib/ui/chat_screen.dart:555-592`
- **Masalah:** Foto dokumen dihapus di blok `finally` tanpa memeriksa hasil. Jika pembacaan gagal, hasil kosong, atau pengguna menolak pembacaan berbayar (“Ask first”), foto tetap dihapus — bertentangan dengan komentar “The photo is deleted once read.”
- **Bukti:**
  - `chat_screen.dart:553-554`: `/// ... The photo is deleted once read.`
  - `chat_screen.dart:569`: `if (!await _confirmVisionReading(ask) || !mounted) return null;`
  - `chat_screen.dart:588-591`: `} finally { try { if (file.existsSync()) file.deleteSync(); } catch (_) {} }`
- **Dampak pengguna:** Foto satu-satunya dari kamera bisa hilang saat pembacaan ditolak/gagal; pengguna harus memotret ulang.
- **Perbaikan:** Hapus hanya setelah `result != null` dan `result.text` terisi; bila batal/gagal, biarkan file atau tawarkan simpan ke galeri.
- **Confidence:** High.

### FUNC-A-11
- **Severity:** Low
- **Lokasi:** `lib/ui/chat_screen.dart:308-316`, `328-334`
- **Masalah:** Kegagalan memuat daftar file `@` dan daftar slash ditelan (`catch (_) {}`). Tidak ada pesan; menu hanya tidak muncul, sehingga pengguna mengira tidak ada file/command.
- **Bukti:**
  - `:311-315`: `try { files = await agent.features.findFiles(m.query); } catch (_) { files = const []; }`
  - `:330-333`: `try { final list = await agent.features.slashCommands(); if (mounted) setState(() => slash = list); } catch (_) {}`
- **Dampak pengguna:** Fitur tampak tidak ada saat host/link bermasalah; tidak ada jalan tahu apakah query kosong atau gagal.
- **Perbaikan:** Tampilkan snackbar/notice sekali per kegagalan (dengan `friendlyError`), atau status “couldn't load files” di menu.
- **Confidence:** High.

### FUNC-A-12
- **Severity:** Low
- **Lokasi:** `README.md:55`; `lib/ui/chat_screen.dart:615-625`, `1010-1017`
- **Masalah:** README menjanjikan “fork or edit-and-resend on any message”, tetapi menu long-press hanya dipasang pada `UserEntry`; pesan asisten tidak punya handler/menu apa pun.
- **Bukti:**
  - `README.md:55`: `- Plan mode, message queue, and fork or edit-and-resend on any message.`
  - `chat_screen.dart:1010-1014`: `UserEntry() => UserMessageView(... onLongPress: ... _userMenu(bubble, e, ...))`
  - `chat_screen.dart:1018-1035`: `AssistantEntry() => AssistantMessageView(...)` tanpa `onLongPress`.
  - Menu hanya berisi aksi untuk pesan user: `chat_screen.dart:620-624`.
- **Dampak pengguna:** Tidak bisa membuat fork tepat setelah balasan asisten (mis. untuk mencoba instruksi lanjutan lain), harus memakai pesan user sebelumnya.
- **Perbaikan:** Tambahkan menu pada bubble asisten dengan “Fork from here” (dan opsi edit terdekat), atau perbaiki klaim README.
- **Confidence:** High.

## Catatan Penutup

- Tidak ditemukan `TODO`, `UnimplementedError`, `throw Unsupported`, atau stub kosong di area scope; fitur yang diaudit umumnya punya jalur UI → controller → client → host.
- Temuan berprioritas tinggi adalah kehilangan kartu approval pada host lokal setelah UI dibuka ulang (FUNC-A-01), karena agent dapat menunggu tanpa cara menjawab.
- Beberapa temuan (FUNC-A-03, FUNC-A-09, status Vision) butuh perangkat/SDK pi untuk verifikasi runtime; sudah ditandai.
