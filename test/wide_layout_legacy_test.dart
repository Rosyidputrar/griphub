// UI-13: the remaining content screens keep their body at 720 dp on a tablet instead of stretching to 800.
// Below 720 ContentWidth adds no padding, so phone layouts are unchanged (test/golden pins those).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/changes_screen.dart';
import 'package:griphub_agent/ui/griphub_screen.dart';
import 'package:griphub_agent/ui/kit.dart';
import 'package:griphub_agent/ui/links.dart';
import 'package:griphub_agent/ui/mcp_screen.dart';
import 'package:griphub_agent/ui/memory_screen.dart';
import 'package:griphub_agent/ui/model_board_screen.dart';
import 'package:griphub_agent/ui/panel_settings_screen.dart';
import 'package:griphub_agent/ui/review_screen.dart';
import 'package:griphub_agent/ui/search_screen.dart';
import 'package:griphub_agent/ui/server_guide.dart';
import 'package:griphub_agent/ui/skills_screen.dart';
import 'package:griphub_agent/ui/smart_router_screen.dart';
import 'package:griphub_agent/ui/summarized_turns_screen.dart';
import 'package:griphub_agent/ui/tasks_screen.dart';
import 'package:griphub_agent/ui/templates_screen.dart';
import 'package:griphub_agent/ui/usage_screen.dart';
import 'package:griphub_agent/ui/verify_settings_screen.dart';
import 'package:griphub_agent/ui/vision_translator_screen.dart';

import 'golden/harness.dart';

/// Wider than ContentWidth's 720, narrow enough to stay on the single-column tablet layout.
const wide = Look(width: 800);

