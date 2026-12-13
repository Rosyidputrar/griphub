# Audit Fungsional — Proyek, File, Editor, Git, Deploy, Preview, Server Mode

Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700`
Metode: audit READ-ONLY, trace statis UI → `lib/agent` → `agent/src`/`server`. Runtime Flutter/Node tidak dijalankan; klaim yang butuh perangkat/server ditandai **perlu verifikasi runtime**.

## Ringkasan

- 43 baris fitur: **24 Berfungsi**, **16 Sebagian**, **2 Tidak berfungsi**, **1 Perlu verifikasi runtime**.
- 13 temuan: **3 High**, **6 Medium**, **4 Low**.
- High: file besar memicu OOM/penolakan, editor merusak file non-UTF-8, clone repo tidak membuka chat.

## A. Matriks Fitur

| Fitur | Status | Bukti path:baris | Catatan |
|---|---|---|---|
| Buat project baru + chat | Berfungsi | `lib/ui/new_chat_sheet.dart:53-78`; `agent/src/host.ts:2478-2486` | Folder dibuat di workspace, cek nama duplikat, chat langsung dimulai. |
| Folder picker / buka folder mana pun | Berfungsi | `lib/ui/folder_picker.dart:151-154,357-369`; `lib/ui/home_shell.dart:1783-1791` | Full build bisa pilih storage HP; Play build hanya workspace (sesuai README Build). |
| Project picker / recent project | Sebagian | `agent/src/integrations.ts:1071-1088`; `lib/ui/home_shell.dart:1747` | Hanya folder langsung di workspace; project dari "Open folder" di luar workspace tidak pernah muncul di daftar/recent. |
| Ganti folder chat berjalan | Sebagian | `agent/src/host.ts:2478-2486`; `lib/ui/new_chat_sheet.dart:31-38` | Tidak ada perintah ganti `cwd` untuk chat yang sudah ada; harus mulai chat baru di folder lain. |
| Work profile Android | Perlu verifikasi | `lib/agent/agent_client.dart:124-127` | Kode menyadari path berbeda di work profile/second user; tidak ada device test. |
| Browse file/folder | Berfungsi | `lib/ui/files_screen.dart:181-214`; `lib/agent/agent_fs.dart:150-173` | Lokal dan server lewat `AgentFs`; breadcrumb, sort, filter. |
| Cari nama file + teks project | Berfungsi | `lib/ui/search_screen.dart:59-89`; `agent/src/host.ts:2704-2707`; `agent/src/workbench.ts:22-58` | `rg` untuk teks, `findFiles` untuk nama; hasil membuka editor di baris yang cocok. |
| Import/upload dari HP | Sebagian | `lib/ui/files_screen.dart:474-507` | Upload satu per satu benar, tetapi `FilePicker.pickFiles()` tanpa `allowMultiple`, jadi hanya satu file yang bisa dipilih. |
| Download/save/share file | Berfungsi | `lib/ui/files_screen.dart:450-471`; `lib/agent/remote_fs.dart:347-396` | Server: fetch ke cache HP lalu share/save; lokal: path langsung. |
| Rename/duplicate/delete | Berfungsi | `lib/ui/files_screen.dart:358-422`; `agent/src/fs.ts:377-419` | Cek nama bentrok di UI; server menolak `EEXIST`; hapus folder rekursif. |
| Preview gambar | Sebagian | `lib/ui/files_screen.dart:228-233`; `lib/ui/files_screen.dart:20,108` | PNG/JPG/GIF/WebP jalan; HEIC dianggap "image" oleh filter tetapi tidak oleh `_imageExts`. |
| File besar/biner | Sebagian | `lib/ui/editor_screen.dart:159-178`; `lib/agent/agent_fs.dart:189`; `lib/agent/remote_fs.dart:24,126-136` | Batas read-only 1,5 MB diterapkan setelah file dibaca penuh; server >64 MB langsung error. |
| Remote vs lokal | Sebagian | `lib/agent/remote_fs.dart:20-26,83-155`; `agent/src/host.ts:3150-3155` | Operasi dasar setara; batas baca 64 MB dan root server hanya workspace/skills/backups. |
| Editor buka/simpan | Berfungsi | `lib/ui/editor_screen.dart:159-189,223-265` | Simpan mengembalikan CRLF; status dirty; snackbar "Saved". |
| Conflict detection editor | Berfungsi | `lib/ui/editor_screen.dart:116-134,223-241` | Bandingkan byte disk dengan baseline; dialog Reload/Overwrite/Copy. Race kecil tetap ada karena write tanpa `expectModified`. |
| Undo/redo, find, line number | Berfungsi | `lib/ui/editor_screen.dart:341-347,424-445,538-575,625-766` | `re_editor`; find/replace, case/regex, nomor baris. |
| Encoding editor | Sebagian | `lib/ui/editor_screen.dart:173,177,246` | UTF-8 normal; encoding lain didekode lossy lalu ditulis UTF-8 (FUNC-B-02). |
| Editor mode server | Sebagian | `lib/agent/remote_fs.dart:24,83-155`; `lib/ui/editor_screen.dart:161-172` | Simpan/konflik jalan; file >64 MB tidak bisa dibuka sama sekali. |
| Diff view | Berfungsi | `lib/ui/diff_view.dart:9-34,142-202`; `lib/ui/git_screen.dart:984-1064` | Multi-file, nomor baris, biner, batas 4000 baris dengan lazy rows. |
| Changes screen | Sebagian | `lib/ui/changes_screen.dart:49-146`; `agent/src/checkpoints.ts:115-175` | Diff per checkpoint, undo, create checkpoint; hanya checkpoint yang dibuat guard. |
| Checkpoint/rewind per agent run | Sebagian | `agent/src/guard.ts:483-486`; `agent/src/host.ts:1734-1738`; `README.md:44` | Run interaktif dapat snapshot; run background di HP tidak (FUNC-B-04). |
| Terminal multi-tab / shell HP / container | Berfungsi | `lib/ui/terminal_screen.dart:21-145,389-428`; `lib/ui/container_screen.dart:65-109` | Tab persisten, shell Android, tab `box`, restart/rename/close. |
| SSH saved hosts | Berfungsi | `lib/ui/terminal_screen.dart:557-593`; `agent/src/integrations.ts:1127-1153` | Host disimpan jadi alias `~/.ssh/config`, `ssh <name>` dijalankan di tab. |
| Port forward | Sebagian | `lib/agent/port_forward.dart:20-58`; `lib/agent/remote_mode.dart:47-58` | Forward otomatis untuk preview/dev server; tidak ada UI menambah/daftar forward manual. |
| Git clone | Sebagian | `lib/ui/repos_screen.dart:49-60`; `lib/ui/home_shell.dart:1695` | Clone + session dibuat, tetapi chat tidak dibuka (FUNC-B-03). |
| Git status/stage/commit | Berfungsi | `lib/ui/git_screen.dart:158-173,540-614`; `agent/src/gitops.ts:89-154` | Staging per file/semua, commit all, rename path dua sisi. |
| Git push/pull | Berfungsi | `lib/ui/git_screen.dart:175-184`; `agent/src/gitops.ts:256-268` | `pull --ff-only`, push `-u`; log task. |
| Git branch | Sebagian | `lib/ui/git_screen.dart:186-199,828-982`; `lib/ui/repos_screen.dart:264` | Checkout/create lokal jalan; remote branch tidak di-fetch saat membuka sheet (FUNC-B-06). |
| Git diff | Berfungsi | `lib/ui/git_screen.dart:201-217`; `agent/src/gitops.ts:103-116` | Diff staged/unstaged, untracked diperlakukan sebagai all-new. |
| Login GitHub device-code/token | Berfungsi | `lib/ui/accounts_screen.dart:296-350`; `agent/src/integrations.ts:656-670` | Device flow butuh Client ID OAuth; token fallback tersedia. |
| Issues → PR | Sebagian | `lib/ui/git_screen.dart:232-258,1151-1240`; `agent/src/host.ts:2653-2664` | UI hanya mengisi prompt "open a PR"; PR dibuat host hanya lewat tombol Create PR manual, tidak ada tool agent langsung. |
| Actions watch | Tidak berfungsi | `lib/agent/integrations.dart:547-549`; `agent/src/host.ts:2603` | `watchCi`/`ci_watch` ada di client/host tetapi tidak dipanggil UI mana pun (FUNC-B-05). |
| Git identity | Sebagian | `agent/src/integrations.ts:968-975` | Diisi otomatis dari akun GitHub; tidak ada UI ubah nama/email git. |
| Deploy GitHub Pages | Berfungsi | `lib/ui/deploy_sheet.dart:85-140,296-319`; `agent/src/integrations.ts:1588-1655` | Konfirmasi repo+visibility, push branch `gh-pages`, tunggu Actions. |
| Deploy Vercel | Berfungsi | `lib/ui/deploy_sheet.dart:426-435`; `agent/src/integrations.ts:1330-1390` | Production/preview, upload manifest, stream build. |
| Deploy SSH/rsync | Berfungsi | `lib/ui/deploy_sheet.dart:484-504`; `agent/src/integrations.ts:1662-1690` | Konfirmasi server/folder; `walk` hanya file yang diizinkan; fallback scp. |
| Konfirmasi tujuan + folder saja | Berfungsi | `lib/ui/deploy_sheet.dart:85-140`; `agent/src/integrations.ts:1770-1790` | Pages/Vercel/SSH menampilkan tujuan; `walk` membuang dotfile/symlink/node_modules. Cloudflare tidak dikonfirmasi (di luar klaim README). |
| Dev server tunnel | Berfungsi | `lib/ui/chat_extras.dart:1037-1055`; `agent/src/workbench.ts:258-307` | localhost.run lewat ssh; link disalin/dibuka. |
| Preview live reload / HTML / remote | Berfungsi | `lib/ui/preview_screen.dart:64-118`; `lib/ui/preview_open.dart:31-81`; `lib/agent/remote_mode.dart:56-64` | Live 1,5 detik, base dir lokal, server via `preview_serve` + port forward. |
| Buka preview di browser | Tidak berfungsi | `lib/ui/preview_screen.dart:153-160` | AppBar hanya punya Reload; tidak ada aksi membuka URL preview di browser luar (FUNC-B-12). |
| Server setup code/bootstrap/daemon/reconnect | Berfungsi | `lib/ui/server_screen.dart:420-540`; `lib/agent/remote_mode.dart:100-235`; `lib/agent/remote_profile.dart:260-403` | Setup paste, kode griphub1, SSH config, test/switch, reconnect banner. |
| Server install/update agent | Berfungsi | `lib/agent/remote_mode.dart:190-235`; `lib/ui/server_screen.dart:521-539` | Copy bundle + `host_restart whenIdle`; hasil dilaporkan. |
| Backup/restore server | Sebagian | `lib/ui/backup_screen.dart:134-180`; `lib/agent/remote_mode.dart:320-396`; `agent/src/host.ts:2817-2833` | Auto-backup dan restore normal jalan; file `.ghb/.ghs` di mode server memakai jalur restore zip (FUNC-B-13). |

## B. Temuan

### FUNC-B-01 — File besar dibaca penuh sebelum mode read-only; OOM di HP, gagal total di server

- **Severity:** High
- **Lokasi:** `lib/ui/editor_screen.dart:159-178`; `lib/agent/agent_fs.dart:189`; `lib/agent/remote_fs.dart:24,126-136`
- **Masalah:** Editor menetapkan `_readOnly` berdasarkan ukuran **setelah** `_fs.read()` mengembalikan seluruh isi file. `LocalFs.read` tidak punya batas; `RemoteFs` menolak file >64 MB sebelum editor sempat menampilkan mode read-only.
- **Bukti:**
  - `lib/ui/editor_screen.dart:161` — `final bytes = await _fs.read(widget.path);`
  - `lib/ui/editor_screen.dart:172` — `_readOnly = bytes.length > _maxEditableBytes;`
  - `lib/agent/agent_fs.dart:189` — `Future<Uint8List> read(String path) => File(path).readAsBytes();`
  - `lib/agent/remote_fs.dart:133-135` — `if (limit && s > maxRead) { throw AgentError('... is too large to open ...', code: 'too_large'); }`
- **Dampak pengguna:** Membuka log/dump besar di HP mengalokasikan seluruh file ke RAM (berpotensi OOM/crash). Di mode server, file >64 MB tidak bisa dibuka sama sekali, meski UI menjanjikan "Large file ... opened read-only".
- **Perbaikan:** `stat()` dulu; untuk file besar baca hanya head/chunk yang ditampilkan, atau tampilkan metadata + tombol download; untuk `RemoteFs` naikkan/stream `maxRead` khusus mode read-only.
- **Confidence:** High (statis; perilaku OOM perlu verifikasi runtime perangkat).

### FUNC-B-02 — Simpan file non-UTF-8 menulis UTF-8 lossy (data rusak permanen)

- **Severity:** High
- **Lokasi:** `lib/ui/editor_screen.dart:173,177,246`
- **Masalah:** Semua byte didekode dengan `utf8.decode(..., allowMalformed: true)`, sehingga byte non-UTF-8 menjadi U+FFFD; saat simpan, seluruh teks di-encode UTF-8. File Latin-1/Shift-JIS/GBK rusak walau pengguna hanya mengubah satu karakter.
- **Bukti:**
  - `lib/ui/editor_screen.dart:173` — `final text = utf8.decode(bytes, allowMalformed: true);`
  - `lib/ui/editor_screen.dart:177` — `_saved = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');`
  - `lib/ui/editor_screen.dart:246` — `final bytes = utf8.encode(_crlf ? text.replaceAll('\n', '\r\n') : text);`
