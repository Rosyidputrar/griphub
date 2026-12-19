# 12 — Audit Animasi & Motion (UI)

- Repo: `/tmp/opencode/griphub-audit`, HEAD `9f6c700`
- Metode: analisis statis (grep + baca kode). Flutter SDK tidak terpasang, `flutter test/analyze` **tidak** dijalankan.
- Cakupan: konsistensi durasi/curve, reduced motion, lifecycle controller/ticker/timer, interaksi (haptic, sheet, predictive back, streaming), kualitas motion, dan guard di test. Layout/spacing/token statis, keamanan, CI, dan dokumentasi tidak diaudit.
- Ringkasan: **2 High, 5 Medium, 5 Low** (12 temuan).

---

## MOT-01 — High — Typewriter streaming mengabaikan "Reduce animations" dan tetap ~30 fps

- **Lokasi**: `lib/ui/message_views.dart:615-669` (inti: 639-661, 669)
- **Masalah**: `_TypewriterMarkdownState` menjalankan `Ticker` setiap kali teks di belakang, tanpa pernah membaca `Motion.reduced`. `typing = widget.live || _behind` membuat teks tetap "diketik" ~160 char/s walau `Appearance.animationsOff` menyala; `setState` dibatasi ~30 fps dan tiap tick mengirim `TranscriptGrew` (memicu auto-scroll).
- **Bukti**:
  ```dart
  final rate = (widget.live ? 160.0 : 500.0) + backlog * (widget.live ? 4.0 : 8.0); // :655
  setState(() => _shown = (_shown + step).clamp(0, widget.text.length));            // :660
  final typing = widget.live || _behind;                                           // :669
  ```
- **Dampak**: janji reduced motion/low-RAM dilanggar di layar utama; streaming memaksa rebuild + parse markdown + notifikasi scroll 30×/detik (baterai, jank di HP low-RAM).
- **Perbaikan**: pada `initState`/`didChangeDependencies`, jika `Motion.reduced(context)` → `_shown = widget.text.length` dan jangan start ticker; atau turunkan ke ~10–15 fps dengan `Motion.of` dan hentikan dispatch `TranscriptGrew` saat reduced.
- **Confidence**: Tinggi.

## MOT-02 — High — Menu konteks pesan: 220/160 ms + blur layar penuh tiap frame, tanpa cek reduced motion

- **Lokasi**: `lib/ui/message_menu.dart:47-48`, `97-118`
- **Masalah**: `PageRouteBuilder` memakai durasi hardcoded 220/160 ms; di dalam `AnimatedBuilder`, `BackdropFilter` menghitung `sigma` dari `t` sehingga setiap frame menjalankan ulang blur layar penuh. Tidak ada `Motion.reduced/of` sama sekali di file ini.
- **Bukti**:
  ```dart
  transitionDuration: const Duration(milliseconds: 220),        // :47
  reverseTransitionDuration: const Duration(milliseconds: 160), // :48
  filter: ImageFilter.blur(sigmaX: 14 * t, sigmaY: 14 * t),     // :109
  ```
- **Dampak**: pada HP low-RAM (default `animationsOff`) long-press tetap 380 ms animasi + belasan frame blur full-screen — kombinasi paling berat dan paling terlihat; reduced motion tidak dipatuhi.
- **Perbaikan**: baca `Motion.reduced(context)`; jika true, duration 0 / tampil langsung dan `sigma` konstan (atau tanpa blur). Gunakan `Motion.of` + token; pertimbangkan blur statis satu kali, bukan dianimasikan per frame.
- **Confidence**: Tinggi.

## MOT-03 — Medium — `Timer.periodic(1s)` per kartu subagent hidup terus setelah selesai

- **Lokasi**: `lib/ui/subagent_card.dart:148-164`, `238`, `702`
- **Masalah**: `_Ticking.startTicking()` memasang timer 1 detik dan hanya di-cancel di `dispose()`. Saat status sudah terminal callback hanya no-op, tetapi timer tetap bangun tiap detik. Timer juga tidak terpengaruh `TickerMode` (offstage/tab lain) — hanya ticker yang di-mute.
- **Bukti**:
  ```dart
  _ticker = Timer.periodic(const Duration(seconds: 1), (_) { // :154
    if (!mounted) return;
    if (ticking.isActive) setState(() {});                  // :156
  ```
- **Dampak**: chat dengan N kartu subagent = N wakeup/detik selama kartu masih di transcript (bisa menit–jam), termasuk saat tab offstage. Baterai/CPU.
- **Perbaikan**: cancel saat `isTerminal`; start hanya saat aktif dan `TickerMode.of(context)`/visible; atau ganti dengan satu clock bersama (ValueNotifier dari agent) alih-alih timer per kartu.
- **Confidence**: Tinggi.

