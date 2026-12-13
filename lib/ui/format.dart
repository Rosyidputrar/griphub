import '../agent/pricing.dart';
import 'i18n.dart';

/// Sizes for transfers, files and updates: "900 B", "512 KB", "37.4 MB".
///
/// One implementation for the app (ARS-08); `lib/agent/updater.dart` re-exports it, so its existing callers and public
/// API are unchanged.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

/// Container numbers, where whole units read better: "512 KB", "37 MB", "1.5 GB".
String formatBytesCoarse(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

/// A credit amount in the app's language, with its unit: "12,5 credits".
String formatCreditsLabel(num v) => '${localNumber(formatCredits(v))} ${tr('credits')}';