- **Dampak pengguna:** Kehilangan data senyap pada proyek ber-encoding lama; file tampak tersimpan ("Saved") tetapi isinya berubah.
- **Perbaikan:** Deteksi BOM/validitas UTF-8; jika tidak valid, buka read-only/binary atau pertahankan byte asli dan encoding saat simpan; jangan pernah menulis hasil decode lossy.
- **Confidence:** High.

### FUNC-B-03 — Clone repo / "Open in a new chat" tidak membuka chat, hanya kembali ke Home

- **Severity:** High
- **Lokasi:** `lib/ui/repos_screen.dart:49-60`; pembanding `lib/ui/home_shell.dart:1678-1695`
- **Masalah:** `ReposScreen._open` membuat session baru lalu `popUntil(isFirst)`, tanpa `openChat`. Alur lain (`home_shell._open(ProjectInfo)`) memanggil `openChat` setelah session. Akibatnya clone berhasil tetapi pengguna tidak melihat chat-nya.
- **Bukti:**
  - `lib/ui/repos_screen.dart:57-59` — `if (!await widget.agent.newSession(dir: path)) return;` lalu `if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);`
  - `lib/ui/repos_screen.dart:17-18` — komentar kelas: "clone it into the workspace and start a session in it."
  - `lib/ui/home_shell.dart:1694-1695` — `if (mounted) await openChat(context, agent);`
