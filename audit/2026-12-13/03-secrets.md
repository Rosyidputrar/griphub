# 03 — Secrets & Konfigurasi (READ-ONLY)

Repo: `/tmp/opencode/griphub-audit` — HEAD `9f6c700a33420721e7a788176d6f375ed54892de` (`Release v1.0.137`), refs: `main`/`origin/main`.
Tidak ada perubahan yang dilakukan terhadap repo.

**Ringkasan:** tidak ditemukan API key/token/client secret aktif yang di-hardcode di kode, aset, fixture, dokumentasi, workflow, atau riwayat git. Pola token yang cocok hanya nilai dummy di test dan regex pendeteksi secret. Temuan di bawah adalah risiko nyata/ambigu pada penyimpanan kredensial turunan, penanganan secret CI, dan konfigurasi build — bukan kebocoran kunci yang sudah ter-commit.

---

## SECR-01 — Release signing key dapat diakses job `pull_request` dari branch repo sendiri

- **Severity:** Medium
- **Lokasi:** `.github/workflows/release.yml:37-53`, `.github/workflows/release.yml:175-198`
- **Masalah:** Workflow release berjalan untuk `pull_request` ke `main` dan mendekripsi keystore release bila `KEYSTORE_BASE64` tersedia. GitHub tidak memberikan secrets ke PR dari fork, tetapi PR dari branch di repo yang sama (kolaborator) tetap mendapat repository secrets. Kode PR (Gradle/Flutter/script repo) lalu dieksekusi setelah `android/key.properties` berisi store password dan key password.
- **Bukti (redaksi):** trigger `pull_request:` di baris 46-52; langkah `Signing key` di baris 175-198 memakai `secrets.KEYSTORE_BASE64`, `secrets.KEYSTORE_PASSWORD`, `secrets.KEY_ALIAS`, `secrets.KEY_PASSWORD`, lalu menulis `storePassword=****`/`keyPassword=****` ke `android/key.properties`. Guard baris 183 hanya melewati signing bila `KEYSTORE_BASE64` kosong.
- **Dampak:** Kolaborator/akun yang compromised dapat membuka PR (tanpa merge) yang memodifikasi build script untuk mengeksfiltrasi keystore release. Kunci signing yang bocor memungkinkan APK berbahaya ditandatangani sehingga dapat dipasang sebagai update di atas APK resmi.
- **Perbaikan:** Pisahkan workflow PR (tanpa secrets signing, selalu debug key) dari workflow rilis `push` ke `main`; atau pindahkan signing ke job dengan protected environment/required reviewers dan jangan pernah mengekspos ke event `pull_request`. Pertimbangkan `pull_request_target` hanya untuk job tanpa checkout kode PR, atau hapus trigger PR dari workflow signing.
- **Confidence:** High (perilaku workflow jelas; eksploitasi bergantung pada akses tulis ke repo).

---

## SECR-02 — Kunci recovery backup server disimpan plaintext, berdampingan dengan snapshot terenkripsi

