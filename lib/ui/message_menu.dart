import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

/// One row of a message menu.
class MessageAction {
  const MessageAction(this.id, this.label, this.icon, {this.destructive = false});
  final String id;
  final String label;
  final IconData icon;
  final bool destructive;
}

/// Menu geometry, in one place: the rows are measured in [showMessageMenu]'s build to place the menu.
const _menuWidth = 240.0;
const _menuGap = 8.0;
const _menuRowMin = 48.0;
const _menuRowPadding = 24.0; // 12 above and below the label
const _menuRowInset = 32.0; // 16 each side
const _menuIconWidth = 19.0;

/// iOS-style context menu for a chat bubble, like WhatsApp on iPhone: the screen blurs, the bubble lifts in place,
/// and the actions appear right under it (or above it when there is no room). Returns the chosen action's id.
///
/// [bubbleContext] is the bubble's own context (for its position); [bubble] is drawn again on top of the blur.
Future<String?> showMessageMenu(
  BuildContext bubbleContext, {
  required Widget bubble,
  required List<MessageAction> actions,
  bool alignRight = true,
}) async {
  // Close the keyboard first and let the chat settle, so the bubble is measured where it will stay. Wait for it to
  // actually go, but never long: a keyboard that is slow to close must not keep the menu 600 ms away.
  final view = WidgetsBinding.instance.platformDispatcher.implicitView;
  if (view != null && view.viewInsets.bottom > 0) {
    FocusManager.instance.primaryFocus?.unfocus();
    for (var i = 0; i < 6 && view.viewInsets.bottom > 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 24));
    }
    await WidgetsBinding.instance.endOfFrame;
  }
  if (!bubbleContext.mounted) return null;
  final box = bubbleContext.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return null;
  final rect = box.localToGlobal(Offset.zero) & box.size;
  HapticFeedback.mediumImpact();
  return Navigator.of(bubbleContext).push<String>(
    PageRouteBuilder(
      opaque: false,
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      transitionDuration: Motion.of(bubbleContext, Motion.normal),
      reverseTransitionDuration: Motion.of(bubbleContext, Motion.fast),
      pageBuilder: (context, animation, _) =>
          _MessageMenu(animation: animation, rect: rect, bubble: bubble, actions: actions, alignRight: alignRight),
    ),
  );
}

class _MessageMenu extends StatefulWidget {
  const _MessageMenu({
    required this.animation,
    required this.rect,
    required this.bubble,
    required this.actions,
    required this.alignRight,
  });

  final Animation<double> animation;
  final Rect rect;
  final Widget bubble;
  final List<MessageAction> actions;
  final bool alignRight;

  @override
  State<_MessageMenu> createState() => _MessageMenuState();
}

class _MessageMenuState extends State<_MessageMenu> {
  // Made once: creating it in build added a status listener to the route's controller on every rebuild.
  late final _curve = CurvedAnimation(
    parent: widget.animation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  /// A row is at least 48 dp, and taller when its label wraps to a second line at the user's text size
  /// ("Cabangkan dari sini" at 2x). Measured with the same style and width the row gets.
  double _rowExtent(String label, TextStyle style, TextScaler scaler, TextDirection direction, double width) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textScaler: scaler,
      maxLines: 2,
      textDirection: direction,
    )..layout(maxWidth: width);
    final h = painter.height + _menuRowPadding;
    painter.dispose();
    return math.max(_menuRowMin, h);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final media = MediaQuery.of(context);
    final screen = media.size;
    final top = media.padding.top + 12;
    final bottom = screen.height - math.max(media.padding.bottom, media.viewInsets.bottom) - 12;
    final menuWidth = math.min(_menuWidth, screen.width - 24);
    final scaler = media.textScaler;
    final direction = Directionality.of(context);
    final labelStyle = Theme.of(context).textTheme.bodyLarge!.copyWith(height: 1.5);
    final rowWidth = menuWidth - _menuRowInset - _menuIconWidth;
    final rowHeights = [for (final a in widget.actions) _rowExtent(a.label, labelStyle, scaler, direction, rowWidth)];
    final menuHeight = rowHeights.fold<double>(0, (sum, h) => sum + h) + (widget.actions.length - 1) * 0.5;

    // A long message is shown cut short, so the menu always fits on screen (on a very short screen it scrolls).
    final bubbleHeight = math.max(0.0, math.min(widget.rect.height, (bottom - top) - menuHeight - _menuGap));
    var bubbleTop = widget.rect.top;
    // Prefer the menu under the bubble; slide the bubble up when that would run off the bottom.
    if (bubbleTop + bubbleHeight + _menuGap + menuHeight > bottom) {
      bubbleTop = bottom - menuHeight - _menuGap - bubbleHeight;
    }
    bubbleTop = math.max(bubbleTop, top);
    final menuTop = bubbleTop + bubbleHeight + _menuGap;
    // Labels at large text sizes can make the menu taller than what is left of the screen: it scrolls then.
    final menuMaxHeight = math.max(_menuRowMin, bottom - menuTop);
    final maxLeft = math.max(12.0, screen.width - menuWidth - 12);
    final menuLeft = (widget.alignRight ? widget.rect.right - menuWidth : widget.rect.left).clamp(12.0, maxLeft);

    final dark = Theme.of(context).brightness == Brightness.dark;

    return AnimatedBuilder(
      animation: _curve,
      builder: (context, _) {
        final t = _curve.value;
        return Stack(
          children: [
            // Tap anywhere outside to close.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).pop(),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14 * t, sigmaY: 14 * t),
                  child: ColoredBox(color: Colors.black.withValues(alpha: (dark ? 0.45 : 0.22) * t)),
                ),
              ),
            ),
            // The bubble, lifted in place.
            Positioned(
              left: widget.rect.left,
              width: widget.rect.width,
              top: widget.rect.top + (bubbleTop - widget.rect.top) * t,
              height: bubbleHeight,
              child: IgnorePointer(
                child: Transform.scale(
                  scale: 1 + 0.03 * t,
                  alignment: widget.alignRight ? Alignment.centerRight : Alignment.centerLeft,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Radii.lg),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.18 * t),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topCenter,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: SizedBox(width: widget.rect.width, child: widget.bubble),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // The actions.
            Positioned(
              left: menuLeft,
              top: menuTop,
              width: menuWidth,
              child: Opacity(
                opacity: t.clamp(0.0, 1.0),
                child: Transform.scale(
                  scale: 0.85 + 0.15 * t,
                  alignment: widget.alignRight ? Alignment.topRight : Alignment.topLeft,
                  child: Material(
                    color: p.raised,
                    elevation: 12,
                    shadowColor: Colors.black.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(Radii.md),
                    clipBehavior: Clip.antiAlias,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: menuMaxHeight),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < widget.actions.length; i++) ...[
                              if (i > 0) Divider(height: 0.5, thickness: 0.5, color: p.border),
                              _ActionRow(action: widget.actions[i]),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.action});
  final MessageAction action;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = action.destructive ? p.danger : p.text;
    final labelStyle = Theme.of(context).textTheme.bodyLarge!.copyWith(height: 1.5, color: color);
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        Navigator.of(context).pop(action.id);
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _menuRowMin),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  action.label,
                  style: labelStyle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(action.icon, size: _menuIconWidth, color: color),
            ],
          ),
        ),
      ),
    );
  }
}
