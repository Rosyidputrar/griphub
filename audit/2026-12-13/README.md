# Audit GripHub — 13 Desember 2026

- **Repo:** `rosyidputrar/griphub` (fork publik dari `seseegy/griphub`)
- **Commit yang diaudit:** `9f6c700` — *Release v1.0.137* (8 November 2026)
- **Mode:** READ-ONLY terhadap kode aplikasi. Branch ini hanya menambahkan dokumentasi audit.
- **Metode:** 15 audit paralel (10 teknis + UI/layout + animasi/motion + 3 fungsional), lalu 15 subagent verifikator independen.
- **Verifikasi:** **159 VALID · 26 PARTIAL · 6 INVALID · 0 TIDAK_TERVERIFIKASI** dari 191 temuan. Lihat [verifikasi/RINGKASAN.md](verifikasi/RINGKASAN.md).

## Skor kesehatan repo: 57/100 (setelah verifikasi)

Alasan singkat: fondasi CI/test, kriptografi, dan manifest Android cukup baik, tetapi masih ada 15 temuan High pada batas izin agent, perlindungan kredensial, supply chain, dan rilis. Dari 132 fitur yang dilacak, 94 berfungsi, 31 sebagian, 5 tidak berfungsi, 2 perlu verifikasi runtime.

| Aspek | Nilai |
|---|---:|
| Keamanan aplikasi/agent | 38 |
| Supply chain | 45 |
| Android & update | 62 |
| Fungsi fitur | 68 |
| Reliabilitas | 58 |
| Performa | 58 |
| UI/UX & motion | 68 |
| Testing/CI | 75 |
| Dokumentasi | 55 |

## Ringkasan temuan

- **15 High, 0 Critical, ~50 Medium/Low/Info setelah koreksi verifikasi.**

Tiga klaster risiko utama:

1. **Batas izin agent bocor.** Background run di HP tanpa Guard, deteksi "risky" berbasis regex, `deny_risky` tidak mencakup bash/MCP, dan `~/.pi/agent` bisa di-poison.
2. **Perlindungan kredensial.** Master key store masih ada di environment host (`/proc/<pid>/environ`), recovery key backup plaintext, token GitHub di `.gitconfig`, SSH key tanpa passphrase.
3. **Supply chain & update.** Binary Termux tanpa checksum, `pi-coding-agent 1.3.0` dengan advisory critical, signing key terekspos ke PR, digest APK opsional.

## Matriks fungsional

| Area | Fitur | Berfungsi | Sebagian | Tidak berfungsi | Perlu verifikasi |
|---|---:|---:|---:|---:|---:|
| Chat & agent | 33 | 25 | 6 | 1 | 1 |
| Proyek & workflow | 43 | 25 | 14 | 3 | 1 |
| App-level | 56 | 44 | 11 | 1 | 0 |
| **Total** | **132** | **94** | **31** | **5** | **2** |

**Fitur yang tidak berfungsi:**

- Batas ukuran lampiran tidak divalidasi; gambar >8 MB diam-diam dikirim sebagai path.
- Actions watch: `watchCi`/`ci_watch` ada di client/host, tanpa entry point UI.
- "Buka preview di browser" tidak ada; AppBar preview hanya punya Reload.
- Custom provider OpenAI-compatible diklaim README, tetapi build hanya GripHub.
- Ganti folder chat berjalan: tidak ada perintah/UI untuk mengganti `cwd` chat yang sudah ada.

## Temuan High

| ID | Temuan | Lokasi utama |
|---|---|---|
| ARS-03 | `AgentController` god object | `lib/agent/agent_controller.dart:33` |
| AGT-02 | Background/schedule di HP berjalan tanpa Guard dan checkpoint | `agent/src/host.ts:1737` |
| AGT-01 | Token di `process.env` + egress `web_fetch`/`curl` tanpa approval | `agent/src/integrations.ts:570`, `guard.ts:55` |
| AGT-03 | Deteksi "risky" regex mudah dilangkahi | `agent/src/guard.ts:62-74` |
| AGT-05 | Poisoning persisten `~/.pi/agent` lewat bash | `agent/src/host.ts:1769-1773` |
| SEC-01 | Master key store masih terbaca di `/proc/<pid>/environ` | `agent/src/secure.ts:22-26` |
| NET-01 | SSRF `web_fetch`: cek DNS dan koneksi tidak di-pin | `agent/src/web.ts:650-678` |
| DEP-01 | Binary runtime Termux diunduh tanpa checksum/signature | `tool/bundle_runtime.py:100-106` |
| DEP-03 | `pi-coding-agent 1.3.0`: 3 critical / 4 high advisory | `agent/package-lock.json:447` |
| SECR-01 | Release signing key dapat diakses job `pull_request` | `.github/workflows/release.yml:175-198` |
| PERF-01 | Thumbnail gambar di-decode resolusi penuh (OOM) | `lib/ui/attachment_viewer.dart:263` |
| PERF-03 | Grid 30 gambar men-decode semua gambar penuh | `lib/ui/image_gen_screen.dart:546,564` |
| FUNC-B-01 | File besar dibaca penuh sebelum mode read-only | `lib/ui/editor_screen.dart:161,172` |
| FUNC-B-02 | Simpan file non-UTF-8 merusak data permanen | `lib/ui/editor_screen.dart:173,246` |
| QA-01 | Rilis `--latest` tidak di-gate test | `.github/workflows/release.yml:37-52,230` |

Detail bukti, dampak, dan perbaikan ada di file per area.

## Top 10 perbaikan prioritas