## MOT-04 — Medium — "Reduce animations" hanya menimpa `MediaQuery`; animasi internal Flutter/Material tetap jalan; `accessibleNavigation` diabaikan

- **Lokasi**: `lib/main.dart:71`, `lib/ui/theme.dart:370`, `lib/ui/kit.dart:653`, `lib/ui/theme.dart:387`
- **Masalah**: toggle aplikasi hanya mengubah `MediaQuery.disableAnimations`. `Motion.reduced` membaca nilai itu, tetapi `AnimationController` dan widget Material (`Switch`, `InkSparkle`, SnackBar, tooltip, kursor) membaca `SemanticsBinding.instance.disableAnimations` (dari platform), bukan MediaQuery — jadi switch "Reduce animations" sendiri tetap beranimasi. Tidak ada kode yang membaca `accessibleNavigation`.
- **Bukti**:
  ```dart
  disableAnimations: MediaQuery.of(context).disableAnimations || appearance.animationsOff, // main:71
  static bool reduced(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false; // theme:370
  return Semantics(label: label, child: Switch(value: value, onChanged: onChanged)); // kit:653
  ```
- **Dampak**: persepsi "masih bergerak" pada pengguna reduced motion; TalkBack/switch access tidak dihormati; splash `InkSparkle` tetap beranimasi di HP low-RAM.
- **Perbaikan**: `Motion.reduced` juga cek `MediaQuery.accessibleNavigationOf(context)`; saat `animationsOff` pakai `NoSplash.splashFactory` dan varian `Switch`/kontrol tanpa animasi (atau dokumentasikan batasan framework). Perlu verifikasi detail internal Flutter untuk `AnimationController`/`SemanticsBinding`.
- **Confidence**: Tinggi untuk MediaQuery-only dan absennya `accessibleNavigation`; Sedang untuk detail internal framework.

## MOT-05 — Medium — `CurvedAnimation` dibuat di dalam `build()` tanpa `dispose()`

- **Lokasi**: `lib/ui/subagent_card.dart:437,439`; `lib/ui/message_views.dart:293`
- **Masalah**: setiap rebuild membuat `CurvedAnimation` baru. Konstruktornya mendaftarkan status listener ke parent controller, dan di sini tidak pernah di-`dispose()`. Kartu subagent rebuild tiap detik (MOT-03), jadi listener menumpuk pada `_enter`.
- **Bukti**:
  ```dart
  opacity: CurvedAnimation(parent: _enter, curve: Motion.curve),        // subagent:437
  position: Tween(...).animate(CurvedAnimation(parent: _enter, ...)),  // subagent:439
  final curve = CurvedAnimation(parent: _enter, curve: Motion.curve);  // message_views:293
  ```
- **Dampak**: listener/memori leak, callback status bertambah, rebuild ekstra; makin lama kartu hidup makin banyak listener.
- **Perbaikan**: buat sekali di `initState` (`late final _curve = CurvedAnimation(...)`) dan `_curve.dispose()` di `dispose`; jangan membuat animation object di `build`.
- **Confidence**: Tinggi (API `CurvedAnimation` punya `dispose()` dan dipakai di build).

## MOT-06 — Medium — Menu konteks: `Navigator.pop` tanpa guard saat reverse → risiko double-pop

- **Lokasi**: `lib/ui/message_menu.dart:107,194` (reverse 160 ms: `:48`)
- **Masalah**: barrier dan baris aksi memanggil `Navigator.pop` langsung. Selama 160 ms reverse route masih di pohon dan tap kedua tidak dijaga `isCurrent`/`isPopping`, sehingga tap kedua berpotensi mem-pop `ChatScreen` di bawahnya.
- **Bukti**:
  ```dart
  onTap: () => Navigator.of(context).pop(),     // :107
  Navigator.of(context).pop(action.id);         // :194
  ```
- **Dampak**: double-tap cepat di luar menu/aksi dapat menutup layar chat (kehilangan konteks); perilaku bergantung apakah Flutter mengabaikan pointer pada route yang sedang reverse — perlu verifikasi runtime.
- **Perbaikan**: guard `if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;` atau flag `_closing` + `maybePop()`; nonaktifkan barrier setelah pop pertama.
- **Confidence**: Sedang (mekanisme jelas, perlu verifikasi perilaku pointer/route Flutter versi ini).

## MOT-07 — Medium — Menu konteks menunggu keyboard hingga 600 ms sebelum tampil

