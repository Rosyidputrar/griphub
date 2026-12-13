import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/chat_extras.dart';
import 'package:griphub_agent/ui/theme.dart';

/// PERF-08: a phone Android calls low-RAM should not keep the full 100 MB bitmap cache.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('low RAM lowers the image cache, other phones keep the default', () {
    final cache = PaintingBinding.instance.imageCache;
    final before = cache.maximumSizeBytes;

    applyLowRamImageCache();
    expect(cache.maximumSizeBytes, before, reason: 'nothing changes on a phone that is not low-RAM');

    Appearance.instance.setLowRamDevice();
    applyLowRamImageCache();
    expect(cache.maximumSizeBytes, lessThanOrEqualTo(32 * 1024 * 1024));
    expect(cache.maximumSize, lessThanOrEqualTo(120));

    // A second call (another listener, a rebuild) does not undo it.
    final lowered = cache.maximumSizeBytes;
    applyLowRamImageCache();
    expect(cache.maximumSizeBytes, lowered);
  });
}
