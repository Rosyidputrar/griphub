# 04 — Dependensi & Supply Chain

Repo: `/tmp/opencode/griphub-audit` @ `9f6c700` (read-only; `git status` tetap bersih setelah audit).
Metode: baca `pubspec.lock`/`package-lock.json` (versi persis), `npm audit --package-lock-only --json` (tanpa install/ubah lock), OSV API untuk seluruh 87 paket Pub, registry npm/pub.dev/GitHub API untuk versi & pin, `tool/bundle_runtime.py`, `agent/build.mjs`, workflow.

Ringkasan positif (terverifikasi):
- 87/87 paket hosted di `pubspec.lock` punya `sha256` dan **semuanya cocok** dengan `archive_sha256` pub.dev (0 mismatch).
- 255/255 entri `package-lock.json` punya `integrity`; semua `resolved` hanya `registry.npmjs.org`; tidak ada spec `file:`/`link:`/`git`.
- 6/6 GitHub Action di-pin ke commit SHA dan SHA tersebut **cocok** dengan tag mayor yang diklaim (checkout/setup-java/setup-python/setup-node/flutter-action/upload-artifact).
- Lisensi: proyek MIT (`LICENSE:1`); lisensi npm = MIT 165, Apache-2.0 57, BSD-3 16, ISC 12, BlueOak-1.0.0 2, Unlicense/BSD-2/0BSD 1 — **tidak ada GPL/AGPL/SSPL**, kompatibel.
- OSV: 0 advisory untuk 87 paket Pub pada versi yang di-lock.

---

## DEP-01 — Binary runtime Termux diunduh tanpa verifikasi checksum/signature

- **Severity:** High
- **Lokasi:** `tool/bundle_runtime.py:25` (`REPO = "https://packages.termux.dev/apt/termux-main"`), `:100-106` (`fetch`), `:146` (`INDEX = .../dists/stable/main/binary-{arch}/Packages`), `:158-160` (unduh `.deb`); dipanggil di `.github/workflows/release.yml:167`.
- **Masalah:** Skrip mengambil index `Packages` dan file `.deb` lalu mengekstraknya ke `jniLibs` tanpa membandingkan hash apa pun. Field `SHA256`/`Size` sudah tersedia di index dan sudah ikut ter-parse ke `fields`, tetapi tidak pernah dipakai; `InRelease`/`Release.gpg` (signature repo apt) juga tidak diverifikasi. Tidak ada TLS pinning. Hasilnya: byte native code (node, git, ssh, scp, rsync, curl, proot, ripgrep, fd) yang dieksekusi di perangkat berasal dari respons jaringan apa adanya.
- **Bukti:** Index `binary-aarch64/Packages` hari ini memuat `Package: nodejs-lts … SHA256: 28e23c83…` dan `Package: git … SHA256: 511a3bc1…`, sedangkan `def fetch()` (baris 100-106) hanya `urllib.request.urlopen(url)` lalu `dest.write_bytes(r.read())`. `grep -n SHA256 tool/bundle_runtime.py` → tidak ada. `dists/stable/InRelease` tersedia (HTTP 200, 14 016 byte) dan tidak dipakai.
- **Dampak:** MITM di jaringan build, cache/CDN Termux yang terkompromi, atau paket upstream yang diambil alih = eksekusi kode arbitrer di semua perangkat pengguna, tanpa jejak di diff repo (binary tidak di-commit; lihat `.gitignore:51`). Ini jalur supply chain paling langsung di proyek.
- **Perbaikan:** Verifikasi `SHA256` dari index sebelum ekstraksi (`hashlib.sha256(deb).hexdigest() == fields["SHA256"]`), idealnya verifikasi `InRelease` dengan `sqv`/`gpgv` + `termux-keyring` dan tolak bila signature tidak valid. Simpan `Version`+`Filename`+`SHA256` hasil resolusi ke file lock (`tool/runtime-lock.json`) yang di-review di PR.
- **Confidence:** High

