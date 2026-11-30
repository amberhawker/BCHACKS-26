import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'address_book_store.dart';
import 'drawing_model.dart';
import 'mesh_peer_resolver.dart';
import 'message.dart';
import 'messenger_session.dart';
import 'sound_effects.dart';
import 'theme.dart';
import 'ui/pixel_theme.dart';
import 'ui/retro_window.dart';
import 'widgets/drawing_canvas.dart';

/// Summary and chronological message history for an individual 1-on-1 peer chat.
class ChatThread {
  final String peerId;
  final String displayName;
  final ContactEntry? contact;
  final DiscoveredMeshPeer? nearbyPeer;
  final bool hasPublicKey;
  final List<Message> messages;
  final int unreadCount;

  const ChatThread({
    required this.peerId,
    required this.displayName,
    required this.contact,
    required this.nearbyPeer,
    required this.hasPublicKey,
    required this.messages,
    required this.unreadCount,
  });

  String get handle =>
      displayName.startsWith('@') ? displayName : '@$displayName';

  Message? get latestMessage => messages.isEmpty ? null : messages.last;

  /// Latest message sent by the peer (not the local user), or null if none.
  Message? get latestIncomingMessage {
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].senderId == peerId) return messages[i];
    }
    return null;
  }
}

/// Shared UI state & action coordinator above [MessengerSession].
///
/// Eliminates prop-drilling and duplicated state across [MeshMessengerShell],
/// [PixelAppScreen], tabs, dialogs, and pushed routes.
class MessengerController extends ChangeNotifier {
  final MessengerSession session;
  final DrawingCanvasController canvas = DrawingCanvasController();
  late final TextEditingController nameController;
  final Set<String> dismissedIds = <String>{};
  final Set<String> dismissedBatchIds = <String>{};

  final StreamController<({String text, Duration duration})> _notices =
      StreamController<({String text, Duration duration})>.broadcast();

  String? _selectedRecipientId;
  String? _activeChatPeerId;
  bool _isSending = false;

  MessengerController(this.session) {
    nameController = TextEditingController(text: session.localUser.user.name);
    session.addListener(_onSessionChanged);
  }

  Stream<({String text, Duration duration})> get notices => _notices.stream;

  bool get isSending => _isSending;
  String? get activeChatPeerId => _activeChatPeerId;

  ContactEntry? get selectedRecipient => _selectedRecipientId == null
      ? null
      : session.getContact(_selectedRecipientId!);

  bool isDismissed(Message m) =>
      (m.id != null && dismissedIds.contains(m.id)) ||
      (m.batchId != null && dismissedBatchIds.contains(m.batchId));

  int get unreadCount {
    final myId = session.localUser.id;
    return session.messages
        .where((m) => !isDismissed(m) && !m.seen && m.senderId != myId)
        .length;
  }

  void _onSessionChanged() {
    if (_selectedRecipientId != null &&
        session.getContact(_selectedRecipientId!) == null) {
      _selectedRecipientId = null;
    }
    notifyListeners();
  }

  void emitNotice(
    String text, {
    Duration duration = const Duration(seconds: 2),
  }) {
    if (!_notices.isClosed) {
      _notices.add((text: text, duration: duration));
    }
  }

  void selectRecipient(ContactEntry? contact) {
    final nextId = contact?.userId;
    if (_selectedRecipientId == nextId) return;
    _selectedRecipientId = nextId;
    notifyListeners();
  }

  void setActiveChat(String? peerId) {
    if (_activeChatPeerId == peerId) return;
    _activeChatPeerId = peerId;
    notifyListeners();
  }

  void composeTo(ContactEntry contact, {bool announce = false}) {
    _selectedRecipientId = contact.userId;
    _activeChatPeerId = contact.userId;
    notifyListeners();
    if (announce) {
      emitNotice('Addressing ${contact.displayName}');
    }
  }

  Future<bool> sendSketch() async {
    if (!canvas.hasContent || _isSending) return false;
    final payload = canvas.toPayload();
    if (payload.isEmpty) return false;
    if (payload.encodedSize > kMaxEncodedBytes) {
      SoundEffects.play(Sfx.error, interrupt: true);
      emitNotice(
        'Sketch too detailed to send over the mesh. Try simplifying it.',
      );
      return false;
    }

    final target = selectedRecipient;
    _isSending = true;
    notifyListeners();
    try {
      final result = await session.sendSketch(payload, recipient: target);
      canvas.clear();
      if (result.isDirect && result.directRecipient != null) {
        emitNotice(
          'Encrypted sketch sent to ${result.directRecipient!.displayName}',
        );
      } else {
        final action = result.replacedPreviousUnicast
            ? 'Broadcast updated'
            : 'Broadcast set';
        final n = result.recipientCount;
        emitNotice(
          n == 0
              ? '$action. Broadcasting to all new peers'
              : '$action. Sent to $n ${n == 1 ? 'peer' : 'peers'} and broadcasting to new peers',
          duration: const Duration(seconds: 3),
        );
      }
      return true;
    } catch (e) {
      SoundEffects.play(Sfx.error, interrupt: true);
      emitNotice('Could not send sketch: $e');
      return false;
    } finally {
      _isSending = false;
      notifyListeners();
    }
  }

