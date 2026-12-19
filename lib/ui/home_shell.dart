import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:simple_icons/simple_icons.dart';

import '../agent/agent_controller.dart';
import '../agent/panel.dart';
import '../agent/agent_fs.dart';
import '../agent/integrations.dart';
import '../agent/models.dart';
import '../agent/updater.dart';
import 'i18n.dart';
import 'accounts_screen.dart';
import 'chat_extras.dart';
import 'chat_screen.dart';
import 'delete_flows.dart';
import 'errors.dart';
import 'folder_picker.dart';
import 'image_gen_screen.dart';
import 'kit.dart';
import 'illustration.dart';
import 'mesh.dart';
import 'usage_screen.dart';
import 'model_sheet.dart';
import 'panel_settings_screen.dart';
import 'new_chat_sheet.dart';
import 'plus_menu.dart';
import 'predictive_back.dart';
import 'repos_screen.dart';
import 'settings_hub.dart';
import 'settings_screen.dart';
import 'skills_screen.dart';
import 'tasks_screen.dart';
import 'sync_screen.dart';
import 'auto_backup.dart' show offerServerRestore;
import 'theme.dart';
import 'update_sheet.dart';

/// Shared listenable for an inactive tab: no listeners, and not reallocated on every build.
final _none = Listenable.merge(const []);

/// Opens the chat for the agent's current session.
Future<void> openChat(
  BuildContext context,
  AgentController agent, {
  String? prompt,
  List<Attachment> attachments = const [],
  bool listen = false,
  ValueChanged<ModalRoute<void>>? onRoute,
}) {
  final route = MaterialPageRoute<void>(
    builder: (_) =>
        ChatScreen(agent: agent, initialPrompt: prompt, initialAttachments: attachments, listenOnOpen: listen),
  );
  onRoute?.call(route);
  return Navigator.of(context).push(route);
}

/// Waits until the page transition that is pushing [route] has finished. [TransitionRoute.completed] is too late: it
/// completes when the route is popped, not when it is on screen. An animation that is already done (or off) returns at
/// once, so this also honours reduced motion.
Future<void> _routeSettled(ModalRoute<void> route) async {
  Animation<double>? animation = route.animation;
  if (animation == null) {
    await SchedulerBinding.instance.endOfFrame;
    animation = route.animation;
  }
  if (animation == null || animation.status == AnimationStatus.completed) return;
  final done = Completer<void>();
  void listener(AnimationStatus status) {
    if (status != AnimationStatus.completed && status != AnimationStatus.dismissed) return;
    animation!.removeStatusListener(listener);
    if (!done.isCompleted) done.complete();
  }
  animation.addStatusListener(listener);
  await done.future;
}