## DEP-02 — Versi paket runtime Termux mengapung (build tidak reproducible)

- **Severity:** Medium
- **Lokasi:** `tool/bundle_runtime.py:146` (`dists/stable`, bukan snapshot bertanggal), `:157-160` (paket diambil lewat `resolve()` dari index terbaru).
- **Masalah:** Tidak ada pinning versi paket. Setiap build mengambil versi terbaru di repo; APK yang sama commit dapat berisi Node/git/OpenSSL berbeda. Ini juga memutus hubungan antara apa yang diaudit dan apa yang dikirim.
- **Bukti:** Hari ini index memberi `nodejs-lts 24.23.0`, `git 2.56.1-1`, `openssh 10.6p2`, `curl 8.24.0`; tidak ada angka versi di repo. Sementara CI memakai Node `22` (`release.yml:145`, `test.yml:35,86`), `server/bootstrap.sh:31` memakai `24.22.0`, dan `agent/build.mjs:97` menargetkan `node24`. Tiga versi Node berbeda untuk satu produk.
- **Dampak:** Regresi/perubahan perilaku yang tidak terdeteksi, update keamanan bisa masuk tanpa review, dan rollback tidak mungkin. Risiko CVE di runtime (Node/OpenSSL/git) tidak dapat dilacak per rilis.
- **Perbaikan:** Pin `Version`/`Filename`/`SHA256` per paket per ABI di file lock (lihat DEP-01), dan samakan versi Node CI ↔ runtime ↔ bootstrap (mis. 24.23.0 di ketiganya, atau 22.x di ketiganya).
- **Confidence:** High

## DEP-03 — `@earendil-works/pi-coding-agent` 1.3.0 tertinggal 7 rilis dan mem-pin dependensi rentan

- **Severity:** High
- **Lokasi:** `agent/package.json:16` (`"^1.3.0"`), `agent/package-lock.json:447-448` (1.3.0); sub-pohon `agent/package-lock.json:608-609` (`undici 8.10.2`), `:555-556` (`minimatch 10.2.6`).
- **Masalah:** Versi terpasang 1.3.0, sedangkan registry sudah 1.10.0. `npm audit` menandai paket ini **critical** (`range <=1.7.0`) karena ia mem-pin **versi eksak** dependensi yang sudah diperbaiki di rilis atas: `undici 8.10.2`, `minimatch 10.2.6`, `cross-spawn 7.0.6`. Karena pin eksak, `npm update` tidak bisa memperbaikinya — harus naik versi pi.
- **Bukti:** `npm audit --package-lock-only --json` → `@earendil-works/pi-coding-agent` severity `critical`, `range "<=1.7.0"`, `fixAvailable: true`. Registry `pi-coding-agent@1.3.0` deps: `undici 8.10.2`, `minimatch 10.2.6`, `cross-spawn 7.0.6`; `@1.10.0`: `undici 8.12.4`, `minimatch 11.0.9`, `cross-spawn 7.1.2` (semua di atas ambang patch advisory). Paket ini di-bundel ke APK (`agent/build.mjs:28-31` menginstal pi versi yang sama ke `agent.zip`).
- **Dampak:** undici 8.10.2 membawa 8 advisory, termasuk **TLS certificate validation bypass** (`GHSA-2m5v-pch6-74hx`, 7.4), cache poisoning/cross-user disclosure via redirect (`GHSA-4w7w-5xrc-9h26`, 7.4), dan beberapa DoS. Agent ini memang melakukan HTTP ke API provider LLM dari perangkat — jalur yang tepat kena.
- **Perbaikan:** Naikkan ke `@earendil-works/pi-coding-agent`/`pi-ai` **1.10.0** (dan `pi-mcp` 1.10.0), regenerasi `package-lock.json`, lalu jalankan `npm audit` sampai 0 critical/high. Perlu uji regresi karena melompat 7 minor.
- **Confidence:** High (versi & advisory terverifikasi via npm audit + registry; eksploitabilitas di Android tidak diuji)

