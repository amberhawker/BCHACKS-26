import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart'
    show Icons, MaterialTapTargetSize, OutlinedButton, RoundedRectangleBorder;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../drawing_model.dart' show kBitmapHeight, kBitmapWidth;
import '../../message.dart';
import '../../message_timestamp_formatter.dart';
import '../../messenger_scope.dart';
import '../../messenger_session.dart';
import '../retro_window.dart';
import 'decrypted_drawing_view.dart';
import '../pixel_motion.dart';
import '../pixel_slide.dart';
import '../pixel_theme.dart';
import '../retro_bevel.dart';
import 'message_viewer.dart';
import 'reaction_picker.dart';
import 'scrapbook_screen.dart';

/// Inbox screen: one retro window per person, and inside a thread one window
/// per sketch. Chrome matches Figma `inbox` (`16:1355`).
class PictoInboxScreen extends StatefulWidget {
  final bool isActive;
  final int steps;
  final Duration duration;
  final VoidCallback onReplyToDraw;
  final Widget bottomMenu;

  const PictoInboxScreen({
    super.key,
    required this.isActive,
    this.steps = PixelMotion.steps,
    this.duration = PixelMotion.duration,
    required this.onReplyToDraw,
    required this.bottomMenu,
  });

  @override
  State<PictoInboxScreen> createState() => _PictoInboxScreenState();
}