/// The app's home: tabs plus a floating navigation bar.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.agent});
  final AgentController agent;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int tab = 0;

  /// The "+" menu (Chat / Coding) is out. Back closes it before anything else (plus_menu.dart).
  bool _menuOpen = false;

  /// The Chats tab is picking chats: Back leaves that first, and only then the tab.
  final _chatsSelecting = ValueNotifier(false);
  final subs = <StreamSubscription<Object?>>[];
  AppLifecycleState lifecycle = AppLifecycleState.resumed;
  int approvalsSeen = 0;

  AgentController get agent => widget.agent;
  bool get _inBackground => lifecycle != AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Just switched back to the phone's agent with a server backup here: offer it (auto_backup.dart).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && agent.remote.takeRestoreOffer()) offerServerRestore(context, agent);
    });
    final f = agent.features;
    subs
      ..add(agent.client.records.where((r) => r['type'] == 'launch').listen((_) => _takeLaunch()))
      ..add(f.done.stream.listen(_notifyDone))
      ..add(
        f.runFinished.stream.listen((run) {
          final title = switch (run.status) {
            'done' => tr('Task done'),
            'cancelled' => tr('Task cancelled'),
            _ => tr('Task failed'),
          };
          agent.client.notify(
            2000 + run.id.hashCode % 1000,
            '$title: ${run.title}',
            run.summary ?? '',
            channel: 'tasks',
            launch: run.sessionFile != null
                ? {'action': 'open_chat', 'path': run.sessionFile}
                : {'action': 'open_tasks'},
          );
        }),
      );
    f.addListener(_onFeatures);
    agent.addListener(_onAgent);
    // Switching chats mid-turn would drop the reply: ask first (see AgentController.readyToSwitch).
    agent.confirmStopToSwitch = () => confirmStopToSwitch(context);
    agent.integrations.addListener(_onSync);
    f.refreshRuns().catchError((_) {});
    agent.integrations.refreshSync().catchError((_) {});
    agent.client.requestNotifications().catchError((_) {});
    // The app may have been opened by a share, the widget or the tile.
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeLaunch());
    subs.add(
      Updater.instance.readyToInstall.stream.listen((_) {
        if (!_inBackground && mounted) showUpdateSheet(context, agent);
      }),
    );
    _startUpdates();
  }

  /// Picks up an update download from an earlier run, then checks GitHub now and then.
  Future<void> _startUpdates() async {
    final updater = Updater.instance;
    final justUpdated = await updater.init();
    if (!mounted || !updater.supported) return;
    final messenger = ScaffoldMessenger.of(context);
    if (justUpdated != null) {
      messenger.showSnackBar(SnackBar(content: Text('${tr('Updated to')} $justUpdated')));
    }
    switch (updater.phase) {
      case UpdatePhase.ready:
        await showUpdateSheet(context, agent);
        return;
      case UpdatePhase.downloading || UpdatePhase.failed:
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              tr(
                updater.phase == UpdatePhase.failed ? 'The update download failed' : 'The update is still downloading',
              ),
            ),
            action: SnackBarAction(label: tr('View'), onPressed: () => showUpdateSheet(context, agent)),
          ),
        );
        return;
      default:
    }
    if (!updater.dueForAutoCheck) return;
    // Let the app settle (and the agent boot) before going to the network.
    await Future<void>.delayed(const Duration(seconds: 4));
    await updater.check();
    if (mounted && !_inBackground && updater.shouldPrompt) await showUpdateSheet(context, agent);
  }

  @override
  void dispose() {
    _chatsSelecting.dispose();
    agent.confirmStopToSwitch = null;
    WidgetsBinding.instance.removeObserver(this);
    agent.features.removeListener(_onFeatures);
    agent.removeListener(_onAgent);
    agent.integrations.removeListener(_onSync);
    for (final s in subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    lifecycle = state;
    // Subagent notifications cover the open chat too while nothing is on screen
    // (not for "inactive": the shade pulled down still shows the app).
    agent.inBackground = state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    if (state == AppLifecycleState.resumed) {
      Updater.instance.onResume().catchError((_) {});
      // Back in the app: "pi is done" has served its purpose.
      agent.client.cancelNotification(_doneId).catchError((_) {});
    }
    // Leaving the app: sync shortly, before Android may stop it.
    if (state == AppLifecycleState.paused && agent.integrations.sync?.enabled == true) {
      agent.integrations.syncNow(soon: true).catchError((_) {});
    }
  }

  // Notification ids. 1 is the agent's ongoing notification (AgentService).
  static const _doneId = 11;
  static const _approvalId = 3;
  static const _syncId = 40;

  /// The open chat finished while the app was in the background: say whether it worked, and open that chat on tap.
  void _notifyDone(String preview) {
    if (!_inBackground) return;
    final open = {'action': 'open_chat', 'path': agent.sessionFile};
    final error = agent.lastTurnError;
    if (error != null) {
      agent.client.notify(
        _doneId,
        tr('The agent stopped with an error'),
        error,
        launch: open,
        actions: [
          (label: tr('Try again'), launch: {'action': 'retry', 'path': agent.sessionFile}),
        ],
      );
    } else {
      agent.client.notify(
        _doneId,
        '${tr('The agent is done')}: ${agent.chatTitle}',
        preview.isEmpty ? tr('Tap to see the result') : preview,
        launch: open,
      );
    }
  }

  /// Approvals that arrive while the app is in the background become notifications, gone once answered.
  void _onFeatures() {
    final pending = agent.features.approvals;
    if (pending.length > approvalsSeen && _inBackground) {
      agent.client.notify(
        _approvalId,
        tr('The agent needs your approval'),
        '${pending.last.toolName}: ${pending.last.summary}',
        channel: 'approvals',
        launch: {'action': 'open_chat'},
      );
    }
    if (pending.isEmpty && approvalsSeen > 0) agent.client.cancelNotification(_approvalId).catchError((_) {});
    approvalsSeen = pending.length;
  }

  String? _busyLine;

  /// Keeps the ongoing notification on what the agent is doing (chat and tool).
  void _onAgent() {
    if (!agent.busy) {
      _busyLine = null;
      return;
    }
    final tool = agent.runningTool;
    // With a plan, the step it is on says more than the tool it is running.
    // Only a plan from this turn: an older one may be about something else.
    final todo = agent.todo;
    final plan = todo != null && todo.currentTurn ? todo.plan : null;
    final step = plan == null || plan.finished
        ? null
        : tr('Step {n}/{total}: {step}')
              .replaceAll('{n}', '${plan.currentNumber}')
              .replaceAll('{total}', '${plan.total}')
              .replaceAll('{step}', plan.current?.label ?? '');
    final text = step ?? (tool == null ? tr('Agent is working') : '${tr('Running')} $tool');
    final line = '${agent.chatTitle}|$text';
    if (line == _busyLine) return;
    _busyLine = line;
    agent.client.busyText(title: agent.chatTitle, text: text).catchError((_) {});
  }

  bool _syncWarned = false;

  /// Sync failing again and again (an expired token, a full disk) shouldn't go unnoticed.
  void _onSync() {
    final s = agent.integrations.sync;
    if (s == null) return;
    if (s.failures >= 3 && !_syncWarned) {
      _syncWarned = true;
      agent.client.notify(
        _syncId,
        tr('GitHub sync is failing'),
        tr(s.lastError ?? 'Sync failed; tap for details'),
        channel: 'sync',
        launch: {'action': 'open_sync'},
      );
    } else if (s.failures == 0 && _syncWarned) {
      _syncWarned = false;
      agent.client.cancelNotification(_syncId).catchError((_) {});
    }
  }

  /// Opens the chat a notification points at (the open one when [path] is null).
  Future<void> _openChatAt(String? path) async {
    if (path == agent.sessionFile) {
      // The chat at work, from a notification: shown again even when another chat was on screen.
      agent.leaveView();
    } else if (path != null) {
      final known = (await agent.listSessions()).any((s) => s.path == path);
      if (known && !await agent.openSession(path)) return;
    }
    if (mounted) await openChat(context, agent);
  }

  Future<void> _takeLaunch() async {
    // The floating panel shows the app now: it takes its own launches (panel_screen.dart).
    if (PanelState.instance.isPanel) return;
    final launch = await agent.client.takeLaunch();
    if (launch == null || !mounted) return;
    // Close sheets and pages so the new chat opens on top of home — but
    // never force past a route that refuses to pop. popUntil ignores
    // PopScope vetoes (it would loop on the editor's save prompt), so pop
    // one by one and stop at the first refusal: the editor stays intact
    // underneath, and the new chat simply opens on top of it.
    while (mounted && Navigator.of(context).canPop()) {
      if (!await Navigator.of(context).maybePop()) break;
    }
    switch (launch['action']) {
      case 'new_chat':
        if (mounted) setState(() => _menuOpen = true);
      case 'update':
        if (mounted) await showUpdateSheet(context, agent);
      case 'open_chat':
        await _openChatAt(launch['path'] as String?);
      case 'retry':
        final path = launch['path'] as String?;
        if (path != null && !await agent.openSession(path)) return;
        await agent.retry();
        if (mounted) await openChat(context, agent);
      case 'open_tasks':
        if (mounted) await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TasksScreen(agent: agent)));
      case 'open_sync':
        if (mounted) await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SyncScreen(agent: agent)));
      case 'voice':
        if (!await agent.newSession()) return;
        if (mounted) await openChat(context, agent, listen: true);
      // From the widgets (Fitur 7): a plain chat, the model picker, the usage screen.
      case 'new_plain_chat':
        if (!await agent.newSession(chat: true)) return;
        if (mounted) await openChat(context, agent);
      case 'pick_model':
        if (!mounted) return;
        // The model sheet belongs over the chat, once its page transition has finished: a fixed wait both lagged behind
        // a slow first frame and raced it. The transition is instant when animations are off (MOT-11).
        late final ModalRoute<void> chatRoute;
        unawaited(openChat(context, agent, onRoute: (route) => chatRoute = route));
        await _routeSettled(chatRoute);
        if (mounted && chatRoute.isCurrent) await showModelSheet(context, agent);
      case 'open_usage':
        if (mounted) await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => UsageScreen(agent: agent)));
      // "Tanya GripHub" while the panel may not show over other apps: the selection in a new chat, and the way to the
      // panel offered once, quietly.
      case 'selection':
        final text = (launch['text'] as String? ?? '').trim();
        if (!await agent.newSession(chat: true)) return;
        if (!mounted) return;
        final quoted = text.isEmpty ? null : '${text.split('\n').map((l) => '> $l').join('\n')}\n\n';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('To ask from any app without opening this one, turn on the floating panel.')),
            action: SnackBarAction(
              label: tr('Turn on'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PanelSettingsScreen(agent: agent))),
            ),
          ),
        );
        await openChat(context, agent, prompt: quoted);
      case 'share':
        final files = [
          for (final f in (launch['files'] as List? ?? const []).cast<Map>())
            Attachment(f['path'] as String, f['name'] as String, mime: f['mime'] as String?),
        ];
        if (!await agent.newSession()) return;
        if (mounted) await openChat(context, agent, prompt: launch['text'] as String?, attachments: files);
    }
  }

  /// A coding chat: the sheet asks for its folder (a new project, an existing one, a recent one).
  Future<void> _newChat() async {
    final before = agent.sessionId;
    await showNewChatSheet(context, agent);
    if (mounted && agent.sessionId != before) await openChat(context, agent);
  }

  /// A plain conversation from the "+" menu: one tap, no folder to name.
  Future<void> _startChat() async {
    setState(() => _menuOpen = false);
    final before = agent.sessionId;
    await runWithProgress(context, tr('Starting the chat…'), () => agent.newSession(chat: true));
    if (mounted && agent.sessionId != before) await openChat(context, agent);
  }

  void _startCoding() {
    setState(() => _menuOpen = false);
    _newChat();
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [
      _HomeTab(agent: agent, active: tab == 0, onSeeAll: () => setState(() => tab = 1), onNewChat: _newChat),
      _ChatsTab(agent: agent, selecting: _chatsSelecting),
      SkillsScreen(agent: agent, embedded: true),
      _ProjectsTab(agent: agent, active: tab == 3),
    ];
    // Back from Chats, Skills or Projects goes to Home, as in other apps; only Back from Home leaves the app.
    return PopScope(
      // The menu goes first, whatever tab it is over; one PopScope, so the tab does not also move.
      canPop: tab == 0 && !_menuOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_menuOpen) {
          setState(() => _menuOpen = false);
        } else if (!_chatsSelecting.value) {
          setState(() => tab = 0);
        }
      },
      child: Scaffold(
      extendBody: true,
      // Every tab stays built (scroll positions survive); the active one fades
      // in, the others fade out and stop ticking.
      body: Stack(
        children: [
          for (var i = 0; i < tabs.length; i++)
            _TabLayer(active: i == tab, child: ContentWidth(child: tabs[i])),
          PlusMenuLayer(
            open: _menuOpen,
            onClose: () => setState(() => _menuOpen = false),
            onChat: _startChat,
            onCoding: _startCoding,
          ),
        ],
      ),
      bottomNavigationBar: _NavBar(
        index: tab,
        onTap: (i) => setState(() {
          tab = i;
          _menuOpen = false;
        }),
        onCreate: () => setState(() => _menuOpen = !_menuOpen),
        menuOpen: _menuOpen,
      ),
      ),
    );
  }
}