- **Dampak pengguna:** Setelah Clone/Repo "Open in a new chat", layar kembali ke Home tanpa chat; pengguna mengira clone gagal dan mengulang. Session baru tetap ada di host tetapi tidak terlihat.
- **Perbaikan:** Setelah `popUntil`, panggil `openChat(context, agent)` (dengan context Home), atau kembalikan path dari ReposScreen lalu caller yang membuka chat.
- **Confidence:** High.

### FUNC-B-04 — Background/scheduled run di HP tidak punya guard/checkpoint; klaim "checkpoint for every run" tidak benar

- **Severity:** Medium
- **Lokasi:** `agent/src/host.ts:1734-1738,461-476`; `agent/src/guard.ts:483-486`; `README.md:44`
- **Masalah:** Snapshot otomatis hanya dibuat oleh extension Guard pada `tool_call`. Guard dipasang bila `interactive` atau `unattended` (server). `backgroundSession` di HP memakai `interactive:false` dan `unattended: undefined`, jadi run background/scheduled tidak punya Guard dan tidak punya checkpoint.
- **Bukti:**
  - `agent/src/host.ts:1734-1738` — `interactive: false, ... unattended: server ? unattendedGuard(cwd || workspace) : undefined,`
  - `agent/src/host.ts:465` — `...(opts.interactive ? [{ name: "griphub", factory: guard.extension, hidden: true }] : []),`
  - `agent/src/guard.ts:483-486` — `if (coding && ... !this.changedThisRun) { ... await this.hooks.checkpoint(cwd, "Before the agent's changes")... }`
  - `README.md:44` — "a checkpoint/undo for every agent run."
