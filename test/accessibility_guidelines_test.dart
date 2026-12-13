// QA-15: the audit's accessibility check covered labelled switches and a few 48 dp controls. This runs Flutter's
// own Android guidelines (48 dp tap targets, text contrast) over the two screens every user meets: Settings and
// Chat. The contrast guideline is strict; a failure here means real text that cannot be read at AA on this theme.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/chat_screen.dart';
import 'package:griphub_agent/ui/home_shell.dart';
import 'package:griphub_agent/ui/settings_hub.dart';

import 'golden/harness.dart';

Future<void> _frames(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    FakeHost();
    applyLook(const Look());
    layoutErrors.clear();
  });

  testWidgets('Settings: tap targets meet the Android guideline in both themes', (tester) async {
    for (final dark in [false, true]) {
      final semantics = tester.ensureSemantics();
      await pumpLook(tester, Look(dark: dark), SettingsHub(agent: newAgent()), height: 1600);
      await _frames(tester);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: 'Settings, dark=$dark');
      semantics.dispose();
    }
  });

  testWidgets('Chat: tap targets meet the guideline and its text meets AA contrast', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLook(tester, const Look(), ChatScreen(agent: newAgent()));
    await _frames(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    semantics.dispose();
  });

  testWidgets('Home: the header, tabs and empty state meet the tap-target guideline', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLook(tester, const Look(), HomeShell(agent: newAgent()));
    await _frames(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });
}