class _TabLayer extends StatefulWidget {
  const _TabLayer({required this.active, required this.child});
  final bool active;
  final Widget child;

  @override
  State<_TabLayer> createState() => _TabLayerState();
}

class _TabLayerState extends State<_TabLayer> {
  /// True once an inactive tab has finished fading out; only then is it
  /// taken offstage (and its tickers paused), so the fade itself can run.
  late bool hidden = !widget.active;

  @override
  void didUpdateWidget(_TabLayer old) {
    super.didUpdateWidget(old);
    if (widget.active && hidden) setState(() => hidden = false);
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return Offstage(
      offstage: hidden && !active,
      child: TickerMode(
        enabled: active || !hidden,
        child: IgnorePointer(
          ignoring: !active,
          // Top-level destinations only fade, as in ArchiveTune: 250 ms in, 200 ms out, and no slide (a slide says
          // "deeper", which switching tabs is not).
          child: AnimatedOpacity(
            opacity: active ? 1 : 0,
            duration: Motion.of(
              context,
              Duration(milliseconds: active ? SmoothPageTransitions.enterMs : SmoothPageTransitions.exitMs),
            ),
            curve: SmoothPageTransitions.curve,
            onEnd: () {
              if (widget.active || !mounted) return;
              // With animations off the fade has no time, and its end comes while the tree is still being built
              // (setState is not allowed then): a frame later is as good, nothing shows meanwhile.
              if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !widget.active) setState(() => hidden = true);
                });
              } else {
                setState(() => hidden = true);
              }
            },
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Navigation bar: two tabs, a raised create button, two tabs.

class _NavBar extends StatelessWidget {
  const _NavBar({required this.index, required this.onTap, required this.onCreate, required this.menuOpen});
  final int index;
  final void Function(int) onTap;
  final VoidCallback onCreate;
  final bool menuOpen;

  static const _items = [
    (LucideIcons.house, 'Home'),
    (LucideIcons.messagesSquare, 'Chats'),
    // The same icons the Settings rows and project tiles use for these.
    (LucideIcons.puzzle, 'Skills'),
    (LucideIcons.folders, 'Projects'),
  ];

  static double _side(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    return w > 600 ? (w - 564) / 2 : 18;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    Widget item(int i) =>
        _NavItem(icon: _items[i].$1, label: tr(_items[i].$2), selected: i == index, onTap: () => onTap(i));
    return SafeArea(
      top: false,
      child: SizedBox(
        height: 96,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.bottomCenter,
          children: [
            Positioned(
              // A bar the width of a tablet is a long reach between its tabs: it stays phone-sized, centred.
              left: _side(context),
              right: _side(context),
              bottom: 12,
              child: Container(
                height: 68,
                decoration: BoxDecoration(
                  color: p.nav,
                  borderRadius: BorderRadius.circular(Radii.pill),
                  boxShadow: [
                    // A soft lift; the dark-mode strength reads as a grey slab on white.
                    BoxShadow(
                      color: Colors.black.withValues(alpha: Theme.of(context).brightness == Brightness.light ? 0.10 : 0.22),
                      blurRadius: 26,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    // On a 320 dp screen two 52 dp tabs don't fit beside the create button: they give way to 48.
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [Flexible(child: item(0)), Flexible(child: item(1))],
                      ),
                    ),
                    const SizedBox(width: 76), // room for the create button
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [Flexible(child: item(2)), Flexible(child: item(3))],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(bottom: 30, child: _CreateButton(onTap: onCreate, open: menuOpen)),
          ],
        ),
      ),
    );
  }
}

/// A tab icon; the selected one sits in a white circle that pops in.
class _NavItem extends StatefulWidget {
  const _NavItem({required this.icon, required this.label, required this.selected, required this.onTap});
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool pressed = false;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF111113);
    final selected = widget.selected;
    // Icon-only bar: a long press names the tab (the label also reaches screen readers).
    return Tooltip(
      message: widget.label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: selected,
        label: widget.label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => pressed = true),
          onTapCancel: () => setState(() => pressed = false),
          onTapUp: (_) {
            setState(() => pressed = false);
            HapticFeedback.selectionClick();
            widget.onTap();
          },
          child: SizedBox.square(
            dimension: 52,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // The white disc grows in with a little overshoot.
                AnimatedScale(
                  scale: selected ? 1 : 0,
                  duration: Motion.of(context, const Duration(milliseconds: 380)),
                  curve: selected ? Curves.easeOutBack : Curves.easeInCubic,
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                  ),
                ),
                AnimatedScale(
                  scale: pressed ? 0.8 : (selected ? 1.08 : 1),
                  duration: Motion.of(context, const Duration(milliseconds: 220)),
                  curve: Curves.easeOutBack,
                  child: TweenAnimationBuilder<Color?>(
                    tween: ColorTween(end: selected ? ink : Colors.white.withValues(alpha: 0.78)),
                    duration: Motion.of(context, const Duration(milliseconds: 220)),
                    builder: (context, color, _) => Icon(widget.icon, size: 21, color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The raised round "new chat" button in the middle of the bar.
class _CreateButton extends StatefulWidget {
  const _CreateButton({required this.onTap, required this.open});
  final VoidCallback onTap;

  /// The menu is out: the plus has turned into a cross.
  final bool open;

  @override
  State<_CreateButton> createState() => _CreateButtonState();
}

class _CreateButtonState extends State<_CreateButton> {
  bool pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      expanded: widget.open,
      label: tr('New chat'),
      child: GestureDetector(
        onTapDown: (_) => setState(() => pressed = true),
        onTapCancel: () => setState(() => pressed = false),
        onTapUp: (_) {
          HapticFeedback.mediumImpact();
          setState(() => pressed = false);
          widget.onTap();
        },
        child: AnimatedScale(
          scale: pressed ? 0.9 : 1,
          duration: Motion.of(context, const Duration(milliseconds: 160)),
          curve: Curves.easeOutBack,
          child: Container(
            width: 66,
            height: 66,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.accent,
              border: Border.all(color: p.bg, width: 5),
              boxShadow: [
                BoxShadow(color: p.accent.withValues(alpha: 0.45), blurRadius: 22, offset: const Offset(0, 8)),
              ],
            ),
            child: AnimatedRotation(
              // An eighth of a turn makes the plus a cross.
              turns: widget.open ? 0.125 : 0,
              duration: Motion.of(context, const Duration(milliseconds: 420)),
              curve: Curves.easeOutBack,
              child: Icon(LucideIcons.plus, size: 28, color: p.onAccent),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Home

class _Quick {
  const _Quick(
    this.title,
    this.blurb,
    this.icon,
    this.color,
    this.category,
    this.art, {
    this.prompt,
    this.clone = false,
    this.openImages = false,
  });
  final String title;

  /// One line under the title: what you get.
  final String blurb;

  /// Storyset illustration shown on the card.
  final String art;
  final IconData icon;
  final Color color;
  final String category;
  final String? prompt;
  final bool clone;
  final bool openImages;
}

/// Category chips over the quick starts: id -> label.
const _categories = {'All': 'All types', 'Build': 'Make', 'Code': 'Code', 'Ops': 'Deploy & automate'};

const _quick = [
  _Quick(
    'Build a web app',
    'A site or app, ready to deploy',
    LucideIcons.layoutTemplate,
    Color(0xFFFF7A1A),
    'Build',
    'projects',
    prompt: 'Build me a polished, mobile-first web app: ',
  ),
  _Quick(
    'Generate an image',
    'Logos, mockups, illustrations',
    LucideIcons.image,
    Color(0xFFEC4899),
    'Build',
    'ai',
    openImages: true,
  ),
  _Quick(
    'Design a modern UI',
    'A polished screen from a description',
    LucideIcons.palette,
    Color(0xFF14B8A6),
    'Build',
    'design',
    prompt: 'Using the ui-designer skill, design and build a modern screen for: ',
  ),
  _Quick(
    'Chat with the smartest agent',
    'Ask, plan or brainstorm',
    LucideIcons.sparkles,
    Color(0xFF7C5CFC),
    'Code',
    'chat',
  ),
  _Quick(
    'Clone a GitHub repo',
    'Pick up an existing project',
    SimpleIcons.github,
    Color(0xFF475569),
    'Code',
    'git',
    clone: true,
  ),
  _Quick(
    'Fix a bug',
    'Find the cause and patch it',
    LucideIcons.bug,
    Color(0xFFEF4444),
    'Code',
    'bug',
    prompt: 'Help me find and fix this bug: ',
  ),
  _Quick(
    'Python in Linux',
    'Scripts in a real Linux container',
    SimpleIcons.python,
    Color(0xFF3B82F6),
    'Code',
    'python',
    prompt: 'Set up a Python project in the Linux container and write a script that ',
  ),
  _Quick(
    'Deploy a site',
    'Get a live URL in minutes',
    LucideIcons.rocket,
    Color(0xFF0EA5E9),
    'Ops',
    'launch',
    prompt: 'Deploy this project and give me the live URL. Project: ',
  ),
  _Quick(
    'Automate a task',
    'A script that does it for you',
    LucideIcons.zap,
    Color(0xFFF59E0B),
    'Ops',
    'automate',
    prompt: 'Write a script that automates: ',
  ),
];

class _HomeTab extends StatefulWidget {
  const _HomeTab({required this.agent, required this.active, required this.onSeeAll, required this.onNewChat});
  final AgentController agent;
  final bool active;
  final VoidCallback onSeeAll;
  final VoidCallback onNewChat;

  @override
  State<_HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<_HomeTab> with BusyActions {
  String category = 'All';
  late Future<List<SessionSummary>> recent = widget.agent.listSessions();

  AgentController get agent => widget.agent;

  void _refresh() => setState(() {
    recent = agent.listSessions();
  });

  Future<void> _run(_Quick q) async {
    if (busy()) return;
    if (q.prompt != null) return _startQuick(q);
    if (q.openImages) {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ImageGenScreen(agent: agent)));
      _refresh();
      return;
    }
    if (q.clone) {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReposScreen(agent: agent)));
      _refresh();
      return;
    }
    widget.onNewChat();
  }

  /// A quick start: its own project folder and a chat in it, with a spinner on the card until the chat opens.
  Future<void> _startQuick(_Quick q) async {
    final opened = await runBusy(q.title, () async {
      try {
        return await _prepareQuick(q);
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
        return null;
      }
    });
    if (opened == null || !mounted) return;
    final fs = agent.fs;
    await openChat(context, agent, prompt: tr(q.prompt!));
    // Backed out without sending anything: don't leave an empty project behind.
    if (agent.cwd == opened &&
        agent.entries.isEmpty &&
        await fs.exists(opened).catchError((_) => false) &&
        (await fs.list(opened).catchError((_) => <FsEntry>[])).isEmpty) {
      await fs.delete(opened).catchError((_) {});
      try {
        await agent.newSession();
      } catch (_) {}
    }
    _refresh();
  }

  /// Makes the quick start's folder and its chat; the folder, or null when no chat came of it.
  Future<String?> _prepareQuick(_Quick q) async {
    // Each quick start gets its own project folder.
    final ws = agent.info['workspace'] as String? ?? '';
    final slug = q.title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
    final n = DateTime.now();
    // This phone's workspace, or the server's (server_agent.md, phase 5).
    final fs = agent.fs;
    final dir = joinPath(ws, '$slug-${n.month}${n.day}-${n.hour}${n.minute.toString().padLeft(2, '0')}');
    await fs.mkdir(dir);
    if (!await agent.newSession(dir: dir)) {
      await fs.delete(dir).catchError((_) {});
      return null;
    }
    return dir;
  }

  @override
  Widget build(BuildContext context) {
    // An inactive tab keeps its built content, but does not listen: streaming must not rebuild it (PERF-04). The
    // ListenableBuilder stays in the tree either way so switching tabs does not recreate the body's scrollable.
    return ListenableBuilder(
      listenable: widget.active ? Listenable.merge([agent, agent.integrations, agent.features]) : _none,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    final gh = agent.integrations.github;
    final running = agent.features.runs.where((r) => r.active).length;
    final name = (gh?.name ?? gh?.login ?? tr('friend')).split(' ').first;
    final quick = _quick.where((q) => category == 'All' || q.category == category).toList();
    return SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 130),
              children: [
                Row(
                  children: [
                    _CircleButton(
                      icon: LucideIcons.alignLeft,
                      label: tr('Settings'),
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsHub(agent: agent)));
                        _refresh();
                      },
                    ),
                    const Spacer(),
                    Badge(
                      isLabelVisible: running > 0,
                      label: Text('$running'),
                      backgroundColor: p.accent,
                      child: _CircleButton(
                        icon: LucideIcons.listTodo,
                        label: tr('Tasks'),
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => TasksScreen(agent: agent))),
                      ),
                    ),
                    const SizedBox(width: 6),
                    // Signed out: a person icon, not initials made from the app name ("GA").
                    if (gh == null)
                      _CircleButton(
                        icon: LucideIcons.userRound,
                        label: tr('Accounts & servers'),
                        onTap: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountsScreen(agent: agent))),
                      )
                    else
                      Semantics(
                        button: true,
                        label: tr('Accounts & servers'),
                        child: TapTarget(
                          onTap: () =>
                              Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountsScreen(agent: agent))),
                          child: Avatar(name: gh.name ?? gh.login, url: gh.avatarUrl, size: 44),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 26),
                Text('${tr('Hello,')}\n$name', style: text.displayMedium),
                const SizedBox(height: 8),
                Text(
                  agent.hasModel ? tr('What should we build today?') : tr('Connect a model to get started.'),
                  style: text.bodyLarge?.copyWith(color: p.muted),
                ),
                if (!agent.hasModel) ...[const SizedBox(height: 18), _ConnectCard(agent: agent)],
                const SizedBox(height: 22),
                // Sized by its chips (a fixed height clipped them at larger text sizes).
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final MapEntry(key: c, value: label) in _categories.entries)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _PillChip(
                            label: tr(label),
                            selected: category == c,
                            onTap: () => setState(() => category = c),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  // Art and padding are fixed; the title and blurb grow with the text size.
                  height: 132 + MediaQuery.textScalerOf(context).scale(112),
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    itemCount: quick.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (context, i) =>
                        _QuickCard(q: quick[i], busy: busy(quick[i].title), onTap: () => _run(quick[i])),
                  ),
                ),
                const SizedBox(height: 30),
                Row(
                  children: [
                    Expanded(child: Text(tr('Recent'), style: text.titleLarge)),
                    TextButton(
                      onPressed: widget.onSeeAll,
                      style: TextButton.styleFrom(foregroundColor: context.palette.accentText),
                      child: Text(tr('See all')),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                FutureBuilder<List<SessionSummary>>(
                  future: recent,
                  builder: (context, snap) {
                    final list = (snap.data ?? const <SessionSummary>[])
                        .where((s) => s.messageCount > 0)
                        .take(5)
                        .toList();
                    // A list that could not be read says so, with a retry (it stayed blank).
                    if (snap.hasError) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: ErrorNotice(error: snap.error, onRetry: _refresh),
                      );
                    }
                    if (!snap.hasData) return const SizedBox(height: 60);
                    if (list.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(tr('Your chats will show up here.'), style: text.bodySmall),
                      );
                    }
                    return Column(
                      children: [
                        for (final s in list)
                          _SessionRow(
                            session: s,
                            workspace: agent.info['workspace'] as String? ?? '',
                            busy: agent.switchingTo == s.path,
                            finished: agent.finishedUnseen.contains(s.path),
                            onTap: () async {
                              if (!await agent.openSession(s.path)) return;
                              if (context.mounted) await openChat(context, agent);
                              _refresh();
                            },
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        );
  }
}

/// Shown until a model provider is connected.
class _ConnectCard extends StatelessWidget {
  const _ConnectCard({required this.agent});
  final AgentController agent;

  @override
  Widget build(BuildContext context) {
    // A near-black card on the light theme; on the dark one that was the page's own colour (0xFF111113 on 0xFF0B0B0D),
    // so it gets a lighter fill and an edge there.
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: dark ? connectCardDark : const Color(0xFF111113),
        borderRadius: BorderRadius.circular(Radii.xl),
        border: dark ? Border.all(color: Colors.white.withValues(alpha: 0.14)) : null,
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('Connect GripHub'),
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                ),
              ),
              const SizedBox(width: 12),
              // In its own tile, like the quick-start cards, so it never sits on the text.
              const SizedBox.square(
                dimension: 84,
                child: MeshArt(
                  seed: 'connect',
                  radius: 22,
                  child: Padding(padding: EdgeInsets.all(6), child: Illustration('connect', height: 72)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            tr('Add your GripHub Router API key and get Claude, GPT, Gemini, DeepSeek and more \u2014 all through GripHub.'),
            style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF111113),
              minimumSize: const Size(0, Sizes.touch),
            ),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsScreen(agent: agent))),
            child: Text(tr('Add API key')),
          ),
        ],
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({required this.icon, required this.onTap, required this.label});
  final IconData icon;
  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      label: label,
      child: TapTarget(
        onTap: onTap,
        child: Material(
          color: p.surface,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox.square(dimension: 44, child: Icon(icon, size: 20, color: p.text)),
          ),
        ),
      ),
    );
  }
}