- **Dampak pengguna:** Tugas background/jadwal di HP dapat mengubah/menghapus file tanpa checkpoint; layar Changes kosong untuk run itu, sehingga undo per run tidak tersedia. Hanya run interaktif (dan background di server) yang bisa di-undo.
- **Perbaikan:** Pasang extension checkpoint-only untuk run background HP, atau ambil snapshot dari runner sebelum run; jangan bergantung pada Guard interaktif.
- **Confidence:** High (statis).

### FUNC-B-05 — `watchCi` / `ci_watch` tidak punya entry point UI; Actions hanya terlihat saat deploy

- **Severity:** Medium
- **Lokasi:** `lib/agent/integrations.dart:547-549`; `agent/src/host.ts:2603`; `README.md:46`
- **Masalah:** Client punya `watchCi()` dan host punya `ci_watch`, tetapi tidak ada satu pun pemanggil di `lib/ui`. README menjanjikan "follow GitHub Actions runs"; satu-satunya CI yang bisa diikuti adalah build Pages/Vercel yang dipicu dari deploy.
- **Bukti:**
  - `lib/agent/integrations.dart:547-549` — `/// Follows GitHub Actions ...` dan `Future<void> watchCi(...) => _task('ci_watch', ...)`
  - `agent/src/host.ts:2603` — `case "ci_watch": return integrations.watchProject(cwd, taskLog(cmd));`
  - Grep `watchCi`/`ci_watch` di `lib/ui`: tidak ada hasil.