- **Severity:** High (jika backup otomatis server diaktifkan)
- **Lokasi:** `lib/agent/remote_profile.dart:147-154`, `lib/agent/remote_profile.dart:679-696`, `lib/agent/remote_mode.dart:258-259`, `lib/agent/remote_mode.dart:297-300`
- **Masalah:** Kunci 32 byte yang dipakai server untuk mengenkripsi backup (`backupKey`) disimpan sebagai field JSON biasa di `~/.griphub/remote.json` (`writeAsStringSync(jsonEncode(...))`, tanpa wrapper Keystore/AES). Di sisi lain, snapshot backup server yang berisi secrets (API key, token, konfigurasi MCP) diunduh ke `~/.griphub/server-backups` pada sandbox app yang sama.
- **Bukti (redaksi):** `RemoteProfile.toJson()` menulis `"backupKey": "****"` (64 hex) dan `RemoteProfileStore.save()` menulisnya ke file biasa; `remote_mode.dart:297-300` menyimpan key saat auto-backup dinyalakan; `remote_mode.dart:258-259` menyebut folder backup server "private to the app; they hold API keys". `server/README.md:136-146` menyatakan backup berisi rahasia tersimpan (API key, token, MCP) dan kunci disimpan di HP bersama profil server. Ini bertentangan dengan `README.md:32-33` dan `docs/privacy.html:49` yang menyatakan kredensial dienkripsi AES-256-GCM dengan kunci Android Keystore.
- **Dampak:** Siapa pun yang menyalin data aplikasi (root, image forensik, backup filesystem) mendapat kunci plaintext dan snapshot terenkripsi di pohon folder yang sama, lalu dapat mendekripsi seluruh API key/token/MCP server. Ini melewati perlindungan Keystore yang seharusnya membuat salinan file app saja tidak cukup.
- **Perbaikan:** Simpan `backupKey` di store terenkripsi (`agent/src/secure.ts`/Keystore-wrapped), bukan `remote.json`; atau jangan persist sama sekali dan minta recovery code saat restore. Pastikan snapshot server dan kuncinya tidak berada dalam satu direktori yang dapat diekspor. Perbarui klaim privasi bila trade-off ini dipertahankan.
- **Confidence:** High (alur baca/tulis terlihat langsung; dampak penuh memerlukan salinan data app + snapshot).

---

## SECR-03 — Token GitHub disalin ke `~/.gitconfig` sebagai Basic auth base64 di luar store terenkripsi

- **Severity:** Medium
- **Lokasi:** `agent/src/integrations.ts:968-972`
- **Masalah:** Setiap kali login GitHub, token disimpan ke git config global sebagai header `http.https://github.com/.extraheader` dengan nilai `Authorization: Basic <base64("x-access-token:<token>")>`. Base64 bukan enkripsi; ini salinan kredensial plaintext-equivalent di `$HOME/.gitconfig`, terpisah dari `integrations.json` yang dienkripsi AES-GCM.
- **Bukti (redaksi):** `const basic = Buffer.from(\`x-access-token:${gh.token}\`).toString("base64")` lalu `git config --global --add ... "Authorization: Basic <redacted>"`. `README.md:32-33`/`docs/privacy.html:49` mengklaim token GitHub terenkripsi dengan kunci Keystore.
- **Dampak:** Ekstraksi data app (root/forensik) memberi token GitHub dengan scope `repo`, `workflow`, `read:org` (lihat `lib/ui/accounts_screen.dart:104-107`), cukup untuk membaca/menulis repo dan mengubah workflow. Ini juga duplikasi rahasia yang tidak ikut terhapus saat logout bila pembersihan gagal.
- **Perbaikan:** Hindari menyimpan header permanen di `.gitconfig`; gunakan credential helper sementara/askpass, atau sisipkan header hanya per-perintah `git -c ...` dari proses yang memegang token di memori. Bila harus persist, bungkus dengan store terenkripsi dan pastikan `githubLogout()` menghapus semua salinan.
- **Confidence:** High.

---

## SECR-04 — SSH private key dibuat tanpa passphrase dan disimpan plaintext, meski dokumentasi menyebut terenkripsi

- **Severity:** Medium
- **Lokasi:** `agent/src/integrations.ts:1093-1097`; `lib/agent/remote_profile.dart:233-243`; `lib/agent/remote_profile.dart:216`
- **Masalah:** Kunci SSH dibuat dengan `ssh-keygen ... -N ""` (tanpa passphrase) dan private key ditulis sebagai file biasa: `~/.ssh/id_ed25519` untuk deploy/server dan `~/.ssh/griphub_vps` untuk server mode. Tidak ada pembungkusan Android Keystore/AES.
- **Bukti (redaksi):** `ssh-keygen -q -t ed25519 -N "" -C griphub -f <home>/.ssh/id_ed25519` dan `ssh-keygen -q -t ed25519 -N "" -C griphub-app -f <home>/.ssh/griphub_vps`. `README.md:32-33` dan `docs/privacy.html:49` menyatakan "SSH keys ... encrypted ... Android Keystore".
- **Dampak:** Salinan data app/server memberi private key yang dapat langsung dipakai untuk SSH ke server atau push/deploy, tanpa passphrase. Klaim privasi menyesatkan pengguna tentang tingkat perlindungan.
- **Perbaikan:** Simpan private key dalam bentuk terenkripsi (Keystore-wrapped/Android Keystore key), atau gunakan passphrase dan minta saat dipakai; bila tidak memungkinkan, koreksi dokumentasi dan batasi scope key di server. Pastikan file mode 0600 dan tidak masuk backup yang dapat diekspor tanpa enkripsi.
- **Confidence:** High.

