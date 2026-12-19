# Ringkasan Verifikasi Independen

- **Tanggal:** 13 Desember 2026
- **Commit kode:** `9f6c700` (branch audit `e62a5a1` hanya menambah dokumen)
- **Metode:** 15 subagent verifikator, satu per laporan audit, READ-ONLY. Setiap ID dinilai ulang terhadap kode asli.
- **Verdict:** **159 VALID · 26 PARTIAL · 6 INVALID · 0 TIDAK_TERVERIFIKASI** dari 191 temuan.

## 1. Temuan yang dicabut (INVALID)

| ID | Alasan |
|---|---|
| **MOT-06** | Route yang sedang reverse sudah menolak pointer; double-pop tidak mungkin. |
| **BUG-05** | `server.once("error", reject)` tetap terpasang setelah resolve; error pertama tidak menjadi uncaught exception. |
| **FUNC-A-01** | `AgentController` dibuat sekali per Flutter engine; cached engine menjaga controller/host tetap hidup, jadi approval lokal tidak hilang saat activity recreate. |
| **FUNC-B-10** | `file_picker 13.1.0` sudah multi-select (`allowMultiple` dihapus; `pickFile()` untuk satu file). |
| **FUNC-C-02** | `image_picker_android` meminta izin CAMERA runtime sendiri saat manifest mendeklarasikannya. |
| **FUNC-C-07** | `system_server` dapat bind AccessibilityService `exported="false"`; bukan penyebab a11y tree kosong. |

## 2. Temuan PARTIAL (26)

Klaim inti benar, tetapi bukti/dampak/severity berlebihan atau sebagian salah:

`ARS-05`, `ARS-10`, `SEC-04`, `SEC-07`, `DEP-08`, `DEP-14`, `DEP-15`, `AND-01`, `AND-02`, `AND-07`, `AND-13`, `NET-12`, `AGT-04`, `BUG-01`, `BUG-14`, `PERF-12`, `QA-10`, `QA-15`, `UI-10`, `UI-12`, `MOT-07`, `FUNC-A-02`, `FUNC-A-09`, `FUNC-B-06`, `FUNC-B-08`, `FUNC-C-09`.

## 3. Perubahan severity

### Naik

| ID | Asli | Koreksi | Alasan |
|---|---|---|---|
| ARS-03 | Medium | **High** | `AgentController` god object terbesar (1.596 baris, ±136 anggota, 10+ tanggung jawab); konsisten dengan ARS-02. |

### Turun High → Medium

| ID | Alasan singkat |
|---|---|
| SECR-02 | Butuh auto-backup server aktif + salinan penuh data app. |
| AGT-04 | Contoh SSH salah (tetap tertangkap regex); mekanisme fence bash/MCP benar. |
| BUG-01 | Retry pasca-start tetap bug, tetapi klaim “reset key tidak berefek” salah; jalur pemicu lebih sempit. |
| BUG-02 | Race editor nyata, tetapi jendela balapan kecil. |
| PERF-02 | Decode base64 sinkron nyata, tetapi dampak terbatas pada riwayat/tool image. |
| UI-01, UI-02 | Overflow nyata pada teks besar/320 dp, bukan semua pengguna. |
| AND-01 | APK publik ditandatangani release; fallback debug hanya build lokal/PR non-publish. |
| FUNC-C-01, FUNC-C-03 | Klaim README dan progress UI, bukan kerusakan data. |
| FUNC-B-03 | Clone tidak membuka chat = kegagalan navigasi, sesi tetap ada. |

### Turun Medium → Low (contoh utama)

`MOT-03/04/05/07`, `QA-02/04/07`, `NET-03/04/06`, `ARS-05`, `PERF-07`, `DEP-05/07/08/09`, `UI-04/06`, `BUG-07/08/09`, `FUNC-A-02/04/05/06/08/09`, `FUNC-B-05/06/07/08`, `FUNC-C-05/08`, `AND-02`.

### Low → Info

`SEC-07`, `NET-12`.

## 4. High yang tersisa setelah verifikasi (15)