- **Dampak pengguna:** Tidak bisa memantau Actions untuk commit/PR biasa; fitur hanya hidup saat deploy, bertentangan dengan README dan kebutuhan review PR.
- **Perbaikan:** Tambahkan aksi/tab "Actions" di Git screen yang memanggil `watchCi()` dan menampilkan `CiPanel` + log, atau hapus klaim README.
- **Confidence:** High.

### FUNC-B-06 — `BranchSheet.fetch` tidak pernah `true`; daftar remote branch basi

- **Severity:** Medium
- **Lokasi:** `lib/ui/git_screen.dart:190,828-829,852-855`; `lib/ui/repos_screen.dart:233-242,264`
- **Masalah:** `BranchSheet` punya opsi `fetch` untuk `gitFetch` sebelum daftar branch, tetapi Git screen memanggil tanpa `fetch`, dan ReposScreen memakai `fetch: _status == null` padahal `_status` sudah diisi status lokal sebelum fetch pada `initState`.
- **Bukti:**
  - `lib/ui/git_screen.dart:828-829` — "With [fetch], origin is fetched first so branches pushed to GitHub since the clone are listed".
  - `lib/ui/git_screen.dart:852-855` — `if (widget.fetch) { ... await widget.features.gitFetch(...) }`
  - `lib/ui/git_screen.dart:190` — `BranchSheet(features: _f)` (default `fetch:false`).
  - `lib/ui/repos_screen.dart:264` — `BranchSheet(..., fetch: _status == null)`; `_status` diisi lebih dulu di `_refresh` (`:236-238`).
- **Dampak pengguna:** Branch yang baru dibuat/di-push dari perangkat lain tidak muncul sampai user melakukan Pull (yang kebetulan fetch) atau clone ulang; "pick branches" tidak menampilkan kondisi GitHub terbaru.
- **Perbaikan:** Fetch saat sheet dibuka (`fetch: true` saat online) atau sediakan tombol refresh/fetch eksplisit di BranchSheet.
- **Confidence:** High.

### FUNC-B-07 — Project picker hanya membaca workspace; folder dari "Open folder" hilang dari daftar

- **Severity:** Medium
- **Lokasi:** `agent/src/integrations.ts:1071-1088`; `lib/ui/home_shell.dart:1747`; `README.md:43`
- **Masalah:** `Integrations.projects()` hanya `readdirSync(this.workspace)`. Folder yang dibuka lewat FolderPicker di luar workspace (fitur "open any folder on the phone") tetap bisa dipakai di chat, tetapi tidak pernah masuk Projects/recent project.
- **Bukti:**
  - `agent/src/integrations.ts:1072-1075` — `for (const name of readdirSync(this.workspace)) { const dir = join(this.workspace, name); ... }`
  - `lib/ui/home_shell.dart:1747` — daftar project dibangun dari `it.projects`.
  - `README.md:43` — "you can open any folder on the phone."
