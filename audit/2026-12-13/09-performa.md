# Audit Performa & Stabilitas — GripHub Agent

- Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700` (READ-ONLY; tidak ada file yang diubah).
- Lingkup: UI isolate/main thread, rebuild, I/O, polling, memori/gambar, startup, ukuran aset/APK.
- Catatan metode: `grep -rn "compute(" lib` dan `grep -rn "Isolate" lib` **kosong** — semua parsing/gambar dikerjakan di isolate UI. `android/app/src/main/jniLibs/` dan `assets/agent.zip` **tidak ada di repo** (gitignored), jadi ukuran APK/runtime tidak bisa diukur langsung; angka APK diambil dari dokumentasi repo dan ditandai perlu verifikasi.
- Ukuran nyata yang bisa diukur: `du -sb assets` = **1.493.747 B** (font 836K, illustrations 416K, providers 92K, brand 204K), `store/` = **6.603.843 B** (tidak masuk `pubspec.yaml`, jadi tidak ikut APK), `CHANGELOG.md` = 35.407 B. `assets/illustrations/linux.svg` (52.164 B) tidak menemukan pemakaian literal (kandidat aset tak terpakai, dampak kecil).

---

## PERF-01 — Thumbnail gambar tetap di-decode resolusi penuh
- **Severity:** High
- **Lokasi:** `lib/ui/attachment_viewer.dart:263`; `lib/ui/message_views.dart:136`; `lib/ui/chat_extras.dart:307`; `lib/ui/image_gen_screen.dart:564`
- **Masalah:** Semua thumbnail memakai `Image.file` tanpa `cacheWidth`/`ResizeImage`. Properti `width`/`height` hanya mengecilkan saat paint; bitmap hasil decode tetap resolusi asli dan masuk image cache.
- **Bukti:**
  - `attachment_viewer.dart:263-268` — `Widget _image(String path) => Image.file(File(path), width: widget.width, height: widget.height, fit: widget.fit, ...)`, dipanggil dari bubble pesan dengan `width: 160, height: 160` (`message_views.dart:136-141`).
  - `chat_extras.dart:307` — `Image.file(File(a.path), width: 56, height: 56, fit: BoxFit.cover)`; thumbnail 56 px untuk strip lampiran.
  - `image_gen_screen.dart:564-567` — `Image.file(File('${dir.path}/${item.file}'), fit: BoxFit.cover)` tanpa dimensi decode.
  - Kontras: tim sudah memakai decode terbatas di `image_tool_card.dart:288` (`ResizeImage.resizeIfNeeded(...)`) dan `message_views.dart:1800` (`cacheWidth: ...`), jadi pola perbaikannya sudah ada.
- **Dampak:** Foto 12 MP (4000×3000) = ~48 MB bitmap walau tampil 56–160 px. Tiga foto dalam satu pesan bisa >140 MB; di perangkat low-RAM memicu OOM/force-close saat scroll chat atau membuka galeri hasil gambar.
- **Perbaikan:** Bungkus dengan `ResizeImage.resizeIfNeeded((lebar * dpr).round(), null, FileImage(file))` atau isi `cacheWidth`/`cacheHeight` pada setiap thumbnail; pertahankan full-res hanya untuk viewer full-screen.
- **Confidence:** Tinggi (kode pasti; besaran bergantung resolusi foto).

## PERF-02 — Gambar hasil tool di-base64-decode sinkron di UI isolate dan disimpan selamanya
- **Severity:** High
- **Lokasi:** `lib/agent/models.dart:451`; `lib/agent/agent_controller.dart:1434` (juga `:1327`)
- **Masalah:** `contentImageData` memanggil `base64Decode` untuk sampai 4 gambar per hasil tool, dijalankan langsung di isolate UI (tidak ada `compute`). `addSavedMessage` memanggilnya lagi untuk setiap `toolResult` historis, dan `ToolRun.images` menyimpan `Uint8List` selama sesi terbuka.
- **Bukti:**
  - `models.dart:454-461` — `out.add((bytes: base64Decode(c['data'] as String), ...)); ... if (out.length == maxToolImages) break;` — batas hanya jumlah (4), **tanpa batas byte**.
  - `agent_controller.dart:1431-1434` — pada muat riwayat: `run.images = contentImageData(m['content']);`.
  - `agent_controller.dart:1327` — pada event live: `run.images = contentImageData((e['result'] as Map?)?['content']);`.
  - `models.dart:350` — `List<ToolImage> images = const [];` disimpan per `ToolRun` di map `tools` sesi.
- **Dampak:** Membuka chat lama yang berisi hasil `read` gambar akan men-decode seluruh base64 gambar secara sinkron sebelum layar tampil (frame drop/ANR pendek), lalu menahan puluhan–ratusan MB `Uint8List` selama chat terbuka. Stream gambar live juga memblokir UI saat decode.
- **Perbaikan:** Simpan path/bytes mentah secara lazy; decode hanya saat tile terlihat, di `compute`/isolate, dengan batas byte (mis. 8 MB) dan `cacheWidth`; atau minta host mengirim file path, bukan base64, untuk gambar besar.
- **Confidence:** Tinggi untuk jalur live; Sedang–Tinggi untuk riwayat (bergantung apakah session menyimpan blok image; perilaku terlihat dari kode `contentImageData` pada `toolResult`).

## PERF-03 — Layar generate image men-decode 30 gambar penuh sekaligus + base64 sinkron
- **Severity:** High
- **Lokasi:** `lib/ui/image_gen_screen.dart:228`, `:508`, `:545`
- **Masalah:** Respons gambar di-`base64Decode` sinkron di UI isolate, hasil penuh disimpan di `_result`, dan grid riwayat 30 gambar memakai `GridView.builder(shrinkWrap: true, physics: NeverScrollableScrollPhysics())` di dalam `ListView` — grid menghitung extent penuh sehingga **semua** item dibangun dan semua `Image.file` di-decode penuh (tanpa `cacheWidth`).
- **Bukti:**
  - `:228` — `final bytes = base64Decode(b64);` (di dalam handler UI, setelah `await client.call`).
  - `:238-240` — `while (_history.length > 30) { final old = _history.removeLast(); ... }` (riwayat dibatasi 30, bukan 3).
  - `:546-552` — `GridView.builder(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), ...)`.
  - `:564-567` — `Image.file(... fit: BoxFit.cover)` tanpa `cacheWidth`; `:508` — `Image.memory(_result!, fit: BoxFit.cover)`.
  - Ukuran default `1024x1024` / `1536x1024` (`:36-39`).
- **Dampak:** 30 gambar 1024² ≈ 30 × 4 MiB = ~120 MiB bitmap (1536×1024 ≈ 6 MiB/gambar → ~180 MiB) saat bagian History terlihat, ditambah `_result`. Sangat mungkin OOM di perangkat 2–3 GB. `base64Decode` beberapa MB memblokir frame.
- **Perbaikan:** `cacheWidth` ~ 1/3 lebar layar per tile; jangan `shrinkWrap` (pakai `SliverGrid`/`GridView` ber-scroll sendiri); decode base64 di isolate; batasi riwayat menurut byte, bukan jumlah.
- **Confidence:** Tinggi.

## PERF-04 — Root route dan tab yang tidak terlihat ikut rebuild ~30×/detik saat streaming
- **Severity:** Medium
- **Lokasi:** `lib/main.dart:77-78`; `lib/ui/home_shell.dart:386-390`, `:909-910`, `:1744-1745`, `:461-462`; `lib/ui/chat_screen.dart:687-691`, `:146-151`
- **Masalah:** `home:` dibungkus `ListenableBuilder(listenable: agent)`, dan `_HomeTab`/`_ProjectsTab` juga `ListenableBuilder([agent, ...])`. Notifikasi agent dibatasi ~32 ms (`agent_controller.dart:1583-1585`), jadi saat streaming seluruh `HomeShell` + 4 tab dibangun ulang ~30×/detik — termasuk saat route chat menutupi home. `Offstage` hanya menghentikan paint, bukan rebuild/build.
- **Bukti:**
  - `main.dart:77-88` — `home: ListenableBuilder(listenable: agent, builder: ... BootStatus.ready => HomeShell(agent: agent))`.
  - `home_shell.dart:386-390` — `final tabs = [ _HomeTab(...), _ChatsTab(...), SkillsScreen(...), _ProjectsTab(...) ];` dibuat ulang tiap build.
  - `home_shell.dart:909-910` — `ListenableBuilder(listenable: Listenable.merge([agent, agent.integrations, agent.features])` pada Home.
  - `home_shell.dart:1744-1745` — `ListenableBuilder(listenable: Listenable.merge([it, agent])` pada Projects.
  - `home_shell.dart:461-462` — `Offstage(offstage: hidden && !active, ...)`.
  - `chat_screen.dart:146-151` — setiap ketikan `setState(() {})` membangun ulang seluruh layar chat (termasuk `ListView` transkrip).
- **Dampak:** Boros CPU/baterai dan menambah jank saat streaming/kerja background, padahal yang berubah hanya satu pesan di route chat. Semakin besar Home (banyak kartu) semakin mahal.
- **Perbaikan:** Hapus listener agent dari root/tab; turunkan `ListenableBuilder` hanya ke widget yang datanya berubah (mis. status koneksi, jumlah job). Di `_TabLayer`, jangan rebuild child saat `!active` (mis. simpan snapshot atau gunakan `ValueListenable` per field). Pisahkan transkrip dari rebuild composer (listener input).
- **Confidence:** Tinggi untuk polanya; Sedang untuk frekuensi efektif (tergantung route di atas home tetap di-mount, yang normal di Flutter).

## PERF-05 — `turnFooters` memindai seluruh transkrip dan menyalin teks semua jawaban tiap frame
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_screen.dart:987-989`, `:1031-1033`; `lib/agent/models.dart:725`, `:746`, `:789-793`
- **Masalah:** Setiap build `ChatScreen` memanggil `turnFooters(entries)` yang berjalan O(n) atas semua entri; untuk setiap turn ia menyalin seluruh teks jawaban akhir (`_replyText` → `join('\n\n')`) ke string baru, walau footer hanya ditampilkan di beberapa item.
- **Bukti:**
  - `chat_screen.dart:987-989` — `final entries = agent.entries; ... final footers = turnFooters(entries, busy: agent.busy);`.
  - `models.dart:728-760` — loop dari `end` ke `start`, lalu `text: _replyText(answer)` untuk setiap turn.
  - `models.dart:789-793` — `String _replyText(AssistantEntry e) => [ for (...) b.text.trim(), ].join('\n\n');`.
  - `chat_screen.dart:1031-1033` — `_routedTurn(...)`, `_turnUser(...)` dipanggil per item terlihat (O(i)).
- **Dampak:** Percakapan panjang (ratusan turn/`entries` besar) mengalokasikan ulang teks semua jawaban 30×/detik selama streaming; GC pressure dan frame drop. `placeSubagents` (baris 988) juga memindai semua entri/blok tiap build.
- **Perbaikan:** Simpan footer di model saat turn selesai (invalidasi per turn, bukan per frame); atau hitung sekali per perubahan `entries.length`/turn end. Batasi salinan `text` hanya untuk footer yang terlihat; `_routedTurn`/`_turnUser` bisa memakai indeks turn yang di-cache.
- **Confidence:** Tinggi untuk kode; dampak sebanding ukuran riwayat.

## PERF-06 — Startup menunggu seluruh riwayat sesi diparse sebelum Home tampil
- **Severity:** Medium
- **Lokasi:** `lib/agent/agent_controller.dart:437`, `:455`, `:836-845`; `lib/main.dart:87-88`
- **Masalah:** `boot()` menunggu `Future.wait([loadHistory(), refreshProviders()])` sebelum `status = BootStatus.ready`; UI hanya mengganti layar "Starting agent" ke `HomeShell` saat `ready`. `loadHistory` meminta **semua** `messages` sesi, membangun seluruh `ChatEntry`/`ToolRun` (termasuk decode gambar, PERF-02), tanpa pagination/limit.
- **Bukti:**
  - `agent_controller.dart:437` — `await Future.wait([loadHistory(), refreshProviders()]);`.
  - `agent_controller.dart:455` — `status = BootStatus.ready;` (baru setelahnya).
  - `main.dart:87-88` — `BootStatus.ready => HomeShell(agent: agent), BootStatus.starting => _Boot(...)`.
  - `agent_controller.dart:836-841` — `final messages = await client.call<List>('messages'); ... for (final m in messages.cast<Map>()) _addMessage(...);`.
- **Dampak:** Waktu cold start ke layar utama = spawn Node + unzip (saat update) + baca seluruh file sesi + parse ribuan pesan. Sesi panjang bisa menambah detik dan memblokir UI isolate saat membangun entri.
- **Perbaikan:** Set `ready` segera setelah `hello` (tampilkan transcript skeleton), lalu muat riwayat async; pagination/`limit` pesan terakhir + muat lama saat scroll; hindari decode gambar saat load (PERF-02).
- **Confidence:** Tinggi untuk urutan boot; Sedang untuk besaran delay (perlu profiling perangkat).

## PERF-07 — I/O file sinkron di UI isolate pada alur paste/draft/preview
- **Severity:** Medium
- **Lokasi:** `lib/ui/chat_extras.dart:111`, `:129`; `lib/ui/chat_screen.dart:524`; `lib/agent/drafts.dart:128-130`; `lib/ui/message_views.dart:1298`
- **Masalah:** Beberapa operasi file memakai API sinkron langsung dari callback UI: menyimpan gambar paste (`writeAsBytesSync`), teks paste (`writeAsStringSync`), membaca paste saat dibuka, menulis seluruh `drafts.json` 400 ms setelah mengetik, dan membaca file HTML sinkron untuk preview live.
- **Bukti:**
  - `chat_extras.dart:129` — `final file = File('${dir.path}/$pastedImageStem.$ext')..writeAsBytesSync(bytes);` (gambar clipboard bisa beberapa MB).
  - `chat_extras.dart:111` — `File('${dir.path}/$pastedName')..writeAsStringSync(text);`.
  - `chat_screen.dart:524` — `text = File(a.path).readAsStringSync();`.
  - `drafts.dart:128-130` — `void flush() { ... _file.writeAsStringSync(jsonEncode(_all)); }`; `_max = 50` draft, teks tidak dibatasi.
  - `message_views.dart:1293-1299` — `final f = File(file); if (f.existsSync()) return f.readAsStringSync();` dipanggil saat preview live (listener tiap ~1,5 dtk).
- **Dampak:** Jank/ANR singkat saat menempel gambar besar, membuka paste panjang, atau saat auto-save draft besar; pada storage lambat bisa ratusan ms.
- **Perbaikan:** Gunakan `writeAsBytes`/`readAsString` async + indikator, atau `compute` untuk encode/IO besar; flush draft di `Isolate`/`compute` dan batasi ukuran per draft; preview membaca via `fs.readString` async.
- **Confidence:** Tinggi.

## PERF-08 — "Penanganan low-RAM" hanya mematikan animasi; heap Node tetap 1 GB
- **Severity:** Medium
- **Lokasi:** `lib/main.dart:29-32`; `lib/ui/theme.dart:216-226`; `android/app/src/main/kotlin/id/griphub/agent/AgentRuntime.kt:90`
- **Masalah:** `ActivityManager.isLowRamDevice` dibaca, tetapi satu-satunya efeknya `animationsOff`. Runtime Node selalu diberi `--max-old-space-size=1024`, dan tidak ada pengurangan cache gambar/riwayat/konkurensi untuk perangkat kecil.
- **Bukti:**
  - `main.dart:29-32` — `unawaited(client.isLowRamDevice().then((low) { if (low) Appearance.instance.setLowRamDevice(); }));`.
  - `theme.dart:216-226` — `lowRamDevice = true; notifyListeners(); ... bool get animationsOff => reduceMotion ?? lowRamDevice;` (hanya animasi).
  - `AgentRuntime.kt:90` — `"NODE_OPTIONS" to "--max-old-space-size=1024",`.
  - Tidak ada `cacheWidth` pada thumbnail (PERF-01) dan tidak ada batas `entries`/gambar tool (PERF-02/06).
- **Dampak:** Klaim "startup rendah memori ada penanganan low-RAM" tidak sejalan dengan pemakaian memori: pada perangkat 2 GB, Node dapat tumbuh sampai 1 GB ditambah bitmap penuh → OOM/restart proses, dan agent ikut mati.
- **Perbaikan:** Turunkan `--max-old-space-size` berdasarkan `ActivityManager.memoryClass`/`isLowRam` (mis. 384–512 MB), set `PaintingBinding.instance.imageCache.maximumSizeBytes`, dan aktifkan decode thumbnail terbatas + batas riwayat/gambar saat low-RAM.
- **Confidence:** Tinggi untuk mismatch kode; Sedang untuk korelasi langsung ke OOM (perlu uji perangkat).

## PERF-09 — Timer 1 detik selalu hidup di banner chat dan kartu subagent non-aktif
- **Severity:** Low
- **Lokasi:** `lib/ui/server_screen.dart:125-128`; `lib/ui/subagent_card.dart:153-158`, `:236-238`; `lib/ui/chat_screen.dart:762`
- **Masalah:** `ConnectionBanner` dipasang permanen di body chat dan membuat `Timer.periodic(1s)` tanpa syarat, walau tidak ada hitungan mundur. Setiap `SubagentCard` juga membuat ticker 1 detik; setelah subagent selesai timer tetap berdetak (hanya tidak `setState`).
- **Bukti:**
  - `server_screen.dart:125-128` — `_tick = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted && ...retryAt != null) setState(() {}); });`.
  - `chat_screen.dart:762` — `ConnectionBanner(agent: agent),` selalu ada.
  - `subagent_card.dart:153-157` — `Timer.periodic(const Duration(seconds: 1), (_) { if (ticking.isActive) setState(() {}); });`, dipanggil di `initState` (`:238`).
- **Dampak:** Wake-up UI isolate tiap detik selama chat terbuka (dan per kartu subagent), menghambat idle/doze dan menambah konsumsi baterai. Dampak per wake kecil, tetapi berlangsung terus-menerus.
- **Perbaikan:** Buat/cancel timer berdasarkan `connection.value` (`ValueListenableBuilder`) hanya saat `retryAt != null`; batalkan ticker subagent saat `!isActive` (di `didUpdateWidget`).
- **Confidence:** Tinggi.

## PERF-10 — Listing folder: satu `stat` sekuensial per entri + `stat .git` per folder
- **Severity:** Low
- **Lokasi:** `lib/agent/agent_fs.dart:150-171`; `lib/ui/folder_picker.dart:124`
- **Masalah:** `LocalFs.list` menunggu `await e.stat()` untuk setiap entri satu per satu (bukan konkuren), lalu untuk folder picker menambah `await Directory('${e.path}/.git').exists()` per folder. Tidak ada batas jumlah untuk sisi lokal (batas `maxList: 20_000` hanya di host/server).
- **Bukti:**
  - `agent_fs.dart:152-169` — `await for (final e in Directory(path).list(...)) { final stat = await e.stat(); ... isGit: detectGit && isDir && await Directory('${e.path}/.git').exists(), }`.
  - `folder_picker.dart:124` — `final entries = await widget.agent.fs.list(dir, detectGit: true);`.
- **Dampak:** Folder besar (mis. `node_modules`, `Android/data`, direktori proyek ribuan folder) butuh ribuan syscall berurutan; navigasi folder terasa lambat, terutama di storage lambat/kartu SD.
- **Perbaikan:** Kumpulkan entri dulu lalu `stat` secara batch (`Future.wait` dengan batas konkurensi, mis. 16); jangan cek `.git` kecuali diminta/terlihat; terapkan batas + pesan "folder terlalu besar" seperti sisi host.
- **Confidence:** Tinggi.

## PERF-11 — Cache preview file remote tidak pernah dibersihkan
- **Severity:** Low
- **Lokasi:** `lib/agent/remote_fs.dart:354-366`
- **Masalah:** Setiap preview file dari server disalin ke `phoneCache/remote/<hash>-<mtime>-<size>/`; kunci berubah setiap file berubah, dan tidak ada eviction/TTL/pembersihan saat start.
- **Bukti:**
  - `remote_fs.dart:354-360` — `final key = '${_fnv1a(path)...}-${st.modified!...}-${st.size}'; final dir = Directory('${phoneCache.path}/remote/$key'); final file = File('${dir.path}/${baseName(path)}');`.
  - `remote_fs.dart:366-389` — membuat `dir` dan menulis file tanpa pencatatan ukuran/cleanup.
- **Dampak:** Disk HP perlahan penuh setelah banyak preview gambar/HTML/git pada agent server; bukan memori, tapi bisa memicu kegagalan tulis dan memperlambat I/O.
- **Perbaikan:** Simpan total ukuran dan terapkan LRU (mis. 200 MB) atau hapus versi lama untuk path yang sama saat mengunduh versi baru; bersihkan cache saat boot.
- **Confidence:** Tinggi.

## PERF-12 — Ukuran APK/disk besar; angka pasti perlu verifikasi (artefak tidak ada di repo)
- **Severity:** Low
- **Lokasi:** `android/app/build.gradle.kts:28-31`, `:47-50`; `docs/index.html:365`, `:371`, `:377`; `.gitignore:51-53`
- **Masalah:** Distribusi membawa Node + git/ssh/rsync/curl/proot/llama-server per ABI, `agent.zip`, dan `useLegacyPackaging = true` (semua `.so` diekstrak saat instal, bukan di-mmap dari APK). `jniLibs/` dan `assets/agent.zip` gitignored sehingga ukuran nyata tidak dapat diukur dari repo ini.
- **Bukti:**
  - `build.gradle.kts:31` — `abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")` (satu APK berisi 3 ABI bila tidak `--split-per-abi`; AAB Play membawa ketiganya).
  - `build.gradle.kts:47-50` — `packaging { jniLibs { useLegacyPackaging = true } }`; komentar `:44-46` menyatakan binary dieksekusi dari `nativeLibraryDir`.
  - `docs/index.html:365/371/377` — klaim ukuran APK **63 MB / 58 MB / 63 MB** per ABI.
  - `.gitignore:51-53` — `/android/app/src/main/jniLibs/`, `/assets/agent.zip`, `/assets/agent.stamp` tidak ada di checkout.
  - `AgentRuntime.kt:19-22, 205-240` — `agent.zip` diekstrak ke `filesDir` saat stamp berubah (duplikasi disk + waktu boot pertama/update).
- **Dampak:** Jejak instalasi = APK (~60 MB) + `.so` terekstrak + hasil unzip `agent.zip`; di perangkat storage kecil ini signifikan. Static asset Flutter sendiri kecil (1,49 MB), jadi penyebab utama adalah runtime/binary dan bundle agent, bukan aset UI. `store/` 6,4 MB hanya ada di repo, tidak ikut APK.
- **Perbaikan:** Verifikasi dengan APK hasil build: `unzip -l app.apk | sort -k1 -n`, `aapt2 dump badging`, dan `du -sh` setelah instal; pertimbangkan unduh runtime/ABI sesuai perangkat (Play Delivery/asset pack) atau kompresi `agent.zip` lebih agresif. Hapus `linux.svg` yang tidak terpakai sebagai pembersihan kecil.
- **Confidence:** Rendah untuk angka (perlu verifikasi artefak build); Tinggi untuk struktur packaging dan klaim ukuran dokumentasi.

---

### Ringkasan yang diperiksa dan tidak menjadi temuan
- `main()` tidak melakukan kerja berat sebelum `runApp`; ekstraksi `agent.zip`, symlink binari, dan spawn Node berjalan di thread Java latar (`BridgeActivity.kt:174-200`), bukan UI thread.
- Streaming chat sudah dibatasi ~30 fps (`agent_controller.dart:1583-1585`) dan blok markdown selesai di-cache (`message_views.dart:620-628`); highlight kode di-cache 32 entri (`code_view.dart:124-145`).
- `ListView` transkrip, daftar chat, file, dan history memakai builder/`SliverList`; tidak ditemukan daftar besar non-builder di jalur utama.
- `preview_screen` membatasi reload live ke 1,5 detik (`preview_screen.dart:98-105`) dan tidak polling.
- Timer periodik lain wajar: update download 1 dtk hanya saat unduhan aktif (`updater.dart:293-297`), pull backup 1 jam (`remote_mode.dart:376`), box 10 dtk hanya di layar box (`box_screen.dart:59-60`).
- Aset provider 128 px (total 92 KB) dan font 836 KB — tidak ada aset UI besar yang tak terpakai selain kandidat `linux.svg` 52 KB.