## DEP-04 — `zod 4.6.5`: memory exhaustion saat validasi koleksi besar

- **Severity:** Medium
- **Lokasi:** `agent/package-lock.json:3471-3472` (`zod 4.6.5`); ditarik `@modelcontextprotocol/sdk` (`package-lock.json:1129`) dan SDK provider (`openai`, `@anthropic-ai/sdk`).
- **Masalah:** `GHSA-mrhx-c7xc-m3w5` (CVSS 7.5): validasi koleksi dengan constraint besar dapat menghabiskan memori. Lock hanya kurang satu patch dari versi aman.
- **Bukti:** `npm audit` → `zod`, severity `high`, `range "<4.6.6"`, terpasang `4.6.5`; registry tersedia `4.6.6`/`4.6.7`.
- **Dampak:** Schema zod dipakai untuk memvalidasi argumen tool/schema MCP (input dari model LLM, yang bisa dikendalikan lewat prompt/response provider). Payload besar → OOM → agent/terminal di perangkat mati (DoS lokal).
- **Perbaikan:** `4.6.7` (atau minimal `4.6.6`); range `^3.25 || ^4.0` di MCP SDK sudah mengizinkan, cukup regenerasi lock.
- **Confidence:** High untuk versi/advisory; Medium untuk reachability persis di jalur tool-args (perlu verifikasi kode zod call-site).

## DEP-05 — `cross-spawn 7.0.6`: command injection (critical upstream, Windows-only)

- **Severity:** Medium (label upstream: Critical)
- **Lokasi:** `agent/package-lock.json:1936-1937` (`cross-spawn 7.0.6`); dikonsumsi `@modelcontextprotocol/sdk` (`client/stdio.js`, dipakai `agent/src/mcp.ts:8`) dan `pi-coding-agent`/`pi-mcp`; ikut ter-bundle ke `host.mjs` (komentar `agent/build.mjs:102-104` menyebut cross-spawn SDK).
- **Masalah:** Tiga advisory: `GHSA-ghv9-86vm-4v8m` (critical, command injection pada `.bat`/`.cmd` di Windows), `GHSA-m6qr-m48x-3xhh`, `GHSA-w3gc-668g-rf8f` (8.1). Perbaikan ada di `7.1.1`/`7.1.2`.
- **Bukti:** `npm audit` → `cross-spawn`, `critical`, `range "7.0.0 - 7.1.0"`. Registry: `7.1.1`, `7.1.2` tersedia dan memenuhi `^7.0.5` yang diminta MCP SDK.
- **Dampak:** Di Android/Linux (target rilis) varian Windows tidak dapat dieksploitasi karena spawn memakai `execvp` path, bukan `cmd.exe`. Risiko nyata terbatas pada build/dev di Windows; namun kode rentan tetap dikirim di APK dan merupakan bagian dari temuan critical npm audit.
- **Perbaikan:** Regenerasi lock agar `cross-spawn 7.1.2` (cukup `npm update cross-spawn`; tidak perlu ubah `package.json`). Tetap lakukan bersama DEP-03.
- **Confidence:** High (versi+advisory); Medium untuk dampak (platform)

## DEP-06 — `minimatch 10.2.6`: ReDoS/glob amplification di dalam pi

- **Severity:** Low
- **Lokasi:** `agent/package-lock.json:555-556` (nested di bawah `pi-coding-agent`).
- **Masalah:** `GHSA-g3hv-75wg-m249` (globparts amplification → DoS) dan `GHSA-c859-jr93-m5j4` (`escape()` salah hasil); aman mulai `11.0.1`/`11.0.8`.
- **Bukti:** `npm audit` → `minimatch`, `moderate`, `range "7.0.0 - 11.0.7"`, terpasang `10.2.6` (pin eksak dari pi 1.3.0).
- **Dampak:** Pola glob dari input (mis. pola file pada tool pencarian) dapat memperlambat/menggantungkan proses agent. Bukan RCE.
- **Perbaikan:** Ikut DEP-03 (pi 1.10.0 → `minimatch 11.0.9`).
- **Confidence:** High