class _PictoInboxScreenState extends State<PictoInboxScreen> {
  final Set<String> _minimizedIds = <String>{};
  final Set<String> _markingSeenIds = <String>{};
  MessengerController? _boundCtrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = MessengerScope.of(context);
    if (_boundCtrl != ctrl) {
      _boundCtrl = ctrl;
    }
    _scheduleMarkOpenThreadSeen();
  }

  @override
  void didUpdateWidget(covariant PictoInboxScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _scheduleMarkOpenThreadSeen();
    }
  }

  /// Marks unseen sketches in the open thread only. The thread list itself
  /// leaves them unread so the badge stays until that person is opened.
  void _scheduleMarkOpenThreadSeen() {
    final ctrl = _boundCtrl;
    if (ctrl == null || !widget.isActive) return;
    final peerId = ctrl.activeChatPeerId;
    if (peerId == null) return;
    final thread = _threadFor(ctrl, peerId);
    if (thread == null) return;
    final myId = ctrl.session.localUser.id;
    final unseenIds = thread.messages
        .where(
          (m) =>
              !m.seen &&
              m.senderId != myId &&
              m.id != null &&
              !_markingSeenIds.contains(m.id),
        )
        .map((m) => m.id!)
        .toList();
    if (unseenIds.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_markIdsSeen(ctrl, unseenIds));
    });
  }

  Future<void> _markIdsSeen(
    MessengerController ctrl,
    Iterable<String> messageIds,
  ) async {
    for (final id in messageIds) {
      if (!_markingSeenIds.add(id)) continue;
      try {
        await ctrl.session.markMessageSeen(id);
      } finally {
        _markingSeenIds.remove(id);
      }
    }
  }

  ChatThread? _threadFor(MessengerController ctrl, String peerId) {
    for (final thread in ctrl.buildChatThreads()) {
      if (thread.peerId == peerId) return thread;
    }
    return null;
  }

  void _openThread(MessengerController ctrl, ChatThread thread) {
    ctrl.setActiveChat(thread.peerId);
    final myId = ctrl.session.localUser.id;
    final unseenIds = thread.messages
        .where((m) => !m.seen && m.senderId != myId && m.id != null)
        .map((m) => m.id!)
        .toList();
    if (unseenIds.isNotEmpty) {
      unawaited(_markIdsSeen(ctrl, unseenIds));
    }
  }

  String _messageTitle(Message message, String peerName, String myId) {
    return message.senderId == myId ? 'To $peerName' : 'From $peerName';
  }

  String _threadTitle(ChatThread thread) => thread.handle;

  void _openViewer(MessengerController ctrl, Message message, String title) {
    final myId = ctrl.session.localUser.id;
    final isOutgoing = message.senderId == myId;
    final replyContact =
        isOutgoing ? null : ctrl.session.getContact(message.senderId);
    Navigator.of(context).push(
      PixelSlideRoute<void>(
        from: PixelEdge.bottom,
        steps: widget.steps,
        duration: widget.duration,
        builder: (ctx) => MessageViewerScreen(
          title: title,
          message: message,
          replyContact: replyContact,
          onReply: replyContact == null
              ? null
              : () {
                  ctrl.composeTo(replyContact, announce: true);
                  Navigator.of(ctx).pop();
                  widget.onReplyToDraw();
                },
        ),
      ),
    );
  }

  void _openScrapbook() {
    Navigator.of(context).push(
      PixelSlideRoute<void>(
        from: PixelEdge.bottom,
        steps: widget.steps,
        duration: PixelMotion.durationOf(context, widget.duration),
        builder: (_) => ScrapbookScreen(
          steps: widget.steps,
          duration: widget.duration,
        ),
      ),
    );
  }

  void _toggleMinimized(String cardId) {
    setState(() {
      if (!_minimizedIds.add(cardId)) {
        _minimizedIds.remove(cardId);
      }
    });
  }

  Widget _sketchBody({
    required MessengerSession session,
    required Message message,
    required double bodyHeight,
    required VoidCallback onTap,
    ValueChanged<Rect>? onLongPress,
  }) {
    return SizedBox(
      height: bodyHeight,
      width: double.infinity,
      child: Builder(
        builder: (bodyContext) {
          return GestureDetector(
            key: Key('sketch_body_${_messageCardId(message)}'),
            onTap: onTap,
            onLongPress: onLongPress == null
                ? null
                : () {
                    final box = bodyContext.findRenderObject() as RenderBox?;
                    if (box == null || !box.hasSize) return;
                    onLongPress(box.localToGlobal(Offset.zero) & box.size);
                  },
            child: DecryptedDrawingView(session: session, message: message),
          );
        },
      ),
    );
  }

  Future<void> _reactToMessage(
    MessengerController ctrl,
    Message message,
    Rect anchor,
  ) async {
    HapticFeedback.selectionClick();
    final selected = message.reactionsBy(ctrl.session.localUser.id).toSet();
    final reactionId = await showReactionPicker(
      context,
      anchor: anchor,
      selected: selected,
    );
    if (reactionId == null) return;
    await ctrl.session.toggleReaction(message, reactionId);
  }

  String _threadCardId(ChatThread thread) => 'thread:${thread.peerId}';

  String _messageCardId(Message message) =>
      message.id ??
      '${message.senderId}_${message.timestamp.toIso8601String()}';

  Widget _threadWindow(
    MessengerController ctrl,
    ChatThread thread,
    double bodyHeight,
    bool fillTitle,
  ) {
    final cardId = _threadCardId(thread);
    final latest = thread.latestIncomingMessage;
    final minimized = _minimizedIds.contains(cardId);
    return RetroWindow(
      key: Key('inbox_thread_${thread.peerId}'),
      fillTitle: fillTitle,
      title: _threadTitle(thread),
      badgeCount: thread.unreadCount,
      badgeKey: Key('inbox_thread_badge_${thread.peerId}'),
      minimized: minimized,
      minimizeKey: Key('win_min_thread_${thread.peerId}'),
      maximizeKey: Key('win_max_thread_${thread.peerId}'),
      onMinimize: () => _toggleMinimized(cardId),
      onMaximize: () => _openThread(ctrl, thread),
      child: latest == null
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _openThread(ctrl, thread),
              child: SizedBox(
                height: bodyHeight,
                child: const Center(
                  child: Text(
                    'No sketches yet',
                    style: TextStyle(
                      fontFamily: 'Minecraft',
                      fontSize: 14,
                      color: PictoPalette.wellBorder,
                    ),
                  ),
                ),
              ),
            )
          : _sketchBody(
              session: ctrl.session,
              message: latest,
              bodyHeight: bodyHeight,
              onTap: () => _openThread(ctrl, thread),
            ),
    );
  }

  Widget _messageWindow(
    MessengerController ctrl,
    ChatThread thread,
    Message message,
    double bodyHeight,
    bool fillTitle,
  ) {
    final cardId = _messageCardId(message);
    final title = _messageTitle(
      message,
      thread.handle,
      ctrl.session.localUser.id,
    );
    final minimized = _minimizedIds.contains(cardId);
    return RetroWindow(
      key: Key('inbox_window_$cardId'),
      fillTitle: fillTitle,
      title: title,
      minimized: minimized,
      minimizeKey: Key('win_min_$cardId'),
      maximizeKey: Key('win_max_$cardId'),
      closeKey: Key('win_close_$cardId'),
      onMinimize: () => _toggleMinimized(cardId),
      onMaximize: () => _openViewer(ctrl, message, title),
      onClose: () => ctrl.dismissMessage(message),
      child: _sketchBody(
        session: ctrl.session,
        message: message,
        bodyHeight: bodyHeight,
        onTap: () => _openViewer(ctrl, message, title),
        onLongPress: message.id == null
            ? null
            : (anchor) => unawaited(_reactToMessage(ctrl, message, anchor)),
      ),
    );
  }

  Widget _windowScroller({
    required bool landscape,
    required int count,
    required Key listKey,
    required bool Function(int index) isMinimized,
    required Widget Function(int index, double bodyHeight, bool fillTitle)
        itemBuilder,
  }) {
    final padding = landscape
        ? const EdgeInsets.fromLTRB(12, 8, 12, 8)
        : const EdgeInsets.fromLTRB(13, 8, 13, 12);
    const gap = 10.0;
    // Well margins (9 + 9) plus its 2px border on each side.
    const wellInset = 22.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final tileW = (constraints.maxWidth - padding.horizontal - gap) / 2;
        // Portrait previews match the 9:16 draw canvas.
        final bodyHeight = landscape
            ? 80.0
            : math.max(0.0, tileW - wellInset) * kBitmapHeight / kBitmapWidth;
        // Two-column grid built from rows so a minimized window shrinks
        // instead of leaving a fixed-height cell behind.
        return ListView.separated(
          key: listKey,
          padding: padding,
          itemCount: (count + 1) ~/ 2,
          separatorBuilder: (_, __) => const SizedBox(height: gap),
          itemBuilder: (_, row) {
            final left = row * 2;
            final right = left + 1;
            final hasRight = right < count;
            // Match heights only when both windows are in the same state, so
            // a minimized window never stretches to an open neighbour.
            final match = hasRight && isMinimized(left) == isMinimized(right);
            final tiles = Row(
              crossAxisAlignment:
                  match ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
              children: [
                Expanded(child: itemBuilder(left, bodyHeight, match)),
                const SizedBox(width: gap),
                Expanded(
                  child: hasRight
                      ? itemBuilder(right, bodyHeight, match)
                      : const SizedBox.shrink(),
                ),
              ],
            );
            return match ? IntrinsicHeight(child: tiles) : tiles;
          },
        );
      },
    );
  }

  /// Chat-style single-column chain for an open thread: outgoing bubbles on
  /// the right, incoming on the left, newest at the bottom.
  Widget _chatChain(
    MessengerController ctrl,
    ChatThread thread,
    bool landscape,
  ) {
    final messages = thread.messages.reversed.toList();
    final myId = ctrl.session.localUser.id;
    const timestampStyle = TextStyle(
      fontFamily: 'Minecraft',
      fontSize: 12,
      color: PictoPalette.wellBorder,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final padding = landscape
            ? const EdgeInsets.fromLTRB(12, 8, 12, 8)
            : const EdgeInsets.fromLTRB(13, 8, 13, 12);
        const wellInset = 22.0;
        final bubbleW = (constraints.maxWidth - padding.horizontal) * 0.72;
        final bodyHeight = landscape
            ? 120.0
            : math.max(0.0, bubbleW - wellInset) *
                kBitmapHeight /
                kBitmapWidth;
        return ListView.builder(
          key: const Key('inbox_windows_list'),
          reverse: true,
          padding: padding,
          itemCount: messages.length,
          itemBuilder: (context, i) {
            final message = messages[i];
            final isOutgoing = message.senderId == myId;
            final alignment =
                isOutgoing ? Alignment.centerRight : Alignment.centerLeft;
            final older = i + 1 < messages.length ? messages[i + 1] : null;
            final showDivider = older == null ||
                !MessageTimestampFormatter.isSameLocalDay(
                  older.timestamp,
                  message.timestamp,
                );
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showDivider)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Center(
                        child: Text(
                          MessageTimestampFormatter.formatDateDivider(
                            message.timestamp,
                          ),
                          style: timestampStyle,
                        ),
                      ),
                    ),
                  Align(
                    alignment: alignment,
                    child: SizedBox(
                      width: bubbleW,
                      child: _messageWindow(
                        ctrl,
                        thread,
                        message,
                        bodyHeight,
                        false,
                      ),
                    ),
                  ),
                  if (message.id != null && message.allReactions.isNotEmpty)
                    Align(
                      alignment: alignment,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: ReactionBar(
                          message: message,
                          localUserId: myId,
                          onToggle: (reactionId) => unawaited(
                            ctrl.session.toggleReaction(message, reactionId),
                          ),
                        ),
                      ),
                    ),
                  Align(
                    alignment: alignment,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        MessageTimestampFormatter.formatDiscordTimestamp(
                          message.timestamp,
                        ),
                        style: timestampStyle,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _inboxActions(MessengerController ctrl, {required bool inThread}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(13, 8, 13, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (inThread)
              SizedBox(
                width: 140,
                height: 48,
                child: RetroButton(
                  key: const Key('inbox_back'),
                  outlineWidth: 2.2,
                  lightWidth: 1.8,
                  darkWidth: 1.8,
                  onPressed: () => ctrl.setActiveChat(null),
                  child: const Text(
                    'BACK',
                    style: TextStyle(
                      fontFamily: 'Minecraft',
                      fontSize: 16,
                      color: PictoPalette.outline,
                    ),
                  ),
                ),
              ),
            OutlinedButton.icon(
              key: const Key('inbox_scrapbook'),
              onPressed: _openScrapbook,
              icon: const Icon(Icons.bookmark_border, size: 19),
              label: const Text('Scrapbook', style: PictoText.smallButton),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 48),
                foregroundColor: PictoPalette.outline,
                backgroundColor: PictoPalette.white,
                side: const BorderSide(color: PictoPalette.outline, width: 2),
                shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.zero),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = MessengerScope.of(context);
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final threads = ctrl.buildChatThreads();
    final openId = ctrl.activeChatPeerId;
    final openThread = openId == null ? null : _threadFor(ctrl, openId);

    final Widget content;
    if (openThread != null) {
      content = _chatChain(ctrl, openThread, landscape);
    } else if (threads.isEmpty) {
      content = Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          child: RetroWindow(
            key: const Key('inbox_empty_window'),
            title: 'Inbox',
            child: const SizedBox(
              height: 162,
              width: double.infinity,
              child: Center(
                child: Text(
                  'No messages yet',
                  style: TextStyle(
                    fontFamily: 'Minecraft',
                    fontSize: 14,
                    color: PictoPalette.wellBorder,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      content = _windowScroller(
        landscape: landscape,
        count: threads.length,
        listKey: const Key('inbox_threads_list'),
        isMinimized: (i) => _minimizedIds.contains(_threadCardId(threads[i])),
        itemBuilder: (i, bodyH, fill) =>
            _threadWindow(ctrl, threads[i], bodyH, fill),
      );
    }

    final pane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _inboxActions(ctrl, inThread: openThread != null),
        Expanded(child: content),
      ],
    );

    if (landscape) {
      return Padding(
        padding: const EdgeInsets.only(right: 12, top: 8, bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: pane),
            const SizedBox(width: 8),
            widget.bottomMenu,
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: pane),
        Padding(
          padding: const EdgeInsets.fromLTRB(36, 4, 36, 10),
          child: widget.bottomMenu,
        ),
      ],
    );
  }
}