  void loadActiveUnicastOntoCanvas() {
    final payload = session.activeUnicast?.drawingPayload;
    if (payload == null) return;
    canvas.loadPayload(payload);
    emitNotice('Loaded active broadcast onto canvas');
  }

  Future<void> clearActiveUnicast() async {
    await session.clearActiveUnicast();
    emitNotice('Cleared active broadcast');
  }

  Future<void> dismissMessage(Message message) async {
    final id = message.id;
    if (id == null) return;
    final myId = session.localUser.id;
    final recipient = message.recipientId?.trim();
    final isOwnUnicast = message.senderId == myId &&
        !message.encrypted &&
        (recipient == null || recipient.isEmpty);
    dismissedIds.add(id);
    if (isOwnUnicast && message.batchId != null) {
      dismissedBatchIds.add(message.batchId!);
    }
    notifyListeners();
    await session.deleteMessage(message);
    emitNotice(isOwnUnicast ? 'Cleared active broadcast' : 'Sketch deleted');
  }

  Future<void> saveDisplayName() async {
    await session.updateDisplayName(nameController.text);
    emitNotice('Saved display name');
  }

  Future<void> copyUserId() async {
    await Clipboard.setData(ClipboardData(text: session.localUser.user.id));
    emitNotice('Copied User ID');
  }

  Future<void> renameContact(ContactEntry contact, String? nickname) async {
    await session.renameContact(contact.userId, nickname);
    emitNotice('Updated contact');
  }

  Future<void> removeContact(ContactEntry contact) async {
    if (_selectedRecipientId == contact.userId) {
      _selectedRecipientId = null;
    }
    if (_activeChatPeerId == contact.userId) {
      _activeChatPeerId = null;
    }
    await session.removeContact(contact.userId);
    notifyListeners();
    emitNotice('Removed ${contact.displayName}');
  }

  Future<void> resetIdentity() async {
    await session.resetIdentityAndAddressBook();
    _selectedRecipientId = null;
    _activeChatPeerId = null;
    dismissedIds.clear();
    dismissedBatchIds.clear();
    nameController.text = session.localUser.user.name;
    notifyListeners();
    emitNotice('Assigned new device identity and cleared Address Book');
  }

  List<ChatThread> buildChatThreads() {
    final myId = session.localUser.id;
    final grouped = <String, List<Message>>{};

    for (final message in session.messages) {
      if (isDismissed(message)) continue;
      final peerId = message.senderId == myId
          ? message.recipientId?.trim()
          : message.senderId;
      if (peerId == null || peerId.isEmpty) continue;
      grouped.putIfAbsent(peerId, () => <Message>[]).add(message);
    }

    final threads = <ChatThread>[
      for (final entry in grouped.entries)
        buildSingleThread(entry.key, entry.value),
    ];

    threads.sort((a, b) {
      final ia = a.latestIncomingMessage;
      final ib = b.latestIncomingMessage;
      if (ia != null && ib != null) {
        final cmp = ib.timestamp.compareTo(ia.timestamp);
        if (cmp != 0) return cmp;
        return a.peerId.compareTo(b.peerId);
      }
      if (ia != null) return -1;
      if (ib != null) return 1;
      final ta = a.latestMessage?.timestamp;
      final tb = b.latestMessage?.timestamp;
      if (ta != null && tb != null) {
        final cmp = tb.compareTo(ta);
        if (cmp != 0) return cmp;
      } else if (tb != null) {
        return 1;
      } else if (ta != null) {
        return -1;
      }
      return a.peerId.compareTo(b.peerId);
    });

    return threads;
  }