class _PillChip extends StatelessWidget {
  const _PillChip({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    // A 48 dp touch box around the 38 dp pill it draws.
    return Semantics(
      button: true,
      selected: selected,
      child: TapTarget(
        onTap: onTap,
        child: Material(
          color: selected ? p.text : Colors.transparent,
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              child: Text(
                label,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: selected ? p.inverse : p.muted),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickCard extends StatelessWidget {
  const _QuickCard({required this.q, required this.onTap, this.busy = false});
  final _Quick q;
  final VoidCallback onTap;

  /// Its folder and chat are being made.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      width: 164,
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(Radii.xl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 122,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: MeshArt(
                          seed: q.title,
                          radius: 19,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
                            child: Center(child: Illustration(q.art, height: 112)),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 10,
                        bottom: -18,
                        child: RingBadge(icon: q.icon, color: q.color),
                      ),
                      if (busy)
                        const Positioned(top: 10, right: 10, child: BusySpinner()),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 24, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          child: Text(
                            tr(q.title),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.3),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Flexible(
                          child: Text(
                            tr(q.blurb),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, height: 1.3, color: p.muted),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.session,
    required this.workspace,
    required this.onTap,
    this.match,
    this.onLongPress,
    this.selected,
    this.busy = false,
    this.finished = false,
  });
  final SessionSummary session;

  /// The line of the chat that matched the search, when the match was inside its messages (host session_search).
  final String? match;

  /// The agent finished in this chat while another chat was on screen, and it was not opened since (Fitur 8).
  final bool finished;
  final String workspace;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// This chat is being opened (the app waits on the host): a spinner instead of its time.
  final bool busy;

  /// Non-null in selection mode: whether this chat is picked.
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    final folder = sessionFolder(session.cwd, workspace);
    final chat = session.isChat;
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.lg),
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 52,
              child: MeshArt(
                seed: session.id,
                radius: 16,
                child: Center(
                  child: Icon(
                    chat
                        ? LucideIcons.messageCircle
                        : folder != null
                        ? LucideIcons.folderGit2
                        : LucideIcons.messageSquare,
                    size: 20,
                    color: MeshArt.inkFor(session.id),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(session.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall),
                  const SizedBox(height: 3),
                  Text(
                    // A plain conversation has no folder; a coding chat names its project, or the workspace it works in
                    // (the old "Quick chat": a coding chat too, so not to be read as one of the plain ones). A search
                    // hit inside the messages says that line instead, so it is clear why the chat is listed.
                    match ?? (chat ? tr('Chat') : folder ?? tr('Workspace')),
                    maxLines: match == null ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontFamily: match == null && !chat && folder != null ? mono : null, fontSize: 12, color: p.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (busy)
              const BusySpinner()
            else if (selected != null)
              Icon(
                selected! ? LucideIcons.circleCheck : LucideIcons.circle,
                size: 22,
                color: selected! ? p.danger : p.faint,
              )
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (finished) ...[
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                    Text(tr('Done'), style: TextStyle(fontSize: 11.5, color: p.accentText)),
                    const SizedBox(width: 6),
                  ],
                  Text(formatAgo(session.modified), style: TextStyle(fontSize: 11.5, color: p.faint)),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// (Relative times now come from the shared formatAgo in i18n.dart.)

// ---------------------------------------------------------------------------
// Chats

class _ChatsTab extends StatefulWidget {
  const _ChatsTab({required this.agent, this.selecting});
  final AgentController agent;

  /// Told whether chats are being picked, so Home's Back leaves that first.
  final ValueNotifier<bool>? selecting;

  @override
  State<_ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends State<_ChatsTab> {
  late Future<List<SessionSummary>> sessions = widget.agent.listSessions();
  String query = '';

  /// Chats whose words matched [query], by path, with the line that matched. Titles and folders are filtered on the
  /// phone; what is inside the messages comes from the host (session_search) a moment after typing stops.
  Map<String, String> _matches = const {};
  Timer? _search;
  int _searchAsk = 0;

  /// Which chats the list shows: 'all', 'chat' (plain conversations) or 'coding'.
  String _kind = 'all';

  /// Kept by the tab: the list builds its rows lazily, and a search field rebuilt from nothing would lose its text.
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    _search?.cancel();
    super.dispose();
  }

  void _searchChanged(String v) {
    _search?.cancel();
    final ask = ++_searchAsk;
    setState(() {
      query = v;
      // A hit from the last query is not a hit for this one: rows would show a snippet that no longer matches.
      if (_matches.isNotEmpty) _matches = const {};
    });
    final q = v.trim();
    if (q.length < 2) return;
    _search = Timer(const Duration(milliseconds: 250), () async {
      List<({String path, String snippet})> found;
      try {
        found = await agent.features.searchSessions(q);
      } catch (_) {
        found = const [];
      }
      if (!mounted || ask != _searchAsk) return;
      setState(() => _matches = {for (final f in found) f.path: f.snippet});
    });
  }

  /// Paths of chats picked for deleting; selection mode is on while it is not empty.
  final _selected = <String>{};

  AgentController get agent => widget.agent;

  void _reload() => setState(() {
    sessions = agent.listSessions();
  });

  Future<void> _menu(SessionSummary s) async {
    final action = await showAppSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: SettingsGroup(
            children: [
              SettingsRow(
                icon: LucideIcons.pencil,
                color: context.palette.accentAlt,
                title: tr('Rename'),
                onTap: () => Navigator.pop(context, 'rename'),
              ),
              SettingsRow(
                icon: LucideIcons.squareCheck,
                color: context.palette.muted,
                title: tr('Select'),
                subtitle: tr('Pick several chats to delete at once'),
                onTap: () => Navigator.pop(context, 'select'),
              ),
              SettingsRow(
                icon: LucideIcons.trash2,
                color: context.palette.danger,
                title: tr('Delete'),
                destructive: true,
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      final controller = TextEditingController(text: s.name ?? s.title);
      final name = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(tr('Rename chat')),
          content: TextField(controller: controller, autofocus: true, onSubmitted: (v) => Navigator.pop(context, v)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(tr('Save'))),
          ],
        ),
      );
      controller.dispose();
      if (name != null && name.trim().isNotEmpty) await agent.renameSession(s.path, name.trim());
    } else if (action == 'select') {
      setState(() => _selected.add(s.path));
      return;
    } else if (action == 'delete') {
      if (!await deleteChats(context, agent, [s])) return;
    }
    _reload();
  }

  void _toggle(SessionSummary s) =>
      setState(() => _selected.contains(s.path) ? _selected.remove(s.path) : _selected.add(s.path));

  Future<void> _deleteSelected(List<SessionSummary> visible) async {
    final chosen = visible.where((s) => _selected.contains(s.path)).toList();
    if (!await deleteChats(context, agent, chosen)) return;
    setState(_selected.clear);
    _reload();
  }

  Widget _selectionBar(List<SessionSummary> visible) {
    final p = context.palette;
    final count = visible.where((s) => _selected.contains(s.path)).length;
    final allChosen = count == visible.length;
    return Row(
      children: [
        IconButton(
          tooltip: tr('Cancel'),
          onPressed: () => setState(_selected.clear),
          icon: const Icon(LucideIcons.x, size: 20),
        ),
        Expanded(child: Text('$count ${tr('selected')}', style: Theme.of(context).textTheme.titleMedium)),
        TextButton(
          onPressed: () => setState(() => allChosen ? _selected.clear() : _selected.addAll(visible.map((s) => s.path))),
          child: Text(allChosen ? tr('Select none') : tr('Select all')),
        ),
        IconButton(
          tooltip: tr('Delete'),
          onPressed: count == 0 ? null : () => _deleteSelected(visible),
          icon: Icon(LucideIcons.trash2, size: 20, color: count == 0 ? p.faint : p.danger),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final ws = agent.info['workspace'] as String? ?? '';
    return SafeArea(
      bottom: false,
      child: FutureBuilder<List<SessionSummary>>(
        future: sessions,
        builder: (context, snap) {
          final q = query.toLowerCase();
          final talked = (snap.data ?? const <SessionSummary>[]).where((s) => s.messageCount > 0).toList();
          // Only once there is a plain conversation to tell apart: until then every chat is a coding chat.
          final mixed = talked.any((s) => s.isChat);
          final kind = mixed ? _kind : 'all';
          final all = talked
              .where((s) => kind == 'all' || s.isChat == (kind == 'chat'))
              .where((s) => q.isEmpty || s.title.toLowerCase().contains(q) || s.cwd.toLowerCase().contains(q) || _matches.containsKey(s.path))
              .toList();
          final groups = <String, List<SessionSummary>>{};
          for (final s in all) {
            groups.putIfAbsent(_bucket(s.modified), () => []).add(s);
          }
          final selecting = _selected.isNotEmpty;
          final told = widget.selecting;
          if (told != null && told.value != selecting) WidgetsBinding.instance.addPostFrameCallback((_) => told.value = selecting);
          return PopScope(
            // Back leaves selection mode first.
            canPop: !selecting,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) setState(_selected.clear);
            },
            // Only what is on screen is built, and the rows are not rebuilt every time the agent reports (about 30 times
            // a second while it streams): the list listens for the one thing a row shows from it, the chat being opened.
            child: _OnSwitching(
              agent: agent,
              builder: (context, switchingTo) {
                final rows = <Widget Function(BuildContext)>[
                  (_) => selecting
                      // At least the title's height (no jump between the two), and room for 48 dp buttons at any text size.
                      ? ConstrainedBox(
                          constraints: BoxConstraints(minHeight: text.displaySmall!.fontSize! * 1.25),
                          child: _selectionBar(all),
                        )
                      : Text(tr('Chats'), style: text.displaySmall),
                  (_) => const SizedBox(height: 16),
                  (_) => TextField(
                    controller: _query,
                    onChanged: _searchChanged,
                    decoration: InputDecoration(
                      hintText: tr('Search anything'),
                      prefixIcon: const Icon(LucideIcons.search, size: 18),
                    ),
                  ),
                  if (mixed) ...[
                    (_) => const SizedBox(height: 12),
                    (_) => PillSegments<String>(
                      value: kind,
                      options: {'all': tr('All'), 'chat': tr('Chat'), 'coding': tr('Coding')},
                      icons: const {'chat': LucideIcons.messageCircle, 'coding': LucideIcons.code},
                      onChanged: (v) => setState(() => _kind = v),
                    ),
                  ],
                  // A list that could not be read says so, with a retry (it spun forever).
                  if (snap.hasError)
                    (_) => Padding(
                      padding: const EdgeInsets.all(24),
                      child: ErrorNotice(error: snap.error, onRetry: _reload, center: true),
                    )
                  else if (!snap.hasData)
                    (_) => const Padding(
                      padding: EdgeInsets.all(40),
                      child: Center(child: BusySpinner.page()),
                    )
                  else if (all.isEmpty)
                    (_) => Padding(
                      padding: const EdgeInsets.only(top: 40),
                      child: Column(
                        children: [
                          if (q.isEmpty && kind == 'all') const Illustration('chat', height: 200),
                          const SizedBox(height: 12),
                          Text(
                            tr(q.isEmpty && kind == 'all' ? 'No chats yet. Tap + to start one.' : 'Nothing matches.'),
                            style: text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  for (final e in groups.entries) ...[
                    (_) => SectionLabel(tr(e.key), padding: const EdgeInsets.fromLTRB(2, 22, 2, 4)),
                    for (final s in e.value)
                      (context) => _SessionRow(
                        session: s,
                        workspace: ws,
                        match: _matches[s.path],
                        selected: selecting ? _selected.contains(s.path) : null,
                        busy: switchingTo == s.path,
                        finished: widget.agent.finishedUnseen.contains(s.path),
                        onLongPress: () => selecting ? _toggle(s) : _menu(s),
                        onTap: () async {
                          if (selecting) return _toggle(s);
                          if (!await agent.openSession(s.path)) return;
                          if (context.mounted) await openChat(context, agent);
                          _reload();
                        },
                      ),
                  ],
                ];
                return RefreshIndicator(
                  onRefresh: () async => _reload(),
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 130),
                    itemCount: rows.length,
                    itemBuilder: (context, i) => rows[i](context),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  static String _bucket(DateTime t) {
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (days <= 0) return 'Today';
    if (days == 1) return 'Yesterday';
    if (days < 7) return 'This week';
    if (days < 30) return 'This month';
    return 'Older';
  }
}

// ---------------------------------------------------------------------------
// Projects

class _ProjectsTab extends StatefulWidget {
  const _ProjectsTab({required this.agent, required this.active});
  final AgentController agent;
  final bool active;

  @override
  State<_ProjectsTab> createState() => _ProjectsTabState();
}

class _ProjectsTabState extends State<_ProjectsTab> {
  String query = '';

  /// Folders outside the workspace that a coding chat was opened in, newest first (FUNC-B-07).
  List<ProjectInfo> _external = const [];

  /// Why the last refresh failed. The list is a refresh away from being right; an empty state would say "no projects",
  /// which is not what an unreachable host means.
  Object? _error;

  AgentController get agent => widget.agent;
  Integrations get it => agent.integrations;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(_ProjectsTab old) {
    super.didUpdateWidget(old);
    // A chat may have been opened in a folder outside the workspace since this tab was last looked at.
    if (widget.active && !old.active) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (mounted && _error != null) setState(() => _error = null);
    try {
      await it.refreshProjects();
    } catch (e) {
      if (mounted) setState(() => _error = e);
      return;
    }
    try {
      final external = await externalProjects(agent);
      if (mounted) setState(() => _external = external);
    } catch (_) {
      // Offline or an older host: the workspace projects still show.
    }
  }

  /// Whether [project] is inside the workspace; a folder opened from elsewhere is not ours to delete as a project.
  bool _inWorkspace(ProjectInfo project) {
    final workspace = agent.info['workspace'] as String? ?? '';
    return workspace.isNotEmpty && (project.path == workspace || project.path.startsWith('$workspace/'));
  }

  /// The project being opened, from the tap until its chat is on screen (finding its latest chat is a round trip too).
  String? _opening;

  Future<void> _open(ProjectInfo project) async {
    if (_opening != null || agent.switchingTo != null) return;
    setState(() => _opening = project.path);
    try {
      final sessions = await agent.listSessions();
      final latest = sessions.where((s) => s.cwd == project.path && s.messageCount > 0).firstOrNull;
      if (latest != null) {
        if (!await agent.openSession(latest.path)) return;
      } else {
        if (!await agent.newSession(dir: project.path)) return;
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
      return;
    } finally {
      if (mounted) setState(() => _opening = null);
    }
    if (mounted) await openChat(context, agent);
  }

  Future<void> _projectMenu(ProjectInfo project) async {
    final action = await showAppSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                child: Text(project.name, style: Theme.of(context).textTheme.titleMedium),
              ),
              SettingsGroup(
                children: [
                  SettingsRow(
                    icon: LucideIcons.messageSquare,
                    color: context.palette.accentAlt,
                    title: tr('Open'),
                    onTap: () => Navigator.pop(context, 'open'),
                  ),
                  if (_inWorkspace(project))
                    SettingsRow(
                      icon: LucideIcons.trash2,
                      color: context.palette.danger,
                      title: tr('Delete project'),
                      subtitle: tr('Removes the folder from this phone'),
                      destructive: true,
                      onTap: () => Navigator.pop(context, 'delete'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'open') await _open(project);
    if (action == 'delete' && mounted) await deleteProjectFlow(context, agent, project);
  }

  @override
  Widget build(BuildContext context) {
    // An inactive tab keeps its built content, but does not listen: streaming must not rebuild it (PERF-04). The
    // ListenableBuilder stays in the tree either way so switching tabs does not recreate the body's scrollable.
    return ListenableBuilder(
      listenable: widget.active ? Listenable.merge([it, agent]) : _none,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    // Sessions opened in a folder outside the workspace still belong here as projects (FUNC-B-07).
    final seen = <String>{};
    final projects = <ProjectInfo>[
      for (final pr in [..._external, ...it.projects])
        if (seen.add(pr.path) && (query.isEmpty || pr.name.toLowerCase().contains(query))) pr,
    ];
    return SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  sliver: SliverList.list(
                    children: [
                      Text(tr('Projects'), style: text.displaySmall),
                      const SizedBox(height: 16),
                      TextField(
                        onChanged: (v) => setState(() {
                          query = v.toLowerCase();
                        }),
                        decoration: InputDecoration(
                          hintText: tr('Search projects'),
                          prefixIcon: const Icon(LucideIcons.search, size: 18),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                await Navigator.of(context)
                                    .push(MaterialPageRoute(builder: (_) => ReposScreen(agent: agent)));
                                it.refreshProjects();
                              },
                              icon: const Icon(SimpleIcons.github, size: 16),
                              label: Text(tr('Clone repo')),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final dir = await FolderPicker.pick(context, agent);
                                if (dir == null) return;
                                if (!await agent.newSession(dir: dir)) return;
                                if (context.mounted) await openChat(context, agent);
                              },
                              icon: const Icon(LucideIcons.folderOpen, size: 16),
                              label: Text(tr('Open folder')),
                            ),
                          ),
                        ],
                      ),
                      if (projects.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            tr('Long-press a project to open or delete it.'),
                            style: text.bodySmall?.copyWith(color: p.muted),
                          ),
                        ),
                      const SizedBox(height: 20),
                    ],
                  ),
                ),
                if (_error != null && projects.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: ErrorNotice(error: _error, onRetry: _refresh, center: true),
                    ),
                  )
                else if (projects.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Column(
                        children: [
                          const Illustration('projects', height: 200),
                          const SizedBox(height: 12),
                          Text(tr('Projects you create or clone appear here.'), style: text.bodySmall),
                        ],
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 130),
                    sliver: SliverGrid.builder(
                      // Two tiles across on a phone, more on a wider screen, instead of two huge ones.
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 230,
                        mainAxisSpacing: 18,
                        crossAxisSpacing: 14,
                        childAspectRatio: 0.82,
                      ),
                      itemCount: projects.length,
                      itemBuilder: (context, i) {
                        final pr = projects[i];
                        return GestureDetector(
                          onTap: () => _open(pr),
                          onLongPress: () => _projectMenu(pr),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: MeshArt(
                                  seed: pr.name,
                                  radius: 22,
                                  child: Stack(
                                    children: [
                                      Center(
                                        child: _opening == pr.path
                                            ? BusySpinner(size: 28, color: MeshArt.inkFor(pr.name))
                                            : Icon(
                                                pr.isGit ? LucideIcons.folderGit2 : LucideIcons.folder,
                                                size: 44,
                                                color: MeshArt.inkFor(pr.name),
                                              ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: Align(
                                          alignment: Alignment.topRight,
                                          child: pr.isGit
                                              ? Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                  decoration: BoxDecoration(
                                                    color: Colors.white.withValues(alpha: 0.85),
                                                    borderRadius: BorderRadius.circular(Radii.pill),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      const Icon(
                                                        LucideIcons.gitBranch,
                                                        size: 11,
                                                        color: Color(0xFF111113),
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        pr.branch ?? 'git',
                                                        style: const TextStyle(
                                                          fontSize: 10.5,
                                                          fontWeight: FontWeight.w600,
                                                          color: Color(0xFF111113),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                )
                                              : null,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(pr.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall),
                              const SizedBox(height: 2),
                              Text(
                                pr.githubSlug ?? tr(pr.dirty ? 'uncommitted changes' : 'local folder'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11.5, color: p.muted),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
  }
}

/// Rebuilds [builder] when the chat being opened changes, and not on the agent's other reports.
class _OnSwitching extends StatefulWidget {
  const _OnSwitching({required this.agent, required this.builder});
  final AgentController agent;
  final Widget Function(BuildContext context, String? switchingTo) builder;

  @override
  State<_OnSwitching> createState() => _OnSwitchingState();
}

class _OnSwitchingState extends State<_OnSwitching> {
  late String? _switching = widget.agent.switchingTo;

  void _changed() {
    if (widget.agent.switchingTo != _switching) setState(() => _switching = widget.agent.switchingTo);
  }

  @override
  void initState() {
    super.initState();
    widget.agent.addListener(_changed);
  }

  @override
  void dispose() {
    widget.agent.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _switching);
}

/// The connect card's fill on the dark theme: set apart from the page, with room for its white text.
const connectCardDark = Color(0xFF26262C);