## DEP-07 — Hono / `@hono/node-server` usang di pohon MCP SDK

- **Severity:** Medium
- **Lokasi:** `agent/package-lock.json:2480-2481` (`hono 4.13.10`), `:1117-1118` (`@hono/node-server 2.1.1`).
- **Masalah:** Enam advisory hono (`GHSA-5r4p-p66f-jhc7`, `GHSA-4m76-xfj5-7975`, `GHSA-h7mg-cq63-vhpq`, `GHSA-46wx-v44x-9hh2`, `GHSA-4h7h-rv7c-7m2v`, `GHSA-3gg2-335m-rxc6`) dan tiga `@hono/node-server` (`GHSA-rmxm-3fg6-px4f`, `GHSA-jpvv-r467-5p4w`, `GHSA-qv5m-9pm6-hqp3`) — semuanya bypass middleware/path atau crash.
- **Bukti:** `npm audit` → `hono` `moderate` `range "<=4.13.15"` (terpasang 4.13.10), `@hono/node-server` `moderate` `range "1.19.10 - 2.1.5"` (terpasang 2.1.1). Perbaikan: hono `4.13.26`, node-server `2.1.11`; keduanya masih dalam range MCP SDK (`hono ^4.11.4`, `@hono/node-server ^1.19.9 || ^2.0.5`).
- **Dampak:** Aplikasi memakai MCP SDK **hanya sebagai client** (`agent/src/mcp.ts:7-9`), jadi server Hono/express kemungkinan tidak dimuat saat runtime; namun file-nya ikut dikirim di APK dan jalur server bisa aktif bila ada kode yang meng-import entry server. Bypass authz/path = eskalasi bila server MCP dijalankan.
- **Perbaikan:** Regenerasi lock (`npm update hono @hono/node-server`), atau naik MCP SDK bila perlu. Setelah itu jalankan `npm audit` untuk memastikan `client/*` tidak menarik versi rentan.
- **Confidence:** Medium (versi/advisory High; reachability perlu verifikasi)

## DEP-08 — Pohon web MCP SDK usang: express/qs/body-parser/ip-address/fast-uri

- **Severity:** Medium
- **Lokasi:** `agent/package-lock.json:2140-2141` (`express 5.2.1`), `:3004-3005` (`qs 6.16.0`), `:1780-1781` (`body-parser 2.3.0`), `:2568-2569` (`ip-address 10.7.2`), `:2220-2221` (`fast-uri 3.1.8`).
- **Masalah:** Lima paket di pohon `@modelcontextprotocol/sdk` berada di versi yang sudah punya patch keamanan.
- **Bukti:** `npm audit` → `body-parser` **high** `GHSA-27r3-jxmh-p828` (DoS trailing bytes, `range 2.0.0-2.3.0`); `fast-uri` moderate (scheme spoofing `GHSA-w74x-v6f9-j3xg`, host confusion `GHSA-wjr9-j795-jxcr`); `ip-address` moderate (`GHSA-rxp7-6hxx-x8q5`, quadratic parse); `qs` moderate (`GHSA-6pq8-jhm2-2vcw`). Versi aman: body-parser `2.4.0`, qs `6.17.2`, fast-uri `3.1.9`, ip-address `10.7.7` — semua masih memenuhi range induknya.
- **Dampak:** DoS/path-confusion pada permukaan HTTP MCP. Sama seperti DEP-07, kemungkinan tidak aktif karena hanya transport client yang dipakai, tetapi tetap terkirim.
- **Perbaikan:** `npm update` (regenerasi lock) lalu audit ulang; tambahkan langkah `npm audit --audit-level=high` di CI.
- **Confidence:** Medium

## DEP-09 — `ws 8.22.0`: memory exhaustion DoS

