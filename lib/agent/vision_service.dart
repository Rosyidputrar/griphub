import 'dart:convert';
import 'dart:io';

import 'models.dart';

/// The app asks before a paid vision model reads a picture ("ask first" in Settings → Vision translator).
class ScanNeedsConsent implements Exception {
  ScanNeedsConsent(this.ask);
  final VisionAsk ask;
}

/// Document scanning, the vision consent question and verification output: the calls and the small
/// stack of chat screens that may ask.
class VisionService {
  VisionService({required this.call, required this.addNotice, required this.translate});

  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final void Function(String text, {bool error}) addNotice;
  final String Function(String text) translate;

  /// Every chat screen on screen adds itself and removes itself when it goes; the newest one asks. A stack, not one
  /// slot: the panel's chat and the app's (kept underneath) are both alive, and the one that closes must not take the
  /// other's question away.
  final _confirmers = <Future<bool> Function(VisionAsk ask)>[];

  void addConfirmer(Future<bool> Function(VisionAsk ask) ask) => _confirmers.add(ask);

  void removeConfirmer(Future<bool> Function(VisionAsk ask) ask) => _confirmers.remove(ask);

  static VisionAsk? askFrom(Object? r) =>
      r is Map && r['visionConsent'] is Map ? VisionAsk((r['visionConsent'] as Map).cast<String, dynamic>()) : null;

  /// Nobody to ask (no chat on screen): the message is not sent, and the chat says why instead of nothing happening.
  Future<bool> confirm(VisionAsk ask) async {
    if (_confirmers.isEmpty) {
      addNotice(translate('The picture was not sent: open the chat to allow a vision model to read it.'), error: true);
      return false;
    }
    return _confirmers.last(ask);
  }

  /// A photographed document read into text by a vision model through the router (Fitur 4); null when nothing was read.
  /// With "ask first" in Settings and no yes in this chat yet, throws [ScanNeedsConsent]: the caller asks, then calls
  /// again with [consent].
  Future<({String text, String name, double? credits})?> scanDocument(File photo, {bool consent = false}) async {
    final bytes = await photo.readAsBytes();
    final lower = photo.path.toLowerCase();
    final mime = lower.endsWith('.png')
        ? 'image/png'
        : lower.endsWith('.webp')
        ? 'image/webp'
        : 'image/jpeg';
    final r = (await call('scan_document', {
      'image': {'type': 'image', 'data': base64Encode(bytes), 'mimeType': mime},
      if (consent) 'visionConsent': true,
    }) as Map).cast<String, dynamic>();
    if (askFrom(r) case final ask?) throw ScanNeedsConsent(ask);
    final text = r['text'] as String? ?? '';
    return text.trim().isEmpty
        ? null
        : (text: text, name: r['name'] as String? ?? '', credits: (r['credits'] as num?)?.toDouble());
  }

  /// The whole output of a verification run.
  Future<String> verifyOutput(String id) async =>
      ((await call('verify_output', {'outputId': id}) as Map)['output'] as String?) ?? '';
}
