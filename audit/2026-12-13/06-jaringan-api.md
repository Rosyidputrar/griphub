# 06 — Jaringan & API (READ-ONLY)

Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700`. Audit hanya-baca; tidak ada file repo yang diubah.
Fokus: TLS/pinning, redirect, timeout/retry, fallback, SSRF, kebocoran log/error, binding server, auth endpoint lokal, rate limit, DNS/DoH, update APK, SSH host key, tunnel. Prompt injection, manifest, CVE tidak dibahas.

---

## NET-01

- **Severity**: High
- **Lokasi**: `agent/src/web.ts:633-637`, `agent/src/web.ts:650-652`, `agent/src/web.ts:675-682`; `agent/src/dns.ts:96-118`
- **Masalah**: Pemeriksaan SSRF (`assertPublicUrl`) dan koneksi HTTP adalah dua resolusi DNS yang terpisah — hasil pemeriksaan tidak di-pin ke alamat yang benar-benar dihubungi. Selain itu, ketika DoH aktif, pemeriksa memakai resolver sistem sedangkan `fetch` memakai resolver DoH (named import `dns.lookup` tidak live), sehingga nama bisa menjawab "publik" saat diperiksa lalu "privat" saat dihubungi (DNS rebinding).
- **Bukti**:
  - `agent/src/web.ts:633-636`: `/** Every address [host] resolves to, through the same lookup the connection will use (the DoH one when it is on). */ const resolveAll: Resolve = (host) => new Promise(... dnsLookup(host, { all: true }, ...))`
  - `agent/src/web.ts:650-652`: `const addresses = await resolve(host); ... if (addresses.some(isPrivateAddress)) throw refuse();` — hanya memeriksa, tidak mengembalikan IP untuk dipakai koneksi.
  - `agent/src/web.ts:677-682`: `await assertPublicUrl(target, deps.resolve); res = await doFetch(target.href, {...})` — `doFetch` me-resolve ulang nama sendiri.
  - `agent/src/dns.ts:96-97`: `(dns as any).lookup = function lookup(...)` — patch hanya pada properti modul; uji Node 22 di mesin audit: setelah `dns.lookup = f`, `import { lookup } from "node:dns"` tetap menunjuk fungsi lama (`lookup === dns.lookup` → `false`). Jadi dengan DoH `cloudflare/google/custom`, pemeriksa memakai DNS sistem.
  - Tes yang ada ( `agent/test/web-ssrf.test.mjs` ) hanya menguji redirect per-hop dan tabel resolver statis; tidak ada tes rebinding maupun pengecekan bahwa IP yang divalidasi = IP koneksi.
- **Dampak**: Halaman/model dapat memakai nama yang di-rebind ke `127.0.0.1`, `169.254.169.254` (metadata cloud), atau layanan internal server, lalu **isi respons dibaca kembali ke model**. Pada deployment server ini setara pencurian kredensial instance; pada HP, membuka layanan loopback aplikasi lain (preview/dev server). Batas "web_fetch only reaches public web addresses" (`web.ts:644`) tidak dapat dijamin.
- **Perbaikan**: Resolve sekali, tolak bila ada alamat privat, lalu hubungkan ke IP hasil resolusi itu (undici `Agent`/`dispatcher` dengan `connect.lookup` yang mengembalikan alamat tervalidasi; set `Host`/SNI ke hostname asli). Jangan mengandalkan dua lookup. Pakai resolver yang sama untuk cek dan koneksi (panggil `dns.lookup` saat runtime, bukan binding hasil import), dan tambahkan tes rebinding (jawaban publik→privat).
- **Confidence**: Tinggi untuk celah desain; Menengah untuk eksploitasi penuh (butuh DNS penyerang/TTL 0 dan nama yang dapat di-rebind). Perlu verifikasi pada bundle final `host.mjs` bahwa esbuild mempertahankan named import (perilaku Node yang diuji sudah menunjukkan demikian).

---

## NET-02

- **Severity**: Medium
- **Lokasi**: `android/app/src/main/kotlin/id/griphub/agent/AgentRuntime.kt:74-75`, `:105-110`, `:255-273`; tidak ada pinning di `agent/src/router.ts:30,451`, `agent/src/providers.ts:24,494`
- **Masalah**: Semua CA tepercaya Android — termasuk CA yang di-install pengguna — diekspor ke Node (`NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`) dan ke git/curl (`GIT_SSL_CAINFO`, `CURL_CA_BUNDLE`). Tidak ada certificate pinning untuk `griphubrouter.web.id` maupun API integrasi (GitHub/Vercel/Cloudflare), sehingga siapa pun yang dapat menanam CA pengguna dapat membuka TLS seluruh trafik host.
- **Bukti**:
  - `AgentRuntime.kt:255-256`: `Node only trusts its bundled Mozilla roots. Hand it everything Android trusts too (system and user-installed CAs), so TLS works behind the same proxies and VPNs...`
  - `AgentRuntime.kt:258-260`: `val store = KeyStore.getInstance("AndroidCAStore").apply { load(null) }` lalu `AgentRuntime.kt:105-110` memasang `NODE_EXTRA_CA_CERTS`/`SSL_CERT_FILE`/`GIT_SSL_CAINFO`/`CURL_CA_BUNDLE` ke `cacerts.pem`.
  - `router.ts:451-452`: fetch biasa ke `${ROUTER_ORIGIN}${path}` dengan `Authorization: Bearer ${key}`; `providers.ts:494-496` mengirim `authorization: Bearer ${apiKey}` — tanpa pin.
- **Dampak**: MITM pasif (proxy perusahaan/MDM, CA yang dipasang lewat "wifi profile", atau malware dengan persetujuan pengguna) dapat membaca API key GripHub, token GitHub/Vercel/Cloudflare, isi prompt/chat, dan respons model. Kebijakan Android normal (aplikasi tidak memercayai CA pengguna sejak Android N) sengaja dilonggarkan.
- **Perbaikan**: Pertahankan dukungan proxy hanya untuk host yang memang perlu; jangan ekspor CA pengguna ke semua koneksi. Tambahkan pinning (public-key pin) untuk origin router dan endpoint integrasi, atau minimal pisahkan trust store: CA sistem untuk umum, CA pengguna hanya bila pengguna mengaktifkan opsi "trust user CAs" dengan peringatan.
- **Confidence**: Tinggi (kode eksplisit); dampak bergantung pada ada/tidaknya CA pengguna di perangkat.

---

## NET-03

- **Severity**: Medium
- **Lokasi**: `lib/agent/updater.dart:183-192`, `:217-227`; `android/app/src/main/kotlin/id/griphub/agent/Updater.kt:116-136`, `:181-200`
- **Masalah**: Verifikasi integritas APK update bersifat opsional dan URL unduhan tidak dibatasi ke HTTPS di sisi aplikasi. Jika rilis tidak menyertakan `digest`, pemeriksaan SHA-256 dilewati seluruhnya; tidak ada verifikasi sertifikat penanda tangan APK di kode aplikasi (hanya validasi implisit Android saat instalasi).
- **Bukti**:
  - `updater.dart:183,191`: `final digest = asset['digest'] as String?;` → `sha256: digest != null && digest.startsWith('sha256:') ? digest.substring(7) : null`
  - `updater.dart:189`: `assetUrl: asset['browser_download_url'] as String` — tidak ada cek skema.
  - `Updater.kt:121`: `DownloadManager.Request(Uri.parse(url))` — URL apa pun diterima; DownloadManager mengikuti redirect.
  - `Updater.kt:185-189`: `if (!expected.isNullOrEmpty() && sha256(file) != expected) { ... "corrupt" }` — bila hash kosong, file apa pun diterima dan langsung dibuka installer.
  - `Updater.kt:194-199`: `FileProvider.getUriForFile(...)` + `ACTION_VIEW` tanpa membandingkan signer dengan paket terpasang.
- **Dampak**: Bila aset rilis tidak punya digest (rilis lama/CI yang tidak mengisi `digest`) atau metadata rilis dapat dimanipulasi, tidak ada kontrol integritas sama sekali; unduhan lewat redirect ke `http://` juga tidak ditolak aplikasi. Android tetap menolak APK dengan sertifikat berbeda, jadi dampak penuh memerlukan kompromi kunci penandatangan; tanpa itu dampaknya DoS/upaya instalasi gagal.
- **Perbaikan**: Wajibkan `sha256` (tolak memperbarui bila tidak ada), tolak URL non-`https`, batasi ukuran/host unduhan, dan verifikasi sertifikat penanda tangan APK sama dengan paket terpasang sebelum `ACTION_VIEW`. Tampilkan hash ke pengguna.
- **Confidence**: Tinggi untuk celah; dampak bergantung pada kebijakan rilis dan kunci signing.