---

## SECR-05 — Semua token integrasi dan API key provider diwariskan ke setiap MCP server stdio

- **Severity:** Medium
- **Lokasi:** `agent/src/integrations.ts:570-588`; `agent/src/providers.ts:172-174`; `agent/src/mcp.ts:88-94`
- **Masalah:** `Integrations.exportEnv()` menaruh `GITHUB_TOKEN`, `GH_TOKEN`, `VERCEL_TOKEN`, `CLOUDFLARE_API_TOKEN`, dan `CLOUDFLARE_ACCOUNT_ID` ke `process.env`. `CustomProviders.applyEnv()` juga menaruh API key GripHub pada `GRIPHUB_PROVIDER_KEY_GRIPHUB`. Saat MCP server stdio dijalankan, `mcp.ts` meneruskan seluruh `process.env` ke child (`env: { ...(process.env as any), ...s.env }`).
- **Bukti (redaksi):** tiga lokasi di atas; tidak ada allowlist/scrub untuk MCP. Nilai token tidak ditulis di laporan ini.
- **Dampak:** MCP server pihak ketiga (atau command yang dikonfigurasi) dapat membaca seluruh token integrasi dan API key berbayar tanpa izin eksplisit, lalu mengeksfiltrasinya. Ini memperluas trust boundary jauh melampaui shell agent yang memang membutuhkan token.
- **Perbaikan:** Jangan wariskan `process.env` mentah ke MCP; berikan allowlist env dasar (PATH, HOME, LANG, dsb.) plus hanya variabel yang secara eksplisit diminta server. Scrub `GITHUB_TOKEN`/`VERCEL_TOKEN`/`CLOUDFLARE_*`/`GRIPHUB_PROVIDER_KEY_*` sebelum spawn, atau jalankan MCP dengan kredensial terpisah/least privilege.
- **Confidence:** High (perilaku kode jelas; eksploitasi memerlukan MCP server yang dapat membaca env).

---

## SECR-06 — Release build lokal diam-diam memakai debug signing key bila `key.properties` tidak ada

- **Severity:** Low
- **Lokasi:** `android/app/build.gradle.kts:9-14`, `android/app/build.gradle.kts:61-75`; `README.md:95-96`
- **Masalah:** Blok `signingConfigs` hanya dibuat jika `key.properties` tidak kosong, lalu `buildTypes.release.signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")`. Jadi `flutter build apk --release` tanpa `android/key.properties` tetap menghasilkan APK yang ditandatangani debug key, bukan gagal.
- **Bukti (redaksi):** komentar baris 9-10 menyatakan fallback ke debug key; baris 74 memakai `?: signingConfigs.getByName("debug")`. README hanya menjamin CI gagal tanpa secrets, bukan build lokal.
- **Dampak:** APK "release" yang debug-signed dapat tersebar (mis. dari fork PR atau build lokal) dan tidak dapat di-update dengan APK release resmi; debug key juga tidak layak untuk distribusi. Ini adalah default berbahaya pada konfigurasi signing.
- **Perbaikan:** Fail closed untuk `release` bila `key.properties` tidak ada, kecuali flag eksplisit seperti `-PallowDebugSigning=true`; pisahkan task/flavor debug. Tambahkan pengecekan di CI bahwa APK release ditandatangani dengan sertifikat release yang diharapkan.
- **Confidence:** High.