| ID | Temuan | Lokasi utama |
|---|---|---|
| ARS-03 | `AgentController` god object | `lib/agent/agent_controller.dart:33` |
| AGT-01 | Token di env + egress `web_fetch`/`curl` tanpa approval | `agent/src/integrations.ts:570`, `guard.ts:55` |
| AGT-02 | Background/schedule di HP tanpa Guard/checkpoint | `agent/src/host.ts:1737` |
| AGT-03 | Deteksi “risky” regex mudah dilangkahi | `agent/src/guard.ts:62-74` |
| AGT-05 | Poisoning persisten `~/.pi/agent` lewat bash | `agent/src/host.ts:1769-1773` |
| SEC-01 | Master key store terbaca di `/proc/<pid>/environ` | `agent/src/secure.ts:22-26` |
| NET-01 | SSRF `web_fetch`: cek DNS vs koneksi tidak di-pin | `agent/src/web.ts:650-678` |
| DEP-01 | Binary runtime Termux tanpa checksum/signature | `tool/bundle_runtime.py:100-106` |
| DEP-03 | `pi-coding-agent 1.3.0`: 3 critical / 4 high advisory | `agent/package-lock.json:447` |
| SECR-01 | Signing key terekspos ke job `pull_request` | `.github/workflows/release.yml:175-198` |
| PERF-01 | Thumbnail full-res (OOM) | `lib/ui/attachment_viewer.dart:263` |
| PERF-03 | Grid 30 gambar decode penuh | `lib/ui/image_gen_screen.dart:546,564` |
| FUNC-B-01 | File besar dibaca penuh sebelum read-only | `lib/ui/editor_screen.dart:161,172` |
| FUNC-B-02 | Simpan non-UTF-8 merusak data | `lib/ui/editor_screen.dart:173,246` |
| QA-01 | Rilis `--latest` tidak di-gate test | `.github/workflows/release.yml:37-52,230` |

**Tidak ada Critical.** Rantai prompt-injection → eksekusi tanpa approval tetap High karena butuh konten tak tepercaya + kepatuhan model + aksi pengguna.

## 5. Matriks fungsional setelah verifikasi

| Area | Fitur | Berfungsi | Sebagian | Tidak berfungsi | Perlu verifikasi |
|---|---:|---:|---:|---:|---:|
| Chat & agent | 33 | 25 | 6 | 1 | 1 |
| Proyek & workflow | 43 | 25 | 14 | 3 | 1 |
| App-level | 56 | 44 | 11 | 1 | 0 |
| **Total** | **132** | **94** | **31** | **5** | **2** |

Koreksi status:
- Import/upload: Sebagian → **Berfungsi** (file_picker 13 multi-select).
- Ganti folder chat berjalan: Sebagian → **Tidak berfungsi** (tidak ada perintah ganti `cwd`).
- Restore approval lokal: dicabut (bukan masalah).
- Camera dan AccessibilityService: dicabut (bukan masalah).
- Work profile tetap perlu uji perangkat.

## 6. Skor revisi

**57/100** (sebelumnya 52). Alasan: 3 High terbukti tidak valid (FUNC-A-01, FUNC-C-02, BUG-01 turun), beberapa severity turun; tetapi ARS-03 naik, dan 15 High tetap ada di agent/credential/supply chain.

## 7. Daftar laporan verifikasi

- [01-arsitektur.md](01-arsitektur.md)
- [02-keamanan-kode.md](02-keamanan-kode.md)
- [03-secrets.md](03-secrets.md)
- [04-dependensi.md](04-dependensi.md)
- [05-android-manifest.md](05-android-manifest.md)
- [06-jaringan-api.md](06-jaringan-api.md)
- [07-ai-agent.md](07-ai-agent.md)
- [08-kualitas-bug.md](08-kualitas-bug.md)
- [09-performa.md](09-performa.md)
- [10-testing-ci-ui.md](10-testing-ci-ui.md)
- [11-ui-layout-design.md](11-ui-layout-design.md)
- [12-ui-animasi.md](12-ui-animasi.md)
- [13-fungsi-chat-agent.md](13-fungsi-chat-agent.md)
- [14-fungsi-proyek-workflow.md](14-fungsi-proyek-workflow.md)
- [15-fungsi-app-level.md](15-fungsi-app-level.md)
