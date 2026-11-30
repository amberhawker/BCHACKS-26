import 'package:flutter/material.dart';

import '../../address_book_store.dart';
import '../../message.dart';
import '../../message_timestamp_formatter.dart';
import '../../messenger_scope.dart';
import '../../scrapbook_store.dart';
import '../pixel_theme.dart';
import '../retro_bevel.dart';
import '../retro_window.dart';
import 'decrypted_drawing_view.dart';
import 'retro_widgets.dart';

/// Full-screen retro window viewer opened when maximizing an inbox message.
class MessageViewerScreen extends StatefulWidget {
  final String title;
  final Message message;
  final ContactEntry? replyContact;
  final VoidCallback? onReply;
  final ScrapbookEntry? scrapbookEntry;

  const MessageViewerScreen({
    super.key,
    required this.title,
    required this.message,
    this.replyContact,
    this.onReply,
    this.scrapbookEntry,
  });

  @override
  State<MessageViewerScreen> createState() => _MessageViewerScreenState();
}

class _MessageViewerScreenState extends State<MessageViewerScreen> {
  String? _ownerId;
  late Future<bool> _saved;
  bool _saving = false;
  static const _store = ScrapbookStore();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ownerId = MessengerScope.of(context).session.localUser.id;
    if (_ownerId != ownerId) {
      _ownerId = ownerId;
      _saved = _store.isSaved(ownerId, widget.message);
    }
  }

  Future<void> _toggleScrapbook(MessengerController ctrl, bool saved) async {
    if (_saving) return;
    final ownerId = _ownerId;
    if (ownerId == null) return;
    final message = widget.message;
    final ownName = ctrl.session.localUser.user.name.trim();
    final senderName = message.senderId == ctrl.session.localUser.id
        ? (ownName.isEmpty ? 'You' : ownName)
        : ctrl.buildSingleThread(message.senderId, [message]).displayName;
    final entry = widget.scrapbookEntry ??
        ScrapbookEntry(message: message, senderName: senderName);

    setState(() => _saving = true);
    try {
      await _store.setSaved(ownerId, entry, saved: !saved);
      if (mounted && _ownerId == ownerId) {
        setState(() {
          _saved = Future.value(!saved);
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not update Scrapbook. Try again.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Widget _scrapbookButton(MessengerController ctrl) {
    return FutureBuilder<bool>(
      future: _saved,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final failed = snapshot.hasError;
        final saved = snapshot.data ?? false;
        final label = loading
            ? 'Save to Scrapbook'
            : failed
                ? 'Retry Scrapbook'
                : saved
                    ? 'Remove from Scrapbook'
                    : 'Save to Scrapbook';
        final onPressed = _saving
            ? null
            : failed
                ? () {
                    final ownerId = _ownerId;
                    if (ownerId == null) return;
                    setState(() {
                      _saved = _store.isSaved(ownerId, widget.message);
                    });
                  }
                : loading
                    ? null
                    : () => _toggleScrapbook(ctrl, saved);

        return Semantics(
          selected: saved,
          child: OutlinedButton(
            key: const Key('scrapbook_toggle'),
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(48, 48),
              foregroundColor: PictoPalette.outline,
              backgroundColor: saved ? PictoPalette.well : PictoPalette.white,
              side: const BorderSide(color: PictoPalette.outline, width: 2),
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.zero,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  saved ? Icons.bookmark : Icons.bookmark_border,
                  size: 19,
                  color: saved ? PictoPalette.warning : PictoPalette.outline,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    softWrap: true,
                    style: PictoText.smallButton,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = MessengerScope.of(context);
    final message = widget.message;
    final cardId = message.id ??
        '${message.senderId}_${message.timestamp.toIso8601String()}';
    final timestamp =
        MessageTimestampFormatter.formatDiscordTimestamp(message.timestamp);

    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: PictoPalette.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: RetroWindow(
              title: widget.title,
              closeKey: const Key('viewer_close'),
              onClose: _saving ? null : () => Navigator.of(context).pop(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: ClipRect(
                        child: InteractiveViewer(
                          key: const Key('viewer_zoom'),
                          minScale: 1,
                          maxScale: 8,
                          child: DecryptedDrawingView(
                            session: ctrl.session,
                            message: message,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
                    decoration: const BoxDecoration(
                      color: PictoPalette.face,
                      border: Border(
                        top: BorderSide(
                          color: PictoPalette.wellBorder,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            RetroTag(
                              key: Key(
                                message.encrypted
                                    ? 'badge_encrypted_$cardId'
                                    : 'badge_nearby_$cardId',
                              ),
                              label: message.encrypted ? 'E2EE' : 'NEARBY',
                              color: message.encrypted
                                  ? PictoPalette.success
                                  : PictoPalette.wellBorder,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                timestamp,
                                key: const Key('viewer_timestamp'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: 'Minecraft',
                                  fontSize: 10,
                                  color: PictoPalette.outline,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _scrapbookButton(ctrl),
                            if (widget.onReply != null)
                              SizedBox(
                                height: 48,
                                width: 108,
                                child: RetroButton(
                                  key: Key('reply_message_$cardId'),
                                  outlineWidth: 2.2,
                                  lightWidth: 2.0,
                                  darkWidth: 2.0,
                                  onPressed: _saving ? null : widget.onReply,
                                  child: const Text(
                                    'REPLY',
                                    style: PictoText.smallButton,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
