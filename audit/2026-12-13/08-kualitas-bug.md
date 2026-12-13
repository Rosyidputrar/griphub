# 08 — Kualitas Kode & Bug (read-only audit)

Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700`. Fokus: null-safety, race, leak, error swallowing, resource leak, setState/BuildContext lintas await, logika, atomicity. Tidak menjalankan `flutter analyze` (SDK tidak ada); Node `tsc` tidak dijalankan (tanpa `node_modules`). Semua temuan berbasis baca kode + kutipan; yang tidak pasti ditandai **perlu verifikasi**.

---

## BUG-01 — Retry/reset boot tidak pernah me-restart host yang masih hidup (app bisa macet di layar gagal)

- **Severity:** High
- **Lokasi:** `lib/agent/agent_client.dart:105-126`, `:354-360`; `android/app/src/main/kotlin/id/griphub/agent/AgentRuntime.kt:114-127`; `lib/agent/agent_controller.dart:429-470`; `lib/main.dart:190-193`
- **Masalah:** `AgentClient.start()` selalu membuat `_ready` baru lalu menunggu record `ready`, tetapi di Android `AgentRuntime.start()` langsung `return` bila proses masih hidup dan host hanya mengirim `ready` sekali saat lahir. `boot()` tidak memanggil `client.stop()` sebelum `start()`. Akibatnya setiap percobaan ulang setelah kegagalan (timeout boot, `hello` gagal, atau alur "Reset saved keys") menunggu 60 detik pada record `ready` yang tidak akan pernah datang lagi.
- **Bukti:**
  - `agent_client.dart:110-115`: `_ready = Completer<void>(); paths = await backend.start(); ... return _ready!.future.timeout(const Duration(seconds: 60));`
  - `AgentRuntime.kt:116`: `if (isRunning) return`
  - `agent_controller.dart:460-468`: catch hanya set `status = BootStatus.failed; bootFailures++`, tanpa `client.stop()`.
  - `main.dart:190-193`: `if (ok == true) { await agent.client.resetStoreKey(); await agent.boot(); }` — kunci di-unwrap ulang secara native, tetapi host lama yang masih memegang `GRIPHUB_STORE_KEY` lama tidak di-restart, jadi reset tidak berefek sampai proses dibunuh.
- **Dampak:** "Try again"/"Reset saved keys" (jalur pemulihan resmi) tidak bisa memulihkan app; status tertahan `failed` dan tiap tap menghabiskan 60 detik. Data toko tetap terkunci walau user sudah reset kunci.
- **Perbaikan:** Di `boot()`/jalur reset, panggil `await client.stop()` (atau `client.restart()`) sebelum `start()`; atau di `start()` deteksi `backend.isRunning()` dan restart; atau minta host mengirim ulang `ready` saat `start` dipanggil ketika sudah berjalan.
- **Confidence:** High (alur kode jelas; host mengirim `ready` sekali — `host.ts:3310`/`3322`).

---

## BUG-02 — Simpan editor: cek-lalu-tulis (TOCTOU) menimpa tulisan agent, `expectModified` tidak dipakai

- **Severity:** High
- **Lokasi:** `lib/ui/editor_screen.dart:223-247`; API: `lib/agent/agent_fs.dart:75-79`, `lib/agent/remote_fs.dart:160-166`
- **Masalah:** `_save()` membandingkan isi disk lewat `_changedOnDisk()` lalu menulis dengan `_fs.write(path, bytes)` **tanpa** `expectModified`. Antara pembacaan pembanding dan penulisan, agent (atau proses lain) bisa menulis file; penulisan editor menimpanya tanpa peringatan. `AgentFs.write`/`RemoteFs.write` justru sudah menyediakan pengecekan atomik (`expectModified`) yang tidak dipakai.
- **Bukti:**
  - `editor_screen.dart:227`: `changed = await _changedOnDisk();`
  - `editor_screen.dart:247`: `await _fs.write(widget.path, Uint8List.fromList(bytes));`
  - `agent_fs.dart:77`: `Future<FsStat> write(String path, Uint8List data, {DateTime? expectModified});`
  - `remote_fs.dart:220`: `'expectMtime': ?expectModified?.millisecondsSinceEpoch,` (host menolak dengan `conflict` di `agent/src/fs.ts:316-319`).
- **Dampak:** Kehilangan perubahan file (hasil kerja agent) secara senyap; dialog "File changed on disk" bisa terlewat karena file berubah setelah cek.
- **Perbaikan:** Simpan `FsStat` terakhir (mtime) saat load/refresh, lalu `_fs.write(..., expectModified: _diskModified)`; tangkap `FsConflictException` dan tampilkan `_confirmOverwrite`, jangan tulis ulang tanpa konfirmasi.
- **Confidence:** High untuk kode; Medium untuk frekuensi jendela balapan.

---

## BUG-03 — `drafts.json` ditulis non-atomik; file rusak dibaca sebagai kosong lalu `_prune` menghapus semua salinan lampiran

- **Severity:** Medium
- **Lokasi:** `lib/agent/drafts.dart:30-43`, `:124-132`, `:136-146`; `lib/agent/sent_attachments.dart:91-93`; `lib/agent/offline_prompts.dart:85-95`
- **Masalah:** State ditulis dengan `writeAsStringSync` (truncate lalu tulis). Crash/kehabisan disk di tengah write meninggalkan JSON terpotong. Saat start, `_all` menelan error parse dan menganggap `{}`; `_prune()` lalu menghapus setiap file di `draft-files/` yang tidak dirujuk — yaitu semuanya. `flush()` berikutnya menimpa file rusak dengan `{}`. Pola non-atomik yang sama ada di `sent-attachments.json` dan `offline-prompts.json`.
- **Bukti:**
  - `drafts.dart:128`: `_file.writeAsStringSync(jsonEncode(_all));`
  - `drafts.dart:32-41`: `try { ... } catch (_) {}` lalu `_drafts = drafts; _prune();` (kosong)
  - `drafts.dart:141-145`: `for (final f in _filesDir.listSync()...) { if (!used.contains(f.path)) f.deleteSync(); }`
  - `sent_attachments.dart:92`: `_file.writeAsStringSync(jsonEncode(_all));`
- **Dampak:** Satu crash saat menyimpan draft dapat menghapus semua draft + salinan file lampiran; pesan offline yang menunggu juga bisa hilang.
- **Perbaikan:** Tulis ke `drafts.json.tmp` lalu `rename` (seperti `RemoteProfileStore.save` di `remote_profile.dart:692-697`); jangan panggil `_prune` bila file ada tetapi gagal di-parse; pertahankan file rusak sebagai `.corrupt-<ts>`.
- **Confidence:** High.

---

## BUG-04 — `AgentRuntime.send()` bisa mengubah urutan perintah JSONL (thread pool + kunci tanpa FIFO)

- **Severity:** Medium
- **Lokasi:** `android/app/src/main/kotlin/id/griphub/agent/AgentRuntime.kt:36`, `:169-181`
- **Masalah:** Setiap `send` dikirim sebagai task terpisah ke `Executors.newCachedThreadPool()`. `synchronized(out)` hanya menjamin saling eksklusi, bukan urutan: task kedua bisa mengambil kunci lebih dulu dari task pertama. Protokol host adalah JSONL berurutan (mis. `prompt` lalu `abort`, `prompt_queue_remove`, `fs_write` chunk).
- **Bukti:**
  ```kotlin
  private val io = Executors.newCachedThreadPool()          // :36
  fun send(line: String) {
      val out = stdin ?: throw IllegalStateException("agent is not running")
      io.execute {
          try { synchronized(out) { out.write((line + "\n").toByteArray()); out.flush() } }
  ```
  (`:169-181`)
- **Dampak:** Perintah dapat tiba tidak berurutan; abort bisa mendahului prompt, chunk unggahan/queue bisa kacau, dan host memproses aksi yang salah urutan (kehilangan pesan/aksi).
- **Perbaikan:** Gunakan satu thread penulis (single-thread executor / `HandlerThread`) atau `ConcurrentLinkedQueue` + loop penulis tunggal; jangan `execute` per baris.
- **Confidence:** High untuk mekanisme; **perlu verifikasi** seberapa sering terpicu di perangkat (bergantung penjadwalan JVM).

---

## BUG-05 — Server daemon kehilangan listener `error` pada `net.Server` setelah listen → exception tak tertangkap mematikan host

- **Severity:** Medium
- **Lokasi:** `agent/src/transport.ts:481-532` (khususnya `:525-528`)
- **Masalah:** Satu-satunya listener `error` server dipasang dengan `server.once("error", reject)` di dalam promise listen, lalu otomatis dilepas setelah resolve. Error server setelah listen (mis. kegagalan `accept`/EMFILE) menjadi `'error'` tanpa listener; EventEmitter Node melempar exception dan proses host keluar.
- **Bukti:**
  ```ts
  await new Promise<void>((resolve, reject) => {
      server.once("error", reject);
      server.listen(path, () => resolve());
  });
  ```
  Tidak ada `server.on("error", ...)` lain di berkas.
- **Dampak:** Daemon crash; subagent/background job yang hanya ada di memori hilang, chat yang sedang berjalan terputus, klien harus resync.
- **Perbaikan:** Tambahkan `server.on("error", (e) => log(...))` permanen setelah listen (atau di dalam `listenOnSocket`), dan tutup/beri tahu hub saat error fatal.
- **Confidence:** Medium (kode pasti; frekuensi error accept **perlu verifikasi**).

---

## BUG-06 — Dua `boot()`/`start()` bersamaan saling menimpa `_ready`; satu pemanggil menunggu 60 detik dan status bisa tertahan "starting"

- **Severity:** Medium
- **Lokasi:** `lib/agent/agent_controller.dart:429-470`; `lib/agent/agent_client.dart:110`, `:355`, `:501-503`, `:105-126`
- **Masalah:** `boot()` tidak punya guard re-entry; `AgentClient.start()`/`_connectOnce()` mengganti `_ready` dengan Completer baru setiap panggilan, sedangkan `_onLine('ready')` hanya menyelesaikan `_ready` yang terakhir. Pemicu nyata: double-tap "Try again", tombol retry + timer `ServerBootFailed`, atau `use()`/`restart()` bersamaan.
- **Bukti:**
  - `agent_controller.dart:429-434`: `Future<void> boot() async { status = BootStatus.starting; ... await client.start();` (tanpa cek `status == starting`).
  - `agent_client.dart:355`: `_ready = Completer<void>();` (dipanggil tiap `_connectOnce`).
  - `agent_client.dart:501-503`: `case 'ready': if (_ready?.isCompleted == false) _ready!.complete();`
- **Dampak:** Satu boot menggantung sampai timeout 60 detik; UI bisa tetap di "Starting agent"/"Connecting" walau host sudah siap.
- **Perbaikan:** Serialkan boot (`if (_booting) return _bootFuture;`) dan jangan mengganti `_ready` untuk host yang sudah berjalan; atau simpan daftar waiter untuk record `ready`.
- **Confidence:** High untuk mekanisme; **perlu verifikasi** untuk jalur UI yang benar-benar memanggil dua kali.

---

## BUG-07 — Editor: `setState` setelah `await` tanpa cek `mounted` saat load (crash bila layar ditutup saat baca server lambat)

- **Severity:** Medium
- **Lokasi:** `lib/ui/editor_screen.dart:159-188`
- **Masalah:** `_load()` menunggu `_fs.read()` (di server bisa detik), lalu memanggil `setState` tanpa `mounted`. Bila pengguna menutup editor sebelum baca selesai (atau `_reload()` dipicu lifecycle), `setState` dijalankan pada State yang sudah di-dispose.
- **Bukti:**
  ```dart
  final bytes = await _fs.read(widget.path);      // :161
  ...
  setState(() { _binary = true; _loading = false; }); // :166
  ...
  setState(() => _loading = false);               // :181
  ...
  setState(() { _error = friendlyError(e); ... }); // :184
  ```
- **Dampak:** Crash "setState() called after dispose" / null-check pada `_element` (release), biasanya tepat saat membuka file besar dari server lalu menekan Back.
- **Perbaikan:** `if (!mounted) return;` sebelum setiap `setState` setelah await; jaga juga `_reload()`.
- **Confidence:** High untuk kode.

---

## BUG-08 — Mode server tidak pernah memperbarui `Drafts.root`; draft & lampiran tertulis ke path hard-coded (gagal senyap di work profile/second user)

- **Severity:** Medium-Low
- **Lokasi:** `lib/agent/agent_client.dart:108-115` vs `:354-360`; `lib/agent/drafts.dart:17-21`; `lib/agent/sent_attachments.dart:36`
- **Masalah:** Komentar kode menjelaskan `Drafts.root` harus diambil dari `paths['home']` karena beda di work profile/second user, tetapi itu hanya dilakukan di cabang non-remote. Saat boot dengan server aktif, `_connectOnce()` mengisi `paths` tanpa menyentuh `Drafts.root`, sehingga default `/data/data/id.griphub.agent/files` dipakai.
- **Bukti:**
  - `agent_client.dart:112-114` (hanya lokal): `final home = paths['home']; if (home != null) Drafts.root = File(home).parent.path;`
  - `agent_client.dart:358` (remote): `paths = {...paths, ...await backend.start(remote)};` — tanpa update `Drafts.root`.
  - `drafts.dart:17`: `static String root = '/data/data/id.griphub.agent/files';`
- **Dampak:** Di perangkat dengan direktori data berbeda, `drafts.json`/`sent-attachments.json`/`offline-prompts.json` gagal ditulis; semua catch kosong membuat draft hilang setelah app ditutup.
- **Perbaikan:** Pindahkan penetapan `Drafts.root` ke satu tempat yang dipakai kedua cabang (setelah `paths` diketahui), mis. di `start()`/`_connectOnce()`.
- **Confidence:** Medium (path default biasanya kebetulan sama di profil utama).

---

## BUG-09 — `AgentController.dispose()` tidak membatalkan Timer `_unlockViewSoon` maupun subscription `client.records`

- **Severity:** Low-Medium
- **Lokasi:** `lib/agent/agent_controller.dart:35`, `:674-695`, `:1588-1595`; juga `lib/agent/features.dart:254`, `lib/agent/integrations.dart:310`
- **Masalah:** `Timer(const Duration(milliseconds:400), () async {...})` di `_unlockViewSoon` tidak disimpan/di-cancel; `dispose()` hanya membatalkan `_notifyTimer`. Subscription `client.records.listen(_onRecord)` (dan milik `Features`/`Integrations`) juga tidak pernah di-cancel. Setelah controller di-dispose, timer/record berikutnya tetap memanggil `_onRecord`/`notifyListeners` dan bahkan `openSession`.
- **Bukti:**
  ```dart
  Timer(const Duration(milliseconds: 400), () async { ... notifyListeners(); }); // :677-694
  ...
  void dispose() { _notifyTimer?.cancel(); authRecords.close(); ... }            // :1588-1595
  ```
  `client.records.listen(_onRecord);` (`:35`) tidak disimpan.
- **Dampak:** "ChangeNotifier used after dispose" (assert di debug), kerja jaringan tak diharapkan setelah layar/controller dibuang; di test bisa menggagalkan suite. Di app nyata controller hidup seumur proses sehingga dampaknya kecil.
- **Perbaikan:** Simpan `StreamSubscription` dan `Timer` lalu cancel di `dispose()`; tambahkan guard `_disposed` pada `_onRecord`/`_unlockViewSoon`.
- **Confidence:** High untuk kode; Low untuk dampak produksi.

---

## BUG-10 — `ScreenCompanion.stop()` tidak membatalkan subscription record; `step()` bisa menggantung `looking=true`

- **Severity:** Low
- **Lokasi:** `lib/agent/companion.dart:78-79`, `:85-121`, `:157-170`
- **Masalah:** Subscription `_records` hanya dibatalkan saat `start()` berikutnya (`unawaited(_records?.cancel())`), tidak saat `stop()`/`_endOnPhone()`. `step()` sukses tidak men-set `looking=false`; ia menunggu record `companion_pointer` atau `error`/`agent_done`. Bila record itu tidak pernah datang (mis. live-only dan terlewat saat link putus), `step()` berikutnya langsung `return` selamanya.
- **Bukti:**
  - `:78-79`: `unawaited(_records?.cancel()); _records = agent.client.records.listen(...)` (hanya di `start`).
  - `:86-88`: `if (!active || looking) return; looking = true;`
  - `:126-131`: hanya `case 'companion_pointer'` yang `looking = false`.
  - `:158-170`: `stop()` tidak menyentuh `_records`.
- **Dampak:** Listener menahan controller setelah fitur dimatikan; tombol "step" bisa mati permanen dalam sesi.
- **Perbaikan:** Cancel `_records` di `stop()`/`_endOnPhone()`; di `step()` gunakan `finally` untuk mereset `looking` bila tidak ada record pointer (atau timeout).
- **Confidence:** Medium.

---

## BUG-11 — Rename/duplikat file: cek `exists` lalu `rename` tidak atomik; `LocalFs.rename` menimpa target

- **Severity:** Low
- **Lokasi:** `lib/ui/files_screen.dart:358-369`; `lib/agent/agent_fs.dart:227-234`
- **Masalah:** UI memeriksa `await fs.exists(target)` lalu memanggil `fs.rename`; `LocalFs.rename` memakai `File.rename`/`Directory.rename` yang mengganti target yang sudah ada. Bila agent membuat file dengan nama yang sama di antara cek dan rename, file itu tertimpa.
- **Bukti:**
  - `files_screen.dart:364-365`: `if (await fs.exists(target)) return false; await fs.rename(e.path, target);`
  - `agent_fs.dart:232`: `await File(from).rename(to);`
- **Dampak:** Kehilangan file hasil kerja agent pada balapan nama (jendela kecil).
- **Perbaikan:** Gunakan rename yang menolak target ada (host: `fs_rename` EEXIST; lokal: cek + `Link`/`O_EXCL` atau rename ke nama unik), dan tangani konflik sebagai error.
- **Confidence:** Medium (perlu balapan; perilaku `rename` POSIX memang replace).

---

## BUG-12 — `AppLockGate`: `setState` setelah `await` tanpa cek `mounted`

- **Severity:** Low
- **Lokasi:** `lib/ui/app_lock.dart:75-78`
- **Masalah:** Setelah `await auth.isDeviceSupported()`, `setState(() => locked = false)` dipanggil tanpa `mounted`; baris 80-86 sudah memakai `mounted`.
- **Bukti:** `if (!await auth.isDeviceSupported()) { setState(() => locked = false); return; }`
- **Dampak:** Crash setState-after-dispose bila gate dilepas saat pengecekan biometrik berjalan (mis. hot restart/engine diganti).
- **Perbaikan:** `if (!mounted) return;` sebelum `setState`.
- **Confidence:** High untuk kode; dampak jarang.

---

## BUG-13 — Folder picker: `_go()` (setState) dipanggil setelah `await mkdir` tanpa cek `mounted`

- **Severity:** Low
- **Lokasi:** `lib/ui/folder_picker.dart:156-184`, `:151-154`
- **Masalah:** `_newFolder()` menunggu `widget.agent.fs.mkdir(dir)` (bisa lambat di server), lalu memanggil `_go(dir)` yang langsung `setState`. Tidak ada `mounted` check sebelum `_go`.
- **Bukti:** `await widget.agent.fs.mkdir(dir); _go(dir);` (`:179-180`), dan `void _go(String p) { setState(() => path = p); _loadChildren(); }` (`:151-154`).
- **Dampak:** setState setelah dispose bila sheet ditutup saat folder dibuat.
- **Perbaikan:** `if (!mounted) return;` sebelum `_go`.
- **Confidence:** High untuk kode.

---

## BUG-14 — `PromptQueue.remove()`: item bisa hilang saat re-queue gagal, dan beberapa turn bisa dimulai bila `isStreaming` lambat berubah

- **Severity:** Low
- **Lokasi:** `agent/src/promptqueue.ts:76-99`
- **Masalah:** `remove()` mengosongkan queue pi dan `this.items`, lalu menambahkan ulang satu per satu. Bila satu `s.prompt` melempar, item itu dan sisanya tidak pernah dimasukkan kembali (queue sudah dikosongkan) — pesan follow-up hilang dari kedua sisi. Selain itu, untuk sesi yang tidak streaming, loop menunggu `s.isStreaming` maksimal 2 detik per item; bila turn belum mulai, item berikutnya juga dikirim sebagai prompt baru sehingga beberapa turn dapat dimulai/diurutkan salah.
- **Bukti:**
  ```ts
  s.clearQueue();
  this.items = [];
  for (const q of rest) {
      if (s.isStreaming) { await s.prompt(...); this.items.push(q); continue; }
      s.prompt(q.text, ...).catch(...);
      for (let waited = 0; waited < waitMs && !s.isStreaming; waited += 25) { ... }
  }
  ```
  (`:81-93`)
- **Dampak:** Kehilangan pesan antrean atau urutan turn kacau saat membatalkan satu follow-up.
- **Perbaikan:** Re-queue dengan `try/finally` yang mengembalikan item yang belum terkirim ke `this.items` dan memancarkan ulang; jangan lanjut ke item berikutnya sebelum turn benar-benar mulai (atau kirim semuanya sebagai satu batch ke queue pi).
- **Confidence:** Medium.

---

## BUG-15 — Composer: `setState`/akses controller setelah `await` tanpa `mounted` (`_attach`, `_voice`)

- **Severity:** Low
- **Lokasi:** `lib/ui/chat_screen.dart:545-551`, `:595-606`
- **Masalah:** `_attach()` memanggil `setState` setelah `await pickAttachments(...)`; `_voice()` menulis `input.text` (TextEditingController yang di-dispose di `dispose()`) setelah `await agent.client.listen()`.
- **Bukti:**
  - `:546-548`: `final picked = await pickAttachments(...); if (picked.isNotEmpty) { setState(() => attachments.addAll(picked)); ... }`
  - `:597-601`: `final heard = await agent.client.listen(); ... input.text = ...; input.selection = ...;`
- **Dampak:** setState/controller-after-dispose bila layar ditutup saat picker/voice berjalan (crash di debug, assert `TextEditingController`).
- **Perbaikan:** Cek `mounted` sebelum `setState` dan sebelum menyentuh `input`; batalkan hasil bila sudah tidak mounted.
- **Confidence:** High untuk kode.

---

## Yang diperiksa (tidak ditemukan masalah berarti / sudah benar)

- `lib/main.dart`, `agent_controller.dart` (boot/send/flush/switch/event), `chat_screen.dart` (dispose subscription `viewFinished`, timer mention, draft), `jobs.dart`/`JobStore`, `agent_fs.dart` (`_checkUnchanged`), `remote_fs.dart` (chunking/abort/dedupe download), `android/AgentService.kt`, `AgentRuntime.kt` (`pumpLines`, ekstraksi zip, symlink), `agent/src/state.ts` (`atomicWrite`, quarantine/backup), `transport.ts` (LineBuffer, resume/gap, kick), `host.ts` (deliverJobs dedupe, capContext, fallback chat identity), `jobs.ts` (kill process group, end guard), `promptqueue.ts` (sync/rebuild flag), `subagent.ts` (finish teardown), `backup_sync.dart` (atomic snapshot/part), `port_forward.dart`, `remote_profile.dart`, `widget_sync.dart`, `updater.dart`, `sites` verifikasi lain (`subagent_notifications.dart`, `offline_prompts.dart`, `todos.dart`, `sent_attachments.dart`).