1. Tutup model approval agent (AGT-02/03/05, FUNC-B-04) — sedang.
2. Hentikan warisan secret ke env + kontrol egress (AGT-01/09, SECR-05, SEC-01) — sedang.
3. Amankan penyimpanan kredensial (SECR-02/03/04) — besar.
4. Pin DNS/IP `web_fetch`, tolak http ber-kredensial, trust store terpisah (NET-01/02/04) — kecil.
5. Verifikasi binary Termux, upgrade pi 1.10.0, build pakai lockfile, audit CI (DEP-01/03/10) — sedang.
6. Amankan rilis/update: tanpa signing secret di PR, fail-closed signing, wajib digest, `apksigner verify`, gate test (SECR-01, AND-01/02, QA-01) — kecil.
7. Perbaiki recovery & integritas: restart host, `expectModified`, pertahankan encoding non-UTF-8 (BUG-01/02, FUNC-B-02) — kecil.
8. Perbaiki fitur putus: buka chat setelah clone, poll progress update, custom provider (FUNC-B-03, FUNC-C-01/03) — kecil.
9. Turunkan memori gambar & startup (PERF-01/02/03/06) — sedang.
10. Rapikan UI/motion: menu tinggi dinamis, `Flexible`, kontras ikon, token, reduced motion (UI-01/02/03, MOT-01/02/04) — sedang.

## Quick wins (<1 jam)

- Panggil `_refreshDownload()` di akhir `startDownload()`.
- Panggil `openChat` setelah clone di `repos_screen._open`.
- Wajibkan `sha256` + tolak URL non-https di updater.
- Hapus signing secret dari workflow `pull_request`; tambah `apksigner verify`.
- Tambah `.env`, `*.pem`, `*.p12`, `*.key` ke `.gitignore`.
- Tambah `if (!mounted) return;` di editor/app lock/folder picker/composer.
- Validasi regex `host`/`user` SSH sebelum menulis `~/.ssh/config`.
- Keluarkan `web_screenshot` dari `READ_ONLY`.
- Verifikasi `SHA256` di `bundle_runtime.py`.
- `tr()` pada menu Files.
- `scrollable: true` pada dialog panjang; `TapTarget(48)` untuk tutup tab.
- `filterTouchesWhenObscured="true"` + `uses-feature camera required=false`.

## Area yang tidak diaudit

- Runtime Flutter/Android (SDK tidak terpasang; tidak ada perangkat/emulator): `flutter analyze/test`, golden, profil memori.
- Runtime Node (`node_modules` tidak ada): `npm test`/`tsc` tidak dijalankan; reachability CVE tidak diuji dinamis.
- Perilaku OS: `/proc/<pid>/environ`, SELinux, WebView `file://`, container/proot.
- Artefak rilis: fingerprint APK, ukuran APK, ketersediaan `digest`, `jniLibs`/`agent.zip` (gitignored).
- Server mode: `bootstrap.sh`, podman/box, daemon, SSH chain tidak dieksekusi.
- Kepatuhan lisensi pihak ketiga.
- Platform iOS/macOS/Windows/Linux desktop.
- Efektivitas prompt injection per model; hanya kontrol kode yang dinilai.
- Branch protection GitHub tidak terlihat dari repo.

## Catatan konsolidasi

- Duplikat digabung: `AND-01 = SECR-06 = QA-07`; `AND-02 = NET-03 = QA-02 = FUNC-C-13`; `AGT-06 = SECR-05`; `NET-06 = SEC-07`; `SEC-02 = NET-08`.
- Verifikasi independen: **159 VALID, 26 PARTIAL, 6 INVALID** (MOT-06, BUG-05, FUNC-A-01, FUNC-B-10, FUNC-C-02, FUNC-C-07). High tersisa **15**; ARS-03 naik ke High. Rincian dan koreksi severity ada di [verifikasi/RINGKASAN.md](verifikasi/RINGKASAN.md).
- Tidak ada secret utuh di dokumen ini; nilai sensitif diredaksi.

## Daftar laporan

- [00-recon.md](00-recon.md) — konteks repo, build, entry point.
- [01-arsitektur.md](01-arsitektur.md) — modularitas, dead code, duplikasi.
- [02-keamanan-kode.md](02-keamanan-kode.md) — injection, traversal, WebView, kripto.
- [03-secrets.md](03-secrets.md) — hardcoded secret, riwayat git, penyimpanan kredensial.
- [04-dependensi.md](04-dependensi.md) — CVE, lisensi, pinning, supply chain.
- [05-android-manifest.md](05-android-manifest.md) — permission, exported component, signing, R8.
- [06-jaringan-api.md](06-jaringan-api.md) — TLS, SSRF, timeout, log, update, SSH.
- [07-ai-agent.md](07-ai-agent.md) — prompt injection, tool/approval, MCP, biaya.
- [08-kualitas-bug.md](08-kualitas-bug.md) — null-safety, race, leak, exception.
- [09-performa.md](09-performa.md) — memori gambar, rebuild, startup, I/O, APK.
- [10-testing-ci-ui.md](10-testing-ci-ui.md) — test, CI/CD, aksesibilitas, dokumentasi.
- [11-ui-layout-design.md](11-ui-layout-design.md) — layout, design system, overflow, kontras.
- [12-ui-animasi.md](12-ui-animasi.md) — durasi/curve, reduced motion, lifecycle animasi.
- [13-fungsi-chat-agent.md](13-fungsi-chat-agent.md) — matriks fitur chat & agent.
- [14-fungsi-proyek-workflow.md](14-fungsi-proyek-workflow.md) — matriks fitur proyek, file, git, deploy, server.
- [15-fungsi-app-level.md](15-fungsi-app-level.md) — matriks fitur app-level.
- [verifikasi/RINGKASAN.md](verifikasi/RINGKASAN.md) — verdict 191 temuan, temuan yang dicabut/diturunkan, High final.
- [verifikasi/](verifikasi/) — 15 laporan verifikasi per area.