- **Severity:** Medium
- **Lokasi:** `agent/package-lock.json:3436-3437`; ditarik `@google/genai` (dep `^8.18.0`) dan `openai` (peer `^8.21.0`) di bawah `pi-ai`.
- **Masalah:** `GHSA-37g9-w4hg-h9qr` (CVSS 7.5): buffer PONG otomatis tanpa batas → memori habis; aman mulai `8.23.0`.
- **Bukti:** `npm audit` → `ws`, `high`, `range "8.0.0 - 8.22.2"`, terpasang `8.22.0`; registry `8.23.2` memenuhi range induk.
- **Dampak:** Jika provider memakai WebSocket (realtime) dan server/penyerang mengirim PING bertubi, agent OOM. Untuk pemakaian non-realtime, dampak rendah.
- **Perbaikan:** `npm update ws` (regenerasi lock) → `8.23.2`.
- **Confidence:** High untuk versi/advisory; Medium untuk reachability

## DEP-10 — Build APK menginstal dependensi ulang dari registry di luar lockfile

- **Severity:** Medium
- **Lokasi:** `agent/build.mjs:26-31` — `npm install --omit=dev --ignore-scripts --no-audit --no-fund @earendil-works/pi-coding-agent@${piVersion}` ke direktori stage baru; dipanggil `.github/workflows/release.yml:173`.
- **Masalah:** Yang diaudit/di-lock (`agent/package-lock.json`) bukan yang dikirim: tahap ini membuat pohon dependensi baru tanpa lockfile, sehingga semua dependensi transitif pi di-resolve dari range semver saat build. Hanya versi pi yang dipin eksak; tidak ada integrity hash untuk pohon stage. `--ignore-scripts` (baik) tapi tidak menghapus masalah determinisme.
- **Bukti:** `agent/build.mjs:28` menulis `package.json` kosong ke `stage/`, lalu `execSync("npm install …")`; tidak ada `npm ci`, tidak ada `package-lock.json` di stage; `cpSync(stage/node_modules, out/node_modules)` (baris ~110) mengirim pohon itu ke `agent.zip` → APK.
- **Dampak:** APK bisa berisi versi dependensi berbeda dari yang lolos audit (termasuk versi rentan/berbeda), dan build tidak reproducible — tarball registry yang berubah/hijack langsung masuk APK. Ini melemahkan seluruh kontrol lockfile npm.
- **Perbaikan:** Commit lockfile untuk stage (mis. `agent/pi-lock/package-lock.json`) dan pakai `npm ci --omit=dev --ignore-scripts`; atau `npm pack` tarball pi + deps yang sudah di-vendor dan diverifikasi `integrity`. Setelah itu jalankan `npm audit` pada pohon yang benar-benar dikirim.
- **Confidence:** High

## DEP-11 — `pip install lief` tanpa versi/hash di pipeline rilis

- **Severity:** Low
- **Lokasi:** `.github/workflows/release.yml:166`.
- **Masalah:** `lief` (library yang mem-parse dan **menulis ulang** ELF binaries di `bundle_runtime.py`) dipasang tanpa pin versi maupun `--require-hashes`.
- **Bukti:** `grep -rn "pip install" .github/workflows/` → satu baris, tanpa `==`; tidak ada `requirements.txt`/hash di repo.
- **Dampak:** Rilis baru `lief` (atau dependensi transitifnya) langsung dipakai tanpa review; kompromi paket = modifikasi binary native yang dikirim ke perangkat. Risiko lebih rendah dari DEP-01 karena PyPI punya TLS + hash resolver, tapi tetap tidak deterministik.
- **Perbaikan:** Pin `lief==<versi>` (dan `pip install --require-hashes -r tool/requirements.txt` dengan hash).
- **Confidence:** High

## DEP-12 — Toolchain build tidak dipin (Flutter `stable`, `ubuntu-latest`, Node 22)