---

## NET-04

- **Severity**: Medium
- **Lokasi**: `agent/src/mcp.ts:85-86`, `:132`; `agent/src/notify.ts:38`; `agent/src/dns.ts:43`; `agent/src/skills.ts:150,157`; `android/app/src/main/res/xml/network_security_config.xml:6-9`
- **Masalah**: Host menerima endpoint **http://** untuk beberapa jalur yang membawa kredensial, dan kebijakan cleartext Android (NSC) tidak menutup soket native Node. Klaim "hanya loopback yang boleh cleartext" tidak berlaku untuk `fetch`/OpenSSL di host.
- **Bukti**:
  - `mcp.ts:85-86`: `new StreamableHTTPClientTransport(new URL(s.url!), { requestInit: { headers: s.headers ?? {} } })`; `mcp.ts:132` hanya memeriksa `!s.url` (tanpa cek skema), sedangkan header MCP umumnya berisi `Authorization`.
  - `notify.ts:38`: `if (u.protocol !== "https:" && u.protocol !== "http:") return "..."` — `http://` diterima; topik ntfy adalah satu-satunya kredensial (`notify.ts:42`).
  - `dns.ts:43`: `if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return "DoH URL must use http(s)"` — host menerima DoH cleartext (UI membatasi https, lihat `lib/ui/network_screen.dart:32`, jadi pembatasan hanya di UI).
  - `skills.ts:150,157`: spec `^https?://` diterima lalu `fetch(url)`.
  - `network_security_config.xml:6-9`: `<base-config cleartextTrafficPermitted="false" />` hanya untuk stack Android/WebView; soket Node tidak melewati kebijakan ini (perlu verifikasi runtime pada build final).