- **Lokasi**: `lib/ui/message_menu.dart:28-37`
- **Masalah**: long-poll 20×30 ms menunggu `viewInsets.bottom` menjadi 0, lalu satu `endOfFrame`. Pada hardware keyboard atau bila inset tidak turun, menu selalu tertunda penuh 600 ms. `rect` bubble juga diukur dari posisi lama; jika konten streaming bergerak, menu bisa meleset.
- **Bukti**:
  ```dart
  for (var i = 0; i < 20 && view.viewInsets.bottom > 0; i++) {    // :32
    await Future<void>.delayed(const Duration(milliseconds: 30)); // :33
  }
  ```
- **Dampak**: long-press terasa tidak responsif (hingga 0,6 detik); persepsi "tap tidak jalan".
- **Perbaikan**: batasi tunggu ~120–180 ms atau cukup `endOfFrame`; hitung posisi menu saat build (bukan snapshot `rect`), dan tutup keyboard tanpa memblokir tampilnya menu.
- **Confidence**: Tinggi untuk worst case 600 ms; Sedang untuk frekuensi kejadian.

## MOT-08 — Low — Durasi/curve tidak konsisten dengan token `Motion`

- **Lokasi**: `lib/ui/theme.dart:362-367`; `home_shell.dart:624,634,683,699`; `message_menu.dart:47`; `onboarding.dart:45`; `chat_screen.dart:276`
- **Masalah**: hanya ada dua token (150/240 ms) + `easeOutCubic`, tetapi implementasi memakai 160/180/200/220/250/320/360/380/420/600 ms dan `easeOutBack`/`easeInCubic`/`easeOut`/`fastOutSlowIn` secara lokal.
- **Bukti**:
  ```dart
  static const fast = Duration(milliseconds: 150);                 // theme:362
  duration: Motion.of(context, const Duration(milliseconds: 380)), // home:624
  transitionDuration: const Duration(milliseconds: 220),           // message_menu:47
  ```
- **Dampak**: ritme tidak satu keluarga (tab 250 ms vs nav item 380/420 ms vs sheet spring); sulit menala reduced motion; pelanggaran seperti MOT-02 mudah lolos.
- **Perbaikan**: tambah token (mis. `quick=180`, `medium=250`, `emphasis=320`, `curveEmphasis=fastOutSlowIn`) dan migrasikan literal; dokumentasikan pengecualian (spring sheet, spinner).
- **Confidence**: Tinggi.

## MOT-09 — Low — `_enter.value = 1` di dalam `build()`

- **Lokasi**: `lib/ui/subagent_card.dart:260`; `lib/ui/message_views.dart:292`
- **Masalah**: memaksa nilai controller saat build: memanggil `stop()` + `notifyListeners()` setiap rebuild, padahal controller sudah `..forward()` di `initState` walau reduced motion aktif.
- **Bukti**:
  ```dart
  if (Motion.reduced(context)) _enter.value = 1; // subagent:260
  if (Motion.reduced(context)) _enter.value = 1; // message_views:292
  ```
- **Dampak**: dirty/notifikasi tambahan saat build, entrance tetap dimulai lalu dipotong (bukan benar-benar tanpa animasi); pola rapuh untuk perubahan setting saat runtime.
- **Perbaikan**: tentukan reduced di `initState`/`didChangeDependencies`; buat controller dengan durasi 0 atau `value: 1` tanpa `forward` saat reduced; jangan set nilai di `build`.
- **Confidence**: Tinggi.

## MOT-10 — Low — Onboarding "Next" tanpa guard saat halaman masih beranimasi

- **Lokasi**: `lib/ui/onboarding.dart:43-45`
- **Masalah**: setiap tap memanggil `nextPage`; tidak ada flag in-flight. `PageController.nextPage` memakai `page.round()+1`, sehingga tap saat posisi > 0.5 dapat melompati satu slide.
- **Bukti**:
  ```dart
  void _next() => Motion.reduced(context)
      ? pages.jumpToPage((pages.page ?? 0).round() + 1)
      : pages.nextPage(duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
  ```
- **Dampak**: double tap / tap cepat melewati slide onboarding; terasa tidak stabil dan bisa melewati penjelasan penting.
- **Perbaikan**: `if (pages.position.isScrollingNotifier.value) return;` atau flag `_moving` yang di-reset di `onPageChanged`; hitung target dari state halaman, bukan posisi animasi berjalan.
- **Confidence**: Sedang (perlu verifikasi perilaku `nextPage` pada versi Flutter ini).

## MOT-11 — Low — Delay 350 ms hardcoded untuk sequencing sheet setelah route chat

