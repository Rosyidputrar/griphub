// QA-10: Settings → About must open a real third-party license page, including the components that ship inside
// the APK but have no pub package declaring them (pi, the Termux runtime, fonts, icons, illustrations).
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/settings_hub.dart';

import 'golden/harness.dart';

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    FakeHost();
    applyLook(const Look());
    layoutErrors.clear();
  });

  testWidgets('About opens the license page and registers the bundled runtime credit', (tester) async {
    await pumpLook(tester, const Look(), SettingsHub(agent: newAgent()), height: 3600);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final row = find.text('Open-source licenses');
    await tester.scrollUntilVisible(row, 240, scrollable: find.byType(Scrollable).first);
    await tester.tap(row);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byType(LicensePage), findsOneWidget);
    // Flutter collects the pub packages itself; the runtime entry is the one added with the page.
    final entries = await LicenseRegistry.licenses.toList();
    final runtime = entries.where((e) => e.packages.contains('GripHub bundled runtime')).toList();
    expect(runtime, isNotEmpty);
    final text = runtime.first.paragraphs.map((p) => p.text).join(' ');
    expect(text, contains('Termux packages'));
    expect(text, contains('MIT'));
    expect(text, contains('Storyset'));
  });
}