- **Dampak**: Token MCP (`Authorization`), topik ntfy, dan URL DoH dapat dikirim tanpa enkripsi; penyadap jaringan dapat mencuri token, menyuntik notifikasi, atau memalsukan jawaban DNS. Ini bertentangan dengan klaim HTTPS aplikasi.
- **Perbaikan**: Tolak `http:` di host untuk MCP/http transport, ntfy, DoH, dan instalasi skill (kecuali `127.0.0.1`/`localhost` bila memang didukung). Tambahkan validasi di `updateSettings`/`upsert` MCP, bukan hanya di UI.
- **Confidence**: Tinggi untuk penerimaan http; Menengah untuk pernyataan bahwa NSC tidak berlaku pada Node (perlu uji di perangkat).

---

## NET-05

- **Severity**: Medium
- **Lokasi**: `agent/src/integrations.ts:1137-1140`, `:1146-1150`, `:1669-1672`; bandingkan `lib/agent/remote_profile.dart:297-300`
- **Masalah**: Host SSH yang ditambahkan pengguna memakai `StrictHostKeyChecking accept-new` (TOFU) dan tidak pernah menampilkan/menyimpan fingerprint untuk dikonfirmasi, sehingga koneksi pertama (termasuk `ssh_test` dan deploy `rsync`/`scp`) rentan MITM. Mode server utama justru sudah benar (`StrictHostKeyChecking yes` dengan host key yang dipin dari setup code).
- **Bukti**:
  - `integrations.ts:1139`: `... UserKnownHostsFile ${join(this.home, ".ssh", "known_hosts")}\n  StrictHostKeyChecking accept-new\n`
  - `integrations.ts:1148`: `ssh ... h.name, "echo connected: ..."` — memakai config yang sama.
  - `integrations.ts:1671-1672`: deploy `ssh -F config -o BatchMode=yes h.name "mkdir -p ..."` lalu rsync/scp ke target yang sama.
  - `remote_profile.dart:299`: `'  StrictHostKeyChecking yes'` + `knownHostsLine()` (`:315`) menulis host key dari setup code — pola yang tidak dipakai untuk host manual.
- **Dampak**: Penyerang di jaringan (Wi-Fi publik, ARP/DNS spoofing) dapat menyamar sebagai server pada koneksi pertama, menerima kredensial/berkas proyek yang di-deploy, dan menjalankan sesi palsu. Karena `accept-new` hanya menolak perubahan setelahnya, korban baru melihat kegagalan di koneksi berikutnya.
- **Perbaikan**: Saat menyimpan host, ambil fingerprint (`ssh-keyscan`/`ssh -o BatchMode ... true` dengan output host key), tampilkan, dan pin ke `known_hosts` dengan `StrictHostKeyChecking yes`. Sediakan alur eksplisit "percayai kunci ini" dan peringatan bila berubah.
- **Confidence**: Tinggi.