---

## SECR-07 — `.gitignore`/`.gitattributes` belum menutup beberapa format kredensial umum

- **Severity:** Low
- **Lokasi:** `.gitignore:63-66`; `.gitattributes:1-6`
- **Masalah:** Klaim README bahwa `key.properties`/`*.jks` di-ignore benar (root `.gitignore` dan `android/.gitignore`), tetapi `.env`, `.env.*`, `*.pem`, `*.p12`, `*.pfx`, `*.key`, `google-services.json`, dan `GoogleService-Info.plist` tidak di-ignore. `.gitattributes` juga tidak menandai `*.jks`/`*.keystore`/`*.p12` sebagai binary.
- **Bukti (redaksi):** `git check-ignore` menyatakan `.env`, `.env.local`, `foo.pem`, `foo.p12`, `google-services.json`, `ios/Runner/GoogleService-Info.plist` = NOT_IGNORED; hanya `android/key.properties`, `*.jks`, `*.keystore`, `android/local.properties` yang ignored. `.gitattributes` hanya menandai png/jpg/ttf/jar binary.
- **Dampak:** Belum ada file seperti itu di repo/riwayat, tetapi `git add -A`/commit tidak sengaja dapat memasukkan environment file, private key, atau file konfigurasi Google berisi API key. Jika file keystore force-added, normalisasi line ending dapat merusaknya.
- **Perbaikan:** Tambahkan pola `.env`, `.env.*` (kecuali `.env.example`), `*.pem`, `*.p12`, `*.pfx`, `*.key`, `*.p8`, `google-services.json`, `GoogleService-Info.plist`, `id_rsa`, `id_ed25519`; tambahkan `*.jks binary`, `*.keystore binary`, `*.p12 binary`. Verifikasi dengan `git check-ignore`.
- **Confidence:** High.

---

## Cakupan pemeriksaan

- **Riwayat git:** seluruh 237 commit yang reachable dari `--all` (`main`, `origin/main`), termasuk file yang pernah ditambah/dihapus (`git log --all --name-only`, `--diff-filter=A/D`). Tidak ada blob `.env`, `key.properties`, `*.jks`, `*.keystore`, `*.pem`, `*.p12`, `google-services.json`, `GoogleService-Info.plist`, `id_rsa`, atau private key.
- **Pola secret:** `AIza`, `sk-`, `ghp_`, `github_pat_`, `AKIA`, `xox[baprs]-`, JWT (`eyJ...`), `BEGIN ... PRIVATE KEY`, `sk_live_`, `gho_/ghu_/ghs_/ghr_` di seluruh revisi. Hanya cocok pada nilai dummy `agent/test/memory.test.mjs` dan pola regex pendeteksi di `agent/src/memory.ts` / `lib/ui/accounts_screen.dart`; nilai lengkap tidak ditulis.
- **Area:** `lib/`, `agent/src/`, `agent/test/`, `server/`, `store/`, `fastlane/`, `docs/`, `assets/`, `android/`, `.github/workflows/`, `README.md`, `CHANGELOG.md`, `server_agent.md`; metadata PNG/strings di `store/` dan `assets/` tidak memuat token.
- **Konfigurasi:** `.gitignore`/`.gitattributes` per-file via `git check-ignore`; `android/app/build.gradle.kts`, `android/gradle.properties`, `local.properties`; workflow permissions (top-level `contents: read`, `finalize` `contents: write`), pinning action, dan pemisahan job.
- **Workflow:** `release.yml` (trigger, signing, publish, cleanup), `test.yml`; secrets hanya direferensikan sebagai `${{ secrets.* }}`, tidak ada nilai literal.

**Kesimpulan:** tidak ada kredensial live yang ter-commit. Prioritas perbaikan: SECR-02 (kunci backup server plaintext), SECR-01 (signing secrets pada PR), lalu SECR-03/04/05.