- **Severity:** Low
- **Lokasi:** `.github/workflows/release.yml:149-152` (flutter-action `channel: stable`, tanpa `flutter-version`), `:69` (`runs-on: ubuntu-latest`); `.github/workflows/test.yml:102-105`; `release.yml:143-147` / `test.yml:33-37,84-88` (Node `"22"`).
- **Masalah:** Versi Flutter dan image runner mengapung; `pubspec.lock:720-722` mensyaratkan `flutter >=3.44.0`, yang dipenuhi oleh Flutter stabil mana pun. Tidak ada `flutter-version`/`FLUTTER_VERSION` di workflow (`grep` kosong).
- **Bukti:** `grep -rn "flutter-version" .github/workflows` → tidak ada. Node CI `22` vs runtime APK `nodejs-lts 24.23.0` vs `server/bootstrap.sh:31` `24.22.0`.
- **Dampak:** APK dari commit yang sama dapat berbeda (compiler/Dart/AGP resolution), sehingga hash rilis tidak dapat direproduksi dan regresi toolchain tidak terdeteksi. Ketidaksesuaian Node 22 (build) vs 24 (jalan) juga berisiko bug perilaku.
- **Perbaikan:** Pin `flutter-version: 3.x.y` + `cache: true`, pin runner ke `ubuntu-24.04` (atau self-hosted), dan samakan Node ke satu versi eksak di CI, bundel, dan bootstrap.
- **Confidence:** High

## DEP-13 — Tidak ada otomasi pemantauan dependensi; lockfile pub tertinggal

- **Severity:** Low
- **Lokasi:** `.github/workflows/` (hanya `release.yml`, `test.yml`), `agent/package.json` (tidak ada script `audit`), tidak ada `.github/dependabot.yml`.
- **Masalah:** Tidak ada Dependabot/Renovate, `npm audit`, OSV-Scanner, atau `dependency-review-action` di CI. Akibatnya 13 advisory npm (3 critical) menumpuk tanpa terdeteksi. Di sisi Flutter, beberapa dependensi langsung tertinggal dari rilis yang masih diizinkan range `^`.
- **Bukti:** `grep -rn "npm audit\|dependabot\|osv\|snyk\|trivy\|dependency-review" .github/ agent/package.json` → kosong; `ls .github` hanya `workflows/`. Perbandingan versi (pub.dev API): `file_picker 13.1.0` vs `13.6.1`, `flutter_svg 2.3.0` vs `2.6.0`, `markdown 7.3.1` vs `7.4.0`, `local_auth 3.0.2` vs `3.0.3`, `flutter_markdown_plus 1.0.12` vs `1.1.0`, `image_picker 1.2.3` vs `1.2.4`, `lucide_icons_flutter 3.1.20` vs `4.0.5`.
- **Dampak:** Regresi keamanan dependensi hanya ketahuan saat audit manual; jendela eksposur panjang.
- **Perbaikan:** Tambah job CI: `cd agent && npm audit --audit-level=high` + `flutter pub outdated` (atau `osv-scanner -r .`), dan aktifkan Dependabot untuk `pub`, `npm`, `github-actions`, `gradle`.
- **Confidence:** High

## DEP-14 — Paket pub tanpa maintenance / usang di pohon Flutter