---

## NET-06

- **Severity**: Medium
- **Lokasi**: `agent/src/integrations.ts:1102-1110`, `:1137-1143`; UI `lib/ui/accounts_screen.dart:949-963`
- **Masalah**: `host` dan `user` hanya di-`trim()` lalu diinterpolasi mentah ke `~/.ssh/config`. Karakter newline/CR di salah satu field menjadi direktif ssh tambahan di blok `Host` yang sama (mis. `ProxyCommand`), sehingga konfigurasi dapat disuntik dan perintah lokal dieksekusi saat `ssh` dijalankan.
- **Bukti**:
  - `integrations.ts:1107-1109`: `host: host.host.trim(), ... user: host.user.trim()` — tanpa regex/validasi karakter.
  - `integrations.ts:1139`: `` `Host ${h.name}\n  HostName ${h.host}\n  User ${h.user}\n  Port ${h.port}\n ...` `` — `name` disanitasi (`sanitizeAlias`, `:1797`), `host`/`user` tidak.
  - UI tidak memvalidasi: `accounts_screen.dart:955-963` langsung mengirim `'host': host.text, 'user': user.text`.
- **Dampak**: Nilai yang ditempel dari sumber tidak tepercaya (atau backup yang dipulihkan) dapat menambahkan `ProxyCommand /bin/sh -c '...'` ke config; `ssh_test`/deploy berikutnya mengeksekusi perintah itu di perangkat/server, dan/atau mengalihkan trafik SSH ke penyerang.
- **Perbaikan**: Validasi ketat: hostname/IP `^[A-Za-z0-9][A-Za-z0-9.:_-]*$`, user `^[a-z_][a-z0-9_-]{0,31}$`, port 1–65535; tolak whitespace/CR/LF. Tulis config dengan escaping dan uji unit untuk injeksi newline.
- **Confidence**: Tinggi untuk injeksi; jalur eksploitasi memerlukan input pengguna/backup yang tidak tepercaya.

---

## NET-07

- **Severity**: Low
- **Lokasi**: `lib/agent/remote_mode.dart:47-50`, `:56-63`; `lib/agent/port_forward.dart:20-35`; `lib/agent/remote_profile.dart:339-348`
- **Masalah**: Forward SSH untuk dev server tidak memakai token, berbeda dengan server preview. Siapa pun di HP (aplikasi lain, atau halaman WebView) dapat menghubungi `127.0.0.1:<port lokal>` selama forward terbuka dan mencapai dev server di server tanpa autentikasi.
- **Bukti**:
  - `remote_mode.dart:50`: `return 'http://127.0.0.1:${await f.open(port)}/';` — tanpa token/authorization.
  - `remote_mode.dart:63`: preview justru menyertakan token: `'http://127.0.0.1:$local/${served['token']}/$rel'`.
  - `remote_profile.dart:347`: `'127.0.0.1:$localPort:127.0.0.1:$remotePort'` — bind loopback HP (baik), tetapi loopback dipakai bersama semua aplikasi.
  - `port_forward.dart:20-35`: forward di-cache per port dan hidup selama aplikasi berjalan.
- **Dampak**: Aplikasi nakal di HP (tanpa izin jaringan khusus) dapat memindai port loopback, membaca/mengubah isi dev server (sering tanpa auth, mis. dashboard admin lokal, data proyek), dan berinteraksi dengan state pengembangan pengguna.
- **Perbaikan**: Tambahkan token acak per forward (mis. proxy lokal kecil seperti preview) atau hentikan forward segera setelah WebView ditutup; jangan biarkan forward idle hidup lama.
- **Confidence**: Tinggi untuk ketiadaan token; dampak bergantung pada dev server yang dijalankan.

---

## NET-08