void main() {
  setUpAll(loadAppFonts);
  setUp(() => layoutErrors.clear());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// The body container: 720 dp wide, centred with a 40 dp inset on an 800 dp screen.
  void expectBodyWidth(WidgetTester tester, String screen, Finder body) {
    collectLayoutErrors(tester, screen);
    expect(layoutErrors, isEmpty, reason: '$screen overflowed at 800 dp: ${layoutErrors.join('\n')}');
    final rect = tester.getRect(body);
    expect(rect.width, closeTo(720, 1), reason: '$screen body should be 720 wide on an 800 dp screen');
    expect(rect.left, closeTo(40, 1), reason: '$screen body should be centred (40 dp inset)');
  }

  /// The body Column of a screen whose content is a Column (its own scrolling list sits inside it, so the Column is
  /// the thing ContentWidth wraps). The first Column under ContentWidth is that body Column.
  Finder bodyColumn() => find.descendant(of: find.byType(ContentWidth), matching: find.byType(Column)).first;

  testWidgets('GripHub Router detail keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['custom_providers'] = (_) => <Object>[];
    await pumpLook(tester, wide, GripHubScreen(agent: newAgent()), height: 1000);
    await settle(tester);
    expectBodyWidth(tester, 'griphub router', find.byType(ListView).first);
  });

  testWidgets('Server guide keeps its scroll view at 720', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, const ServerGuideScreen(), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'server guide', find.byType(SingleChildScrollView));
  });

  testWidgets('Search keeps its body column at 720', (tester) async {
    // The search field, the filter toggles and the results share one body Column; in the empty state there is no
    // results list, so the Column itself is the body.
    FakeHost();
    await pumpLook(tester, wide, SearchScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'search', bodyColumn());
  });

  testWidgets('Memory keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['memory_list'] = (_) => {'host': 'phone', 'on': true, 'entries': const []};
    await pumpLook(tester, wide, MemoryScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'memory', find.byType(ListView).first);
    final fab = tester.getRect(find.byType(FloatingActionButton));
    expect(fab.right, closeTo(744, 1), reason: 'the FAB sits on the 720 column, not the screen edge');
  });

  testWidgets('Usage keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['router_account'] = (_) => {'account': <String, dynamic>{}};
    host.answers['usage'] = (_) => const [];
    await pumpLook(tester, wide, UsageScreen(agent: newAgent()), height: 900);
    await settle(tester);
    // The body is a RefreshIndicator around the main ListView.
    expectBodyWidth(tester, 'usage', find.byType(ListView).first);
  });

  testWidgets('Tasks keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['runs'] = (_) => {'runs': const [], 'schedules': const []};
    await pumpLook(tester, wide, TasksScreen(agent: newAgent()), height: 1000);
    await settle(tester);
    expectBodyWidth(tester, 'tasks', find.byType(ListView).first);
  });

  testWidgets('Templates keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['templates'] = (_) => const [];
    await pumpLook(tester, wide, TemplatesScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'templates', find.byType(ListView).first);
  });

  testWidgets('MCP servers keep their list at 720', (tester) async {
    final host = FakeHost();
    host.answers['mcp_servers'] = (_) => const [];
    await pumpLook(tester, wide, McpScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'mcp', find.byType(ListView).first);
  });

  testWidgets('Smart router keeps its list at 720', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, SmartRouterSettingsScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'smart router', find.byType(ListView).first);
  });

  testWidgets('Model status keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['model_status'] = (_) => {
      'fetchedAt': 0,
      'board': {'window': '24h', 'barMs': 3600000, 'models': const []},
    };
    host.answers['model_rank'] = (_) => {
      'fetchedAt': 0,
      'board': {'period': '7d', 'rows': const []},
    };
    await pumpLook(tester, wide, ModelBoardScreen(agent: newAgent()), height: 900);
    await settle(tester);
    // The body Column holds the tabs and a loading bar; each tab's content is its own ListView.
    expectBodyWidth(tester, 'model board', find.byType(ListView).first);
  });

  testWidgets('Floating panel keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.methods['overlayPermission'] = (_) => false;
    await pumpLook(tester, wide, PanelSettingsScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'panel settings', find.byType(ListView).first);
  });

  testWidgets('Self-verification keeps its list at 720', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, VerifySettingsScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'verify settings', find.byType(ListView).first);
  });

  testWidgets('Summarized turns keeps its list at 720', (tester) async {
    final host = FakeHost();
    // One saved turn, so the screen uses its ListView.builder rather than the "nothing to show" notice.
    host.answers['summarized_messages'] = (_) => [
      {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'An older question'},
        ],
      },
    ];
    await pumpLook(tester, wide, SummarizedTurnsScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'summarized turns', find.byType(ListView).first);
  });

  testWidgets('Vision translator keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['vision_translator_info'] = (_) => {'models': const [], 'defaultAllowed': const []};
    await pumpLook(tester, wide, VisionTranslatorScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'vision translator', find.byType(ListView).first);
  });

  testWidgets('Skills keeps its list at 720', (tester) async {
    // Opened from Settings: not embedded in Home, so it owns the ContentWidth (an embedded Skills is already inside
    // Home's ContentWidth and must not nest another one).
    final host = FakeHost();
    host.answers['skills_list'] = (_) => const [];
    host.answers['skills_search'] = (_) => const [];
    await pumpLook(tester, wide, SkillsScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'skills', find.byType(ListView).first);
  });

  testWidgets('Review changes keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['git_review'] = (_) => {
      'repo': true,
      'root': '/tmp/review',
      'branch': 'main',
      'files': [
        {'path': 'lib/main.dart', 'code': ' M', 'staged': false, 'unstaged': true, 'untracked': false},
      ],
      'stats': {
        'lib/main.dart': {'additions': 2, 'deletions': 1, 'binary': false},
      },
    };
    host.answers['git_commit_message'] = (_) => 'A message';
    host.answers['git_diff'] = (_) => {'patch': 'diff --git a/lib/main.dart b/lib/main.dart\n+one\n-one\n'};
    await pumpLook(tester, wide, ReviewScreen(agent: newAgent()..cwd = '/tmp/review'), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'review', find.byType(ListView).first);
  });

  testWidgets('Trusted domains keeps its list at 720', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, const TrustedDomainsScreen(), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'trusted domains', find.byType(ListView).first);
  });

  testWidgets('Routing log keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['routing_log'] = (_) => {
      'log': [
        {'kind': 'on', 'turn': 0},
      ],
    };
    await pumpLook(tester, wide, RoutingLogScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'routing log', find.byType(ListView).first);
  });

  testWidgets('Changes keeps its list at 720', (tester) async {
    final host = FakeHost();
    // No checkpoints: the screen shows its "no checkpoints yet" ListView inside the RefreshIndicator.
    host.answers['checkpoints'] = (_) => const [];
    await pumpLook(tester, wide, ChangesScreen(agent: newAgent()), height: 900);
    await settle(tester);
    expectBodyWidth(tester, 'changes', find.byType(ListView).first);
  });
}