  ChatThread buildSingleThread(String peerId, List<Message> rawMessages) {
    String? nonEmpty(String? v) =>
        (v == null || v.trim().isEmpty) ? null : v.trim();

    final myId = session.localUser.id;
    final chronological = List<Message>.of(rawMessages)
      ..sort((a, b) {
        final cmp = a.timestamp.compareTo(b.timestamp);
        return cmp != 0 ? cmp : (a.id ?? '').compareTo(b.id ?? '');
      });

    final contact = session.getContact(peerId);
    final syncedUser = session.usersById[peerId];
    DiscoveredMeshPeer? nearbyPeer;
    for (final p in session.nearbyPeers) {
      if (p.userId == peerId) {
        nearbyPeer = p;
        break;
      }
    }

    String? inlineName;
    var hasInlineKey = false;
    for (var i = chronological.length - 1; i >= 0; i--) {
      final m = chronological[i];
      if (m.senderId != peerId) continue;
      inlineName ??= nonEmpty(m.senderName);
      if (nonEmpty(m.senderPublicKey) != null) {
        hasInlineKey = true;
      }
    }

    final shortId = peerId.length <= 8 ? peerId : peerId.substring(0, 8);
    final displayName = nonEmpty(contact?.nickname) ??
        nonEmpty(contact?.name) ??
        nonEmpty(syncedUser?.name) ??
        inlineName ??
        nonEmpty(nearbyPeer?.name) ??
        'Peer $shortId';

    final hasPublicKey = (contact?.hasPublicKey ?? false) ||
        nonEmpty(syncedUser?.publicKey) != null ||
        nonEmpty(nearbyPeer?.publicKey) != null ||
        hasInlineKey;

    final unread =
        chronological.where((m) => m.senderId != myId && !m.seen).length;

    return ChatThread(
      peerId: peerId,
      displayName: displayName,
      contact: contact,
      nearbyPeer: nearbyPeer,
      hasPublicKey: hasPublicKey,
      messages: List.unmodifiable(chronological),
      unreadCount: unread,
    );
  }

  @override
  void dispose() {
    session.removeListener(_onSessionChanged);
    canvas.dispose();
    nameController.dispose();
    _notices.close();
    super.dispose();
  }
}

/// Inherited provider exposing [MessengerController] to all screens, tabs,
/// routes, and dialogs without prop-drilling.
class MessengerScope extends InheritedNotifier<MessengerController> {
  const MessengerScope({
    super.key,
    required MessengerController controller,
    required super.child,
  }) : super(notifier: controller);

  /// Subscribes [context] to rebuild whenever [MessengerController] notifies.
  static MessengerController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<MessengerScope>();
    assert(scope != null, 'No MessengerScope found above context');
    return scope!.notifier!;
  }

  /// Reads [MessengerController] without subscribing [context] to rebuilds.
  static MessengerController read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<MessengerScope>();
    assert(scope != null, 'No MessengerScope found above context');
    return scope!.notifier!;
  }
}

/// Shared root app host that boots (or injects) a [MessengerSession], provides
/// [MessengerScope] above the [Navigator], and renders pixel boot/error states.
class MessengerAppHost extends StatefulWidget {
  final MessengerSession? injectedSession;
  final Widget home;

  const MessengerAppHost({
    super.key,
    this.injectedSession,
    required this.home,
  });

  @override
  State<MessengerAppHost> createState() => _MessengerAppHostState();
}

class _MessengerAppHostState extends State<MessengerAppHost> {
  MessengerController? _controller;
  Object? _initError;

  @override
  void initState() {
    super.initState();
    if (widget.injectedSession != null) {
      _controller = MessengerController(widget.injectedSession!);
    } else {
      _boot();
    }
  }

  Future<void> _boot() async {
    try {
      final session = await DittoMessengerSession.open();
      if (!mounted) {
        await session.disposeSession();
        return;
      }
      setState(() => _controller = MessengerController(session));
    } catch (e) {
      if (mounted) {
        setState(() => _initError = e);
      }
    }
  }

  @override
  void dispose() {
    final ctrl = _controller;
    ctrl?.dispose();
    if (widget.injectedSession == null) {
      ctrl?.session.disposeSession();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    return MaterialApp(
      title: 'Mesh Sketch',
      debugShowCheckedModeBanner: false,
      theme: buildMeshSketchTheme(),
      builder: (context, child) => DefaultTextStyle(
        style: PictoText.body,
        child: ctrl != null
            ? MessengerScope(controller: ctrl, child: child!)
            : child!,
      ),
      home: ctrl != null
          ? widget.home
          : ColoredBox(
              color: PictoPalette.background,
              child: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: RetroWindow(
                        title: 'Mesh Sketch',
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            _initError != null
                                ? "Couldn't start Ditto.\n\n$_initError"
                                : 'Starting mesh radio...',
                            textAlign: TextAlign.center,
                            style: PictoText.body,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