- **Lokasi**: `lib/ui/home_shell.dart:335-338`
- **Masalah**: menunggu 350 ms agar transisi halaman chat (250 ms) selesai sebelum membuka model sheet; tidak terikat penyelesaian animasi/route. Saat `animationsOff` tetap menunggu 350 ms; saat frame lambat dua transisi bisa tumpang tindih.
- **Bukti**:
  ```dart
  unawaited(openChat(context, agent));
  await Future<void>.delayed(const Duration(milliseconds: 350));
  if (mounted) await showModelSheet(context, agent);
  ```
- **Dampak**: latensi buatan pada alur widget "pick_model"; race/jank bila device lambat.
- **Perbaikan**: tunggu `WidgetsBinding.instance.endOfFrame` + status animasi route (atau callback "frame pertama ChatScreen"), dan lewati delay saat reduced motion.
- **Confidence**: Tinggi (delay ada); Sedang untuk dampak race.

## MOT-12 — Low — Guard test motion tidak menangkap pelanggaran yang ada

- **Lokasi**: `test/motion_scan_test.dart:32`; `lib/ui/message_menu.dart:47-48`; `lib/ui/subagent_card.dart:240`; `test/reduce_motion_test.dart:65-93`
- **Masalah**: scanner hanya mencari substring `duration: const Duration(`, sehingga `transitionDuration:`/`reverseTransitionDuration:` (huruf `D` besar) dan durasi non-const seperti `Motion.normal` pada `AnimationController` lolos. Tes reduced-motion hanya menguji halaman & sheet, tidak Typewriter/menu konteks.
- **Bukti**:
  ```dart
  if (!l.contains('duration: const Duration(') || l.contains('Motion.of(')) continue; // :32
  transitionDuration: const Duration(milliseconds: 220),                            // message_menu:47
  _enter = AnimationController(vsync: this, duration: Motion.normal, ...);         // subagent:240
  ```
- **Dampak**: rasa aman palsu; MOT-02 dan MOT-09 lolos CI tanpa terdeteksi.
- **Perbaikan**: regex `(?:transition|reverseTransition)?[Dd]uration:\s*(?:const\s+)?Duration\(` + scan `AnimationController(`; tambah widget test Typewriter & menu saat reduced; allowed-list per file:line dengan alasan.
- **Confidence**: Tinggi.

---

## Diperiksa dan tidak menjadi temuan

- `lib/ui/sheet.dart`: `_motion`, `_scroll`, `extent` di-dispose; `reduced` mematikan spring; `_SheetFrame` tidak rebuild per frame; drag/fling/handoff dan `_MorphingCorners` (satu shape per route) konsisten.
- `lib/ui/home_shell.dart:461-489`: tab memakai `Offstage` + `TickerMode`; `onEnd` menunda `setState` saat `SchedulerPhase.persistentCallbacks` (aman untuk duration 0).
- `lib/ui/panel_screen.dart:72`: aplikasi di belakang panel di-`Offstage` + `TickerMode(false)`.
- `lib/main.dart:22`: `PredictiveBack` terdaftar sebagai binding observer; `_Runs` di `SmoothPageTransitions` menangani push/pop terputus; ada test di `test/predictive_back_test.dart` dan `test/sheet_motion_test.dart`.
- Disposal controller/ticker: `read_only_chat.dart`, `plus_menu.dart`, `image_tool_card.dart`, `live_clock.dart`, `message_views.dart` (Typewriter/AgentActivity), `subagent_card.dart`, `energy.dart` — semua punya `dispose`; timer di `live_clock`/`image_gen_screen`/`box_screen` di-cancel.
- Reduced motion pada komponen tertentu sudah benar: `LiveDot`, `LiveClock`, `AgentActivity`, `ImageTile` shimmer, `EnergySpinner` (stop/`still`), `_jumpToBottom`, dan dialog/sheet `Motion.of`.
- Tidak ada pemakaian `Hero`, `showModalBottomSheet`, `showDialog`, atau `PageRouteBuilder` lain selain menu konteks; golden memakai clock ter-pin + pump tetap, dan test sheet memakai `FakeAccessibilityFeatures(disableAnimations:)`.

## Perlu verifikasi lanjutan (bukan temuan)

- `predictive_back.dart:92` memanggil `navigator.pop()` langsung, melewati `popDisposition`; belum ada test untuk back gesture pada sheet yang sedang expanded / `PopScope(canPop:false)`. Perlu dicek apakah `popGestureEnabled` sudah menolak route tersebut di versi Flutter yang dipakai.
- Perilaku pointer pada route yang sedang reverse (`MOT-06`) dan detail `SemanticsBinding` vs `MediaQuery` (`MOT-04`) hanya bisa dipastikan dengan runtime/Flutter SDK.