- **Dampak pengguna:** Project di Download/Documents hanya bisa dibuka dengan menelusuri folder lagi setiap kali; tidak muncul di daftar project/recent, sehingga alur "project picker" tidak lengkap.
- **Perbaikan:** Simpan daftar recent/pinned path di app state (atau profile) dan gabungkan dengan `projects()`; sertakan folder luar workspace yang punya histori chat.
- **Confidence:** High.

### FUNC-B-08 — Install/remove container di HP tidak diblokir saat agent/background berjalan

- **Severity:** Medium
- **Lokasi:** `lib/ui/container_screen.dart:90-109,187-190,213`; `agent/src/host.ts:2839-2850`
- **Masalah:** Di layar container HP, tombol **Install** selalu aktif; hanya switch "Use as the agent's shell" dan **Remove** yang memeriksa `agent.busy`. Host juga tidak memakai guard di cabang phone (`container_install` langsung `container.install`), sedangkan cabang server memanggil `guardBoxWork(cmd)`. `_remove` juga tidak menangkap error.
- **Bukti:**
  - `lib/ui/container_screen.dart:187-190` — `PrimaryButton(... onPressed: _install)`
  - `lib/ui/container_screen.dart:213` — switch: `onChanged: widget.agent.busy ? null : _setShell`
  - `lib/ui/container_screen.dart:106-108` — `await it.removeContainer(); await widget.agent.refreshState();` (tanpa try/catch)
  - `agent/src/host.ts:2841-2846` — server: `guardBoxWork(cmd)`; phone: `await container.install(...)` tanpa guard.
- **Dampak pengguna:** Rootfs container bisa ditukar/dihapus saat agent atau background job sedang menjalankan perintah di dalamnya: perintah putus, install gagal, atau container hilang di tengah pekerjaan. Kegagalan remove tidak memberi pesan.
- **Perbaikan:** Nonaktifkan Install/Remove selama agent/busy/background job; tambahkan guard setara `guardBoxWork` untuk phone; bungkus `_remove` dengan error handling.
- **Confidence:** Medium-High (jalur statis jelas; dampak runtime perlu diuji).

### FUNC-B-09 — Deteksi file biner hanya 8 KB pertama

- **Severity:** Medium
- **Lokasi:** `lib/ui/editor_screen.dart:163-171`
- **Masalah:** `_binary` hanya melihat byte NUL pada 8192 byte pertama. File biner yang tidak punya NUL di awal (mis. beberapa format terkompresi/PDF tertentu) dianggap teks, dimuat ke `CodeLines`, dan bisa disimpan sebagai teks.
- **Bukti:**
  - `lib/ui/editor_screen.dart:164` — `final head = bytes.length > 8192 ? bytes.sublist(0, 8192) : bytes;`
  - `lib/ui/editor_screen.dart:165-170` — `if (head.contains(0)) { _binary = true; ... }`
- **Dampak pengguna:** File biner dapat terbuka sebagai teks "acak"; menekan Save merusak file.
- **Perbaikan:** Uji NUL/karakter kontrol pada sampel lebih besar, validasi UTF-8, atau sediakan fallback hex/binary saat decode mencurigakan.
- **Confidence:** High.

### FUNC-B-10 — "Import from phone" hanya bisa memilih satu file

- **Severity:** Low
- **Lokasi:** `lib/ui/files_screen.dart:474-507`
- **Masalah:** Alur mendukung banyak file (loop, progres per file, pesan "Imported {n} files"), tetapi `FilePicker.pickFiles()` dipanggil tanpa `allowMultiple`.
- **Bukti:** `lib/ui/files_screen.dart:475` — `final picked = await FilePicker.pickFiles();`
- **Dampak pengguna:** Tidak bisa mengimpor beberapa file sekaligus; pesan plural tidak pernah muncul.
- **Perbaikan:** `FilePicker.pickFiles(allowMultiple: true)` dan pertahankan loop yang sudah ada.
- **Confidence:** High (default API `allowMultiple=false`).

### FUNC-B-11 — HEIC dikategorikan gambar, tetapi dibuka sebagai editor biner