- **Severity:** Low
- **Lokasi:** `pubspec.lock:243-250` (`highlight 0.7.0`), `:523-530` (`re_highlight 0.0.3`), `:339-346` (`isolate_contactor 4.1.0` via `re_editor`→`isolate_manager`), `:704-719` (`xterm 4.0.0` + `zmodem 0.0.6`).
- **Masalah:** Beberapa paket tidak dirawat dan/atau sudah tidak kompatibel dengan SDK saat ini; tidak ada advisory OSV, tetapi risiko maintenance nyata.
- **Bukti (pub.dev API):** `highlight 0.7.0` terakhir rilis **2021-03-07**, dependensi hanya `collection`, dan `environment.sdk = ">=2.12.0 <3.0.0"` — sementara proyek memakai `sdk: ^3.13.4` (`pubspec.yaml:7`). `re_highlight 0.0.3` (2024-02), `zmodem 0.0.6` (2023-04), `isolate_contactor 4.1.0` (2024-05, terakhir) ditarik `isolate_manager 4.1.5+1` yang dipin `re_editor 0.10.0` (versi terbaru isolate_manager: 6.3.2). `xterm 4.0.0` terakhir 2024-02. OSV query 87 paket → 0 advisory.
- **Dampak:** Perbaikan bug/keamanan tidak akan datang; constraint SDK `<3.0.0` pada `highlight` adalah tanda paket tidak mengikuti Dart 3 (lihat catatan verifikasi di bawah). Surface area bertambah tanpa manfaat (dua highlighter: `highlight` + `re_highlight`).
- **Perbaikan:** Ganti `highlight` dengan `re_highlight`/`highlight.js` yang sudah dipakai (`lib/ui/editor_screen.dart:9`), lalu hapus dependensi; evaluasi `xterm`/`zmodem` bila ada alternatif yang dirawat. **Perlu verifikasi:** `flutter pub get` tidak bisa dijalankan (Flutter SDK tidak terpasang), jadi belum dapat dipastikan apakah resolver menerima `highlight 0.7.0` pada Dart 3.13 atau lockfile ini hasil resolve SDK lama.
- **Confidence:** Medium (metadata maintenance High; dampak/kompatibilitas perlu verifikasi)

## DEP-15 — `file_picker` berpindah publisher/fork pada 13.0.0 (bukan typosquat, perlu review)

- **Severity:** Info
- **Lokasi:** `pubspec.yaml:10` (`file_picker: ^13.1.0`), `pubspec.lock:116-123` (`13.1.0`); paket federasi baru `android_file_picker 2.0.0` (`pubspec.lock:4-11`), `windows_file_picker 2.0.0` (`:688-695`).
- **Masalah:** `file_picker` berubah haluan: sampai `12.0.0` repo `github.com/miguelpruivo/flutter_file_picker`; mulai `13.0.0` repo `github.com/vicajilau/flutter_file_picker` dan publisher pub.dev menjadi `victorcarreras.dev`. Nama paket platform juga berubah (`file_picker_android` → `android_file_picker`). Ini pola yang sama dengan package takeover, meski di sini terlihat disengaja.
- **Bukti:** pub.dev API: `12.0.0` (2026-08-14) `repository: github.com/miguelpruivo/...`; `13.0.0` (2026-09-14) dan `13.1.0` `repository: github.com/vicajilau/...`; publisher endpoint → `victorcarreras.dev`. Halaman pub.dev memuat "…built on top of them. Thank you, Miguel." Versi terbaru `13.6.1` (2026-12-09). Semua `sha256` lock cocok dengan pub.dev, jadi tidak ada indikasi tampering.
- **Dampak:** Plugin dengan akses file penuh (flavor `full`) kini dirawat pihak baru; kepercayaan harus diberikan ulang. Bukan temuan kerentanan.
- **Perbaikan:** Catat perubahan publisher di review dependency, pertimbangkan pin eksak + review diff 13.0.0→13.6.1 sebelum upgrade; pastikan `android_file_picker`/`windows_file_picker` berasal dari repo yang sama (terverifikasi: `victorcarreras.dev`).
- **Confidence:** High (metadata), Info (severity)

---

### Catatan verifikasi yang belum bisa diselesaikan
- **Flutter SDK tidak terpasang**, jadi `flutter pub get`/`pub outdated`/`dart pub downgrade` tidak dijalankan. Semua perbandingan versi Pub memakai pub.dev API + `pubspec.lock` (sha256 87/87 cocok). Dampak `highlight 0.7.0` (DEP-14) perlu verifikasi resolver.
- **`npm ci` tidak dijalankan** (agar lock tidak berubah). `npm audit --package-lock-only` cukup untuk advisory, tetapi reachability runtime (DEP-04, DEP-07, DEP-08, DEP-09) belum diuji dengan `node --trace`/dynamic import.
- Untuk DEP-01/DEP-02, exploitabilitas bergantung pada jalur jaringan build (GitHub-hosted runner, TLS ke `packages.termux.dev`); tidak diuji secara dinamis.
