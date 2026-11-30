import 'package:flutter/material.dart';

import '../../message_timestamp_formatter.dart';
import '../../messenger_scope.dart';
import '../../scrapbook_store.dart';
import '../pixel_motion.dart';
import '../pixel_slide.dart';
import '../pixel_theme.dart';
import '../retro_window.dart';
import 'decrypted_drawing_view.dart';
import 'message_viewer.dart';

/// Contact-sheet gallery of sketches explicitly saved from the Inbox.
class ScrapbookScreen extends StatefulWidget {
  final int steps;
  final Duration duration;

  const ScrapbookScreen({
    super.key,
    required this.steps,
    required this.duration,
  });

  @override
  State<ScrapbookScreen> createState() => _ScrapbookScreenState();
}

class _ScrapbookScreenState extends State<ScrapbookScreen> {
  String? _ownerId;
  late Future<List<ScrapbookEntry>> _entries;
  static const _store = ScrapbookStore();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ownerId = MessengerScope.of(context).session.localUser.id;
    if (_ownerId != ownerId) {
      _ownerId = ownerId;
      _entries = _store.load(ownerId);
    }
  }

  void _reload() {
    final ownerId = _ownerId;
    if (ownerId == null) return;
    setState(() {
      _entries = _store.load(ownerId);
    });
  }

  Future<void> _openEntry(ScrapbookEntry entry) async {
    await Navigator.of(context).push(
      PixelSlideRoute<void>(
        from: PixelEdge.bottom,
        steps: widget.steps,
        duration: PixelMotion.durationOf(context, widget.duration),
        builder: (_) => MessageViewerScreen(
          title: 'From ${entry.senderName}',
          message: entry.message,
          scrapbookEntry: entry,
        ),
      ),
    );
    if (mounted) _reload();
  }

  int _columnsFor(double width, double textScale) {
    final effectiveWidth = width / textScale.clamp(1.0, 2.5);
    if (effectiveWidth < 360) return 1;
    if (effectiveWidth < 630) return 2;
    if (effectiveWidth < 850) return 3;
    return 4;
  }

  Widget _entryCard(MessengerController ctrl, ScrapbookEntry entry) {
    final date = MessageTimestampFormatter.formatDateDivider(
      entry.message.timestamp,
    );
    final key = Key(
      'scrapbook_card_${entry.message.id ?? ScrapbookEntry.keyFor(entry.message)}',
    );
    return Semantics(
      button: true,
      label: 'Open sketch from ${entry.senderName}, $date',
      onTap: () => _openEntry(entry),
      child: Material(
        key: key,
        color: Colors.transparent,
        child: InkWell(
          excludeFromSemantics: true,
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return PictoPalette.warning.withValues(alpha: 0.38);
            }
            if (states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.pressed)) {
              return PictoPalette.titleBar.withValues(alpha: 0.12);
            }
            return null;
          }),
          onTap: () => _openEntry(entry),
          child: ExcludeSemantics(
            child: Ink(
              decoration: BoxDecoration(
                color: PictoPalette.white,
                border: Border.all(color: PictoPalette.outline, width: 2),
                boxShadow: const [
                  BoxShadow(
                    color: PictoPalette.shellShade,
                    offset: Offset(5, 5),
                  ),
                ],
              ),
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: PictoPalette.white,
                        border: Border.all(
                          color: PictoPalette.shellShade,
                          width: 1.5,
                        ),
                      ),
                      padding: const EdgeInsets.all(4),
                      child: DecryptedDrawingView(
                        session: ctrl.session,
                        message: entry.message,
                        compactError: true,
                      ),
                    ),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    entry.senderName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Minecraft',
                      fontSize: 14,
                      color: PictoPalette.outline,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    date,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PictoText.caption,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _loadedGallery(
    BuildContext context,
    MessengerController ctrl,
    List<ScrapbookEntry> entries,
  ) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth =
            constraints.maxWidth > 980 ? 980.0 : constraints.maxWidth;
        final horizontal = 13.0;
        final available = contentWidth - horizontal * 2;
        final columns =
            _columnsFor(MediaQuery.sizeOf(context).width, textScale);
        const spacing = 14.0;
        final cardWidth = (available - spacing * (columns - 1)) / columns;
        final thumbHeight = ((cardWidth - 24) * 1.18).clamp(150.0, 310.0);
        final captionHeight = 62.0 * textScale;
        final mainAxisExtent = thumbHeight + captionHeight;

        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: contentWidth,
            child: CustomScrollView(
              key: const Key('scrapbook_scroll'),
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(13, 15, 13, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                'Worth keeping',
                                style: TextStyle(
                                  fontFamily: 'Redaction50',
                                  fontSize: 38,
                                  color: PictoPalette.outline,
                                  height: 1.0,
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                            const Icon(
                              Icons.bookmark,
                              color: PictoPalette.warning,
                              size: 30,
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          '${entries.length} saved ${entries.length == 1 ? 'sketch' : 'sketches'}',
                          style: PictoText.caption.copyWith(
                            color: PictoPalette.wellBorder,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(13, 0, 13, 18),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: spacing,
                      mainAxisSpacing: spacing,
                      mainAxisExtent: mainAxisExtent,
                    ),
                    itemCount: entries.length,
                    itemBuilder: (context, index) =>
                        _entryCard(ctrl, entries[index]),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _centeredState({required Widget child}) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = MessengerScope.of(context);
    return Scaffold(
      backgroundColor: PictoPalette.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(13),
          child: RetroWindow(
            title: 'Scrapbook',
            closeKey: const Key('scrapbook_close'),
            onClose: () => Navigator.of(context).pop(),
            child: ColoredBox(
              color: PictoPalette.screen,
              child: FutureBuilder<List<ScrapbookEntry>>(
                future: _entries,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return _centeredState(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Could not open Scrapbook.',
                            textAlign: TextAlign.center,
                            style: PictoText.body,
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            key: const Key('scrapbook_retry'),
                            onPressed: _reload,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 48),
                              foregroundColor: PictoPalette.outline,
                              side: const BorderSide(
                                color: PictoPalette.outline,
                                width: 2,
                              ),
                              shape: const RoundedRectangleBorder(
                                borderRadius: BorderRadius.zero,
                              ),
                            ),
                            child: const Text(
                              'Retry',
                              style: PictoText.smallButton,
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  if (!snapshot.hasData) {
                    return _centeredState(
                      child: const Text('Opening Scrapbook...',
                          style: PictoText.caption),
                    );
                  }
                  final entries = snapshot.data!;
                  if (entries.isEmpty) {
                    return _centeredState(
                      child: const Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.bookmark_border,
                            color: PictoPalette.warning,
                            size: 36,
                          ),
                          SizedBox(height: 10),
                          Text(
                            'No saved sketches yet',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'Redaction50',
                              fontSize: 28,
                              color: PictoPalette.outline,
                            ),
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Open a sketch in the Inbox and tap Save to Scrapbook.',
                            textAlign: TextAlign.center,
                            style: PictoText.caption,
                          ),
                        ],
                      ),
                    );
                  }
                  return _loadedGallery(context, ctrl, entries);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