- **Severity**: Low
- **Lokasi**: `agent/src/preview.ts:7-11`, `:193-200`; `lib/agent/preview_screen.dart:73-85`; `lib/agent/remote_mode.dart:63`
- **Masalah**: Klaim bahwa token preview "tidak pernah meninggalkan tautan host–app" tidak benar: token ada di path URL yang dimuat WebView, dan halaman proyek berjalan dengan JavaScript tanpa batas serta tanpa CSP. Skrip di halaman dapat membaca `location.href` dan mengirimkannya ke host eksternal.
- **Bukti**:
  - `preview.ts:9-11`: `each server also has a random token as the first part of every URL: ... and the token never leaves the host-to-app link.`
  - `preview.ts:193-200`: header respons hanya `content-type`, `content-length`, `cache-control`, `x-content-type-options`, `referrer-policy` — tidak ada `Content-Security-Policy`/sandbox.
  - `preview_screen.dart:73-75`: `WebViewController() ..setJavaScriptMode(JavaScriptMode.unrestricted)`.
  - `remote_mode.dart:63`: token disisipkan ke URL yang dimuat.
- **Dampak**: Jika halaman proyek berisi skrip pihak ketiga (template/clone repo) atau ditulis agent dari sumber tidak tepercaya, token preview dapat dieksfiltrasi. Karena server hanya listen loopback, eksploitasi lanjutan butuh vektor lain (mis. SSRF NET-01 atau akses lokal), tetapi token sendiri sudah bocor dan kontrol "404 tanpa token" jadi tidak berarti.
- **Perbaikan**: Kirim token lewat header/cookie ber-`SameSite=Strict` (bukan path yang terbaca skrip), tambahkan CSP ketat, atau sandbox iframe tanpa akses jaringan; perbarui komentar agar tidak menjanjikan hal yang tidak dapat dijamin.
- **Confidence**: Tinggi.

---

## NET-09

- **Severity**: Low
- **Lokasi**: `agent/src/web.ts:1012-1021`, `:1055-1059`, `:122-139`
- **Masalah**: Jalur `web_fetch` lewat Search1API (`s1Crawl`) dipakai **sebelum** `webFetch`, sehingga `assertPublicUrl` tidak pernah dijalankan untuk URL tersebut; `web_screenshot` juga mengirim URL apa pun tanpa pemeriksaan. URL privat/internal dan URL yang memuat token dikirim ke pihak ketiga.
- **Bukti**:
  - `web.ts:1012-1015`: `if (k.s1Crawl && k.s1.length) { ... page = { ...(await s1Crawl(url, k.s1, signal)), status: 200 }; }`
  - `web.ts:1021`: `page ??= await webFetch(params.url, signal);` — guard hanya ada di cabang fallback.
  - `web.ts:1057-1058`: `const url = /^https?:\/\//i.test(params.url) ? params.url : ...; const shot = await s1Screenshot(url, ...)` — tanpa `assertPublicUrl`.
  - `web.ts:128`: `s1Request("/screenshot", key, { url, ... })`.
- **Dampak**: (a) target internal/privat (termasuk `http://127.0.0.1:<port>/<token>/...`) dan token di query/path dikirim ke Search1API; (b) fitur screenshot menjadi SSRF buta dari jaringan Search1API; (c) batas "hanya alamat publik" pada `web_fetch` dapat dilewati dari sudut pandang data yang dikirim.
- **Perbaikan**: Jalankan `assertPublicUrl` sebelum memanggil `s1Crawl`/`s1Screenshot`; larang URL dengan userinfo/port non-standar bila tidak perlu; beri tahu pengguna bahwa URL dikirim ke pihak ketiga.
- **Confidence**: Tinggi.

---

## NET-10

- **Severity**: Low
- **Lokasi**: `agent/src/providers.ts:522-532`
- **Masalah**: Bila respons Images API berisi `data[0].url`, host langsung mem-`fetch` URL tersebut tanpa pemeriksaan alamat publik dan tanpa batas ukuran, lalu menyimpan seluruh isi sebagai base64.
- **Bukti**:
  - `providers.ts:525-529`: `if (typeof item?.url === "string" && /^https:\/\//.test(item.url)) { ... const pic = await fetch(item.url, {...}); ... return Buffer.from(await pic.arrayBuffer()).toString("base64"); }`
  - Pembatasan hanya skema `https:`, bukan host/alamat; `arrayBuffer()` tidak dibatasi ukuran.
- **Dampak**: Router (atau pihak yang menguasai respons API) dapat mengarahkan host ke layanan HTTPS internal (`https://127.0.0.1:8443/...`, metadata via TLS, panel admin) dan membaca status/isi; gambar sangat besar dapat menghabiskan memori host. Data tidak dikirim balik, jadi dampak utama adalah probe internal/DoS.
- **Perbaikan**: Gunakan `assertPublicUrl` + pin IP seperti `webFetch`; batasi ukuran unduhan (streaming + cap byte) dan validasi magic bytes sebelum disimpan.
- **Confidence**: Tinggi.

