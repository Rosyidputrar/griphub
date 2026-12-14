import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent/agent_controller.dart';
import 'griphub_screen.dart';
import 'kit.dart';
import 'i18n.dart';
import 'theme.dart';

/// Models & providers for this build: GripHub Router is the only provider,
/// so this screen is a status card plus the environment details.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.agent});
  final AgentController agent;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  void initState() {
    super.initState();
    widget.agent.refreshProviders();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: widget.agent,
      builder: (context, _) {
        final agent = widget.agent;
        final grip = agent.providers.where((x) => x.id == 'griphub').firstOrNull;
        final connected = grip?.configured == true;
        return Scaffold(
          appBar: AppBar(
            title: Text(tr('Models & providers')),
          ),
          body: ContentWidth(child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              SectionLabel(tr('Provider')),
              SurfaceCard(
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute<bool>(builder: (_) => GripHubScreen(agent: agent))),
                child: Row(
                  children: [
                    const LogoMark(size: 44),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('GripHub Router', style: text.titleSmall),
                          const SizedBox(height: 2),
                          Text(
                            // The connection is a status, not a second widget in the row: a Pill beside the chevron
                            // left the provider's name about 60 dp on a 320 dp phone at 1.3x.
                            connected
                                ? '${tr('Connected')} · ${grip!.modelCount} ${tr('models available')}'
                                : tr('Not connected'),
                            style: text.bodySmall?.copyWith(color: connected ? p.success : p.muted),
                          ),
                        ],
                      ),
                    ),
                    Icon(LucideIcons.chevronRight, size: 18, color: p.faint),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 0, 0),
                child: Text(
                  tr(
                    'This build only connects to GripHub Router. One API key unlocks every model it serves.',
                  ),
                  style: text.bodySmall?.copyWith(color: p.muted),
                ),
              ),
              SectionLabel(tr('Environment')),
              _InfoRow(tr('Agent engine (pi)'), agent.info['version']?.toString() ?? '—'),
              _InfoRow('Node.js', agent.info['node']?.toString() ?? '—'),
              _InfoRow('Workspace', agent.info['workspace']?.toString() ?? '—', monospace: true),
              _InfoRow('Agent directory', agent.info['agentDir']?.toString() ?? '—', monospace: true),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 16, 0, 0),
                child: OutlinedButton(onPressed: agent.busy ? null : agent.restart, child: Text(tr('Restart agent'))),
              ),
            ],
          )),
        );
      },
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value, {this.monospace = false});
  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr(label), style: text.labelMedium),
          const SizedBox(height: 2),
          SelectableText(
            value,
            style: monospace
                ? TextStyle(fontFamily: mono, fontSize: 12.5, color: p.text, height: 1.5)
                : text.bodyMedium,
          ),
        ],
      ),
    );
  }
}