- **Severity:** Low
- **Lokasi:** `lib/ui/files_screen.dart:20,105-108,224-248`
- **Masalah:** `fileKind` memasukkan `heic` sebagai `FileKind.image`, tetapi `_imageExts` (dipakai `_open` dan `_iconFor`) tidak memuatnya. Tap file HEIC jatuh ke `EditorScreen` dan berakhir di layar "Binary file".
- **Bukti:**
  - `lib/ui/files_screen.dart:20` — `const _imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp'};`
  - `lib/ui/files_screen.dart:108` — `if (... || const {'svg','ico','bmp','heic'}.contains(ext)) return FileKind.image;`
  - `lib/ui/files_screen.dart:228` — `if (_imageExts.contains(ext)) { ... } else { EditorScreen(...) }`
- **Dampak pengguna:** Filter "Images" menampilkan HEIC, tetapi tidak bisa dipratinjau.
- **Perbaikan:** Tambahkan `heic` ke `_imageExts` + dukungan dekode, atau keluarkan dari `FileKind.image` agar konsisten.
- **Confidence:** High.

### FUNC-B-12 — Preview tidak punya aksi "buka di browser" dan menelan error WebView

- **Severity:** Low
- **Lokasi:** `lib/ui/preview_screen.dart:76-80,153-160`
- **Masalah:** AppBar preview hanya berisi Reload. `NavigationDelegate` hanya menangani `onPageStarted/onPageFinished`; error resource/URL tidak pernah ditampilkan. URL dev server/preview tidak bisa dikirim ke browser eksternal dari layar ini.
- **Bukti:**
  - `lib/ui/preview_screen.dart:153-160` — actions: `IconButton(tooltip: tr('Reload'), ...)` satu-satunya aksi.
  - `lib/ui/preview_screen.dart:76-80` — hanya `onPageStarted` dan `onPageFinished`.
- **Dampak pengguna:** Preview gagal tampil sebagai halaman kosong tanpa penjelasan; tidak bisa membuka halaman yang sama di browser (mis. untuk DevTools/ekstensi).
- **Perbaikan:** Tambahkan aksi `openUrl`/`launchUrl` untuk `widget.url`, dan `onWebResourceError` yang menampilkan pesan + tombol coba lagi.
- **Confidence:** High.

### FUNC-B-13 — Restore `.ghb/.ghs` saat mode server memakai pemanggil restore zip

- **Severity:** Low
- **Lokasi:** `lib/ui/backup_screen.dart:95-120,134-180`; `lib/agent/features.dart:611-614`; `agent/src/host.ts:2817-2833`
- **Masalah:** Di mode server, `_restore` selalu memanggil `features.restoreBackup(path)` → `backup_restore`, yang membaca zip. File otomatis `.ghb`/`.ghs` bukan zip dan butuh `backup_restore_server` + recovery key. Hanya mode HP yang mengkhususkan `.ghb`.
- **Bukti:**
  - `lib/ui/backup_screen.dart:138-140` — khusus `!_server && path.endsWith('.ghb')`.
  - `lib/agent/features.dart:611-614` — `restoreBackup` selalu `client.call('backup_restore', {'path': path})`.
  - `agent/src/host.ts:2817-2825` — `backup_restore_server` yang mendekripsi/memulihkan snapshot; `backup_restore` (`:2832-2833`) hanya `restoreLocalBackup(cmd.path)`.
- **Dampak pengguna:** Memilih backup otomatis dari server/HP saat terhubung ke server gagal dengan error zip, tanpa permintaan recovery code.
- **Perbaikan:** Deteksi `.ghb/.ghs` dan arahkan ke `backup_restore_server` (dengan dialog recovery key) atau blokir dengan pesan yang mengarahkan ke "Restore on this phone".
- **Confidence:** Medium.

## Catatan Verifikasi Runtime

- **Perlu diuji di perangkat:** OOM file besar (FUNC-B-01), WebView preview CSS/JS relatif, izin storage/work profile, dan perilaku container saat agent streaming (FUNC-B-08).
- **Perlu diuji dengan server:** Batas 64 MB `RemoteFs`, restore `.ghb/.ghs`, preview `preview_serve` + port forward, serta Actions/CI setelah `watchCi` dipasang ke UI.
- Tidak ada perubahan file/repo yang dilakukan selama audit ini.