---

## NET-11

- **Severity**: Low
- **Lokasi**: `agent/src/router.ts:456`; `agent/src/providers.ts:400`, `:500`; `agent/src/cloudflare.ts:61`; `agent/src/skills.ts:162`
- **Masalah**: Body respons API dibaca tanpa batas (`res.text()`, `res.json()`) sebelum dipotong untuk pesan error. Host adalah satu proses Node dengan heap terbatas yang melayani semua chat/subagent; satu respons raksasa dapat mematikan seluruh host (OOM).
- **Bukti**:
  - `router.ts:456`: `const text = await res.text();` (pemotongan hanya untuk pesan error di `:464`).
  - `providers.ts:400`: `const body = await res.text();` lalu `:406` `body.slice(0,200)`.
  - `cloudflare.ts:61`: `const body = (await res.json().catch(() => null)) as any;`
  - `skills.ts:162`: `const body = await res.text();`
- **Dampak**: Router/endpoint yang disusupi atau salah konfigurasi dapat mengirim respons sangat besar (atau body lambat) dan mematikan host; semua sesi, approval, dan job berhenti. Ini juga memperbesar dampak DoS pada `web_fetch` (yang sudah dibatasi 5 MB di `web.ts:690`).
- **Perbaikan**: Baca body dengan streaming dan batas byte (mis. 2–5 MB untuk JSON API), pakai `content-length` sebagai pre-check, dan hentikan koneksi saat melewati batas.
- **Confidence**: Tinggi.

---

## NET-12

- **Severity**: Low
- **Lokasi**: `server/box/box:18-20`, `:99-102`
- **Masalah**: Container "box" tempat semua perintah agent dijalankan memakai `--network=host`. Isolasi jaringan yang dijanjikan ("tanpa kekuasaan atas server") tidak berlaku: container dapat menghubungi semua layanan loopback server dan mengikat port publik.
- **Bukti**:
  - `server/box/box:18-20`: `The container shares the server's network (--network=host) so a dev server started in it is reachable on localhost:<port> ... That also means it can reach everything the server can: use this on a machine that runs nothing else you care about.`
  - `server/box/box:99`: `podman run -d --name "$NAME" --hostname "$NAME" --init --network=host \`
- **Dampak**: Dev server yang dijalankan dengan `--host 0.0.0.0` langsung terbuka ke internet; perintah agent (termasuk instruksi dari halaman web yang dibacanya) dapat menjangkau DB/Redis/panel admin di loopback server, melewati pembatasan `web_fetch` karena memakai `curl`/socket langsung. Ini tradeoff yang didokumentasikan, tetapi bertentangan dengan klaim isolasi.
- **Perbaikan**: Gunakan jaringan pasta/slirp dengan pemetaan port eksplisit hanya untuk port dev server yang di-preview, atau firewall egress/ingress untuk container; perbarui dokumentasi agar jelas bahwa isolasi jaringan tidak ada.
- **Confidence**: Tinggi (kode & dokumentasi).

---

## NET-13

- **Severity**: Low
- **Lokasi**: `agent/src/web.ts:641`, `:678-682`
- **Masalah**: `web_fetch` mengizinkan `http:` untuk host publik. Isi halaman (dokumentasi, langkah instalasi) yang diterima model dapat dimodifikasi penyadap jaringan; tidak ada upgrade paksa ke HTTPS.
- **Bukti**:
  - `web.ts:641`: `if (url.protocol !== "http:" && url.protocol !== "https:") throw ...` — `http:` diterima.
  - `web.ts:678-682`: `doFetch(target.href, { headers: ..., redirect: "manual", signal: ... })` — tanpa skema minimum https.
- **Dampak**: Pada jaringan yang tidak tepercaya, penyerang dapat menyuntik konten yang lalu dipercaya agent (mis. perintah instalasi berbahaya). Ini bukan kebocoran kunci, tetapi integritas data yang masuk ke konteks model.
- **Perbaikan**: Default tolak `http:` (izinkan hanya dengan konfirmasi eksplisit/pengaturan), atau coba `https:` lebih dulu dan hanya fallback ke http dengan peringatan.
- **Confidence**: Tinggi.

---

## NET-14

- **Severity**: Low
- **Lokasi**: `agent/src/web.ts:508-547`, khusus `:530-534`
- **Masalah**: Query pencarian (yang berasal dari isi chat/error/path proyek) dikirim berurutan ke banyak pihak ketiga berbeda: router (OpenAI/Anthropic search), Search1API, TinyFish, Brave, Tavily, lalu DuckDuckGo/DuckDuckGo Lite/Brave HTML tanpa kunci. Tidak ada pemberitahuan/data-minimization sebelum fan-out.
- **Bukti**:
  - `web.ts:517-529`: backend ber-kunci didaftarkan (`openai-responses`, `anthropic-messages`, `search1api`, `tinyfish`, `brave`, `tavily`).
  - `web.ts:530-534`: `attempts.push(["duckduckgo", ...], ["duckduckgo-lite", ...], ["brave", ...])` — selalu ditambahkan.
  - `web.ts:536-542`: setiap kegagalan lanjut ke backend berikutnya dengan query yang sama.
- **Dampak**: Kebocoran bertahap isi chat/error ke 3–8 penyedia berbeda (dan scraping HTML DuckDuckGo/Brave), termasuk saat pengguna hanya mengaktifkan satu penyedia. Sulit bagi pengguna untuk mengetahui ke mana datanya pergi.
- **Perbaikan**: Hentikan rantai pada penyedia pertama yang dikonfigurasi pengguna (opt-in per backend), atau tampilkan daftar tujuan sebelum pencarian pertama; jangan fan-out otomatis ke scraper tanpa persetujuan.
- **Confidence**: Tinggi.

---

## Diperiksa dan tidak ditemukan masalah (ringkas)

- **Preview server**: bind `127.0.0.1` (`preview.ts:113`), token 24 hex, fencing `realpath` + `isInside`, tolak dotfiles/`..`/backslash/NUL, hanya GET/HEAD, `x-content-type-options: nosniff`, `referrer-policy: no-referrer`, idle shutdown — baik (kecuali catatan NET-08).
- **Unix socket host**: direktori `0700`, socket `0600`, pembuatan dengan umask `0177`, tolak path non-socket, deteksi listener lama, `chmod 0600` setelah listen (`transport.ts:481-532`). Tidak ada endpoint TCP lokal lain di host.
- **Redirect web_fetch**: `redirect: "manual"` + revalidasi tiap hop + batas 10 hop (`web.ts:675-688`) — sesuai.
- **Timeout/retry/backoff**: `webFetch` 60 s total + body 5 MB; Search1API/router/TinyFish 45–60 s; router 30 s + backoff 429 60 s (`router.ts:453-455`); image 180 s tanpa retry (`providers.ts:466,485`); reconnect 1/2/4/8/16/30 s (`agent_client.dart:40`).
- **Orang tetap terikat**: `ROUTER_ORIGIN`/`GRIPHUB_BASE_URL` hard-coded https, provider lain dibuang dan baseUrl dipaksa (`providers.ts:139-142,183-185`); key hanya lewat `Bearer`/`x-api-key` ke origin tetap; `models.json` memakai referensi env, bukan key plaintext (`providers.ts:248`).
- **DoH bawaan**: endpoint berupa IP literal (`1.1.1.1`, `8.8.8.8`) sehingga tidak ada rekursi resolusi; fallback ke DNS sistem bila resolver gagal (`dns.ts:13-17,106-116`).
- **Error/log**: pesan error memotong body (200–300 char) dan tidak menggemakan header/Authorization; key tidak ditemukan di `log()`/stderr; `publicSettings()` memasking key (4 karakter terakhir); `secure.ts` menolak menulis plaintext.
- **Update**: API GitHub lewat HTTPS (`updater.dart:168`), HTTP status 403/429/404 ditangani, `HttpClient` tanpa `badCertificateCallback`.
- **SSH mode server**: host key dipin dari setup code + `StrictHostKeyChecking yes` + `HostKeyAlgorithms` (`remote_profile.dart:286-300`); port forward hanya `127.0.0.1` dan `permitopen="127.0.0.1:*"` (`bootstrap.sh:47`); `permitlisten` dikunci.
- **Bootstrap Node**: unduhan https + verifikasi `SHASUMS256.txt` (`bootstrap.sh:213-221`).
