import 'package:flutter/foundation.dart';

import 'package:flutter_quickstart/active_unicast_store.dart';
import 'package:flutter_quickstart/address_book_store.dart';
import 'package:flutter_quickstart/drawing_model.dart';
import 'package:flutter_quickstart/mesh_config.dart';
import 'package:flutter_quickstart/mesh_peer_resolver.dart';
import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/message_crypto.dart';
import 'package:flutter_quickstart/message_verifier.dart';
import 'package:flutter_quickstart/messenger_session.dart';
import 'package:flutter_quickstart/user.dart';
import 'package:flutter_quickstart/widgets/drawing_canvas.dart' show kBitmapPalette;

/// Bitmap sketch with one diagonal line between normalized points.
DrawingPayload sampleSketch(double x0, double y0, double x1, double y1,
    {int inkIndex = 2}) {
  final payload = DrawingPayload.blank(palette: kBitmapPalette);
  stampSegment(
    payload.pixels,
    payload.width,
    payload.height,
    x0: x0 * kBitmapWidth,
    y0: y0 * kBitmapHeight,
    x1: x1 * kBitmapWidth,
    y1: y1 * kBitmapHeight,
    diameter: 6,
    index: inkIndex,
  );
  return payload;
}

class FakeMessengerSession extends ChangeNotifier implements MessengerSession {
  LocalUser _localUser;
  bool _syncActive = true;
  final MeshConfig _meshConfig;
  final AddressBookStore _addressBookStore;
  final ActiveUnicastStore _activeUnicastStore;
  bool _includeCloudPeersForDev;
  List<DiscoveredMeshPeer> _p2pPeers;
  final List<DiscoveredMeshPeer> _cloudPeers;
  final List<Message> _rawMessages = [];

  /// When set, [sendSketch] throws this.
  Object? sendError;
  final Map<String, User> _usersById = {};
  final Map<String, Future<Object>> _decryptCache = {};

  FakeMessengerSession(
    this._localUser, {
    MeshConfig meshConfig = const MeshConfig(maxHops: 3),
    AddressBookStore? addressBookStore,
    ActiveUnicastStore? activeUnicastStore,
    List<DiscoveredMeshPeer> p2pPeers = const [],
    List<DiscoveredMeshPeer> cloudPeers = const [],
  })  : _meshConfig = meshConfig,
        _addressBookStore = addressBookStore ?? AddressBookStore(),
        _activeUnicastStore = activeUnicastStore ?? ActiveUnicastStore(),
        _includeCloudPeersForDev = meshConfig.devAllowCloudPeers,
        _p2pPeers = p2pPeers,
        _cloudPeers = cloudPeers {
    _addressBookStore.addListener(notifyListeners);
    _activeUnicastStore.addListener(notifyListeners);
  }

  @override
  LocalUser get localUser => _localUser;

  @override
  String get databaseId => 'test-db-0001';

  @override
  bool get isSyncActive => _syncActive;

  @override
  MeshConfig get meshConfig => _meshConfig;

  @override
  bool get includeCloudPeersForDev =>
      _meshConfig.devAllowCloudPeers && _includeCloudPeersForDev;

  @override
  List<DiscoveredMeshPeer> get nearbyPeers {
    if (!_syncActive) return const [];
    return [
      ..._p2pPeers,
      if (includeCloudPeersForDev) ..._cloudPeers,
    ];
  }

  @override
  List<ContactEntry> get contacts => _addressBookStore.contacts;

  @override
  ContactEntry? getContact(String userId) =>
      _addressBookStore.getContact(userId);

  List<Message> get rawWireMessages => List.unmodifiable(
        _rawMessages.where((m) => !m.deleted),
      );

  @override
  ActiveUnicast? get activeUnicast => _activeUnicastStore.activeUnicast;

  @override
  List<Message> get messages {
    final sorted = List<Message>.of(_rawMessages)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return DittoMessengerSession.buildDisplayMessages(
      sorted,
      localUser: _localUser.user,
      activeUnicast: _activeUnicastStore.activeUnicast,
    );
  }

  @override
  Map<String, User> get usersById => Map.unmodifiable(_usersById);

  @override
  Future<Object> resolveDrawingPayload(Message message) {
    if (!message.encrypted) {
      return SynchronousFuture<Object>(message.drawing);
    }
    final key = MessageVerifier.fingerprint(message);
    return _decryptCache.putIfAbsent(key, () {
      final peerId = message.senderId == _localUser.id
          ? message.recipientId
          : message.senderId;
      final peer = peerId != null ? getContact(peerId)?.toUser() : null;
      return message.decryptDrawing(_localUser, peer: peer);
    });
  }

  Future<List<Message>> _broadcastActiveUnicastToNewPeers() async {
    if (!_syncActive) return const [];
    final active = _activeUnicastStore.activeUnicast;
    if (active == null) return const [];

    final targets = active.selectUndeliveredPeers(
      nearbyPeers,
      localUserId: _localUser.id,
    );
    if (targets.isEmpty) return const [];

    final sent = <Message>[];
    final deliveredIds = <String>[];
    final now = DateTime.now().toUtc();

    for (final peer in targets) {
      final contact = _addressBookStore.getContact(peer.userId);
      final pinnedKey = contact != null && contact.hasPublicKey
          ? contact.publicKey!.trim()
          : null;
      final nearbyKey = peer.publicKey?.trim();
      final recipientPublicKey = pinnedKey ??
          (nearbyKey != null && nearbyKey.isNotEmpty ? nearbyKey : null);
      if (recipientPublicKey == null) {
        continue;
      }
      final unsigned = Message(
        id: generateId(),
        senderId: _localUser.id,
        recipientId: peer.userId,
        drawing: active.drawing,
        encrypted: false,
        timestamp: now,
        senderName: _localUser.user.name,
        senderPublicKey: _localUser.user.publicKey,
        batchId: active.batchId,
      );
      final msg = unsigned.copyWith(
        auth: await MessageCrypto.authenticateUnicast(
          message: unsigned,
          sender: _localUser,
          recipientPublicKey: recipientPublicKey,
        ),
      );
      _rawMessages.insert(0, msg);
      sent.add(msg);
      deliveredIds.add(peer.userId);
    }
    await _activeUnicastStore.markPeersDelivered(active.batchId, deliveredIds);
    notifyListeners();
    return sent;
  }

  Future<void> setNearbyP2pPeers(List<DiscoveredMeshPeer> peers) async {
    _p2pPeers = peers;
    await _broadcastActiveUnicastToNewPeers();
    notifyListeners();
  }

  Future<void> simulateIncomingMessage(
    Message message, {
    User? senderProfile,
  }) async {
    if (senderProfile != null) {
      _usersById[senderProfile.id] = senderProfile;
    }
    _rawMessages.insert(0, message);
    await _addressBookStore.enrollFromMessages(
      _rawMessages,
      localUserId: _localUser.id,
      knownUsersById: _usersById,
    );
    notifyListeners();
  }

  @override
  void setSyncActive(bool active) {
    _syncActive = active;
    notifyListeners();
    if (active) {
      _broadcastActiveUnicastToNewPeers();
    }
  }

  @override
  void setIncludeCloudPeersForDev(bool enabled) {
    if (!_meshConfig.devAllowCloudPeers) return;
    _includeCloudPeersForDev = enabled;
    notifyListeners();
    if (enabled) {
      _broadcastActiveUnicastToNewPeers();
    }
  }

  @override
  Future<void> updateDisplayName(String name) async {
    _localUser = LocalUser(
      user: _localUser.user.copyWith(name: name.trim()),
      keyPair: _localUser.keyPair,
    );
    notifyListeners();
  }

  @override
  Future<void> renameContact(String userId, String? nickname) =>
      _addressBookStore.setNickname(userId, nickname);

  @override
  Future<void> removeContact(String userId) =>
      _addressBookStore.removeContact(userId);

  void _retireOutgoingUnicasts() {
    for (var i = 0; i < _rawMessages.length; i++) {
      final m = _rawMessages[i];
      if (!m.deleted && !m.encrypted && m.senderId == _localUser.id) {
        _rawMessages[i] = m.copyWith(deleted: true);
      }
    }
  }

  @override
  Future<void> resetIdentityAndAddressBook() async {
    _retireOutgoingUnicasts();
    await _activeUnicastStore.clear();
    await _addressBookStore.clear();
    _decryptCache.clear();
    _rawMessages.clear();
    _localUser = await LocalUser.generate();
    notifyListeners();
  }

  @override
  Future<SendSketchResult> sendSketch(
    DrawingPayload payload, {
    ContactEntry? recipient,
  }) async {
    if (sendError != null) throw sendError!;
    if (recipient != null) {
      final msg = await Message.createEncrypted(
        id: generateId(),
        sender: _localUser,
        recipient: recipient.toUser(),
        drawing: payload.toJson(),
      );
      _rawMessages.insert(0, msg);
      notifyListeners();
      return SendSketchResult([msg], directRecipient: recipient);
    }

    final hadPrevious = _activeUnicastStore.hasActiveUnicast;
    _retireOutgoingUnicasts();
    final active = await _activeUnicastStore.setUnicast(
      drawing: payload.toJson(),
    );
    final sent = await _broadcastActiveUnicastToNewPeers();
    notifyListeners();
    return SendSketchResult(
      sent,
      activeUnicast: _activeUnicastStore.activeUnicast ?? active,
      replacedPreviousUnicast: hadPrevious,
    );
  }

  @override
  Future<void> clearActiveUnicast() async {
    _retireOutgoingUnicasts();
    await _activeUnicastStore.clear();
    notifyListeners();
  }

  @override
  Future<void> markMessageSeen(String messageId) async {
    final idx = _rawMessages.indexWhere((m) => m.id == messageId);
    if (idx != -1) {
      _rawMessages[idx] = _rawMessages[idx].copyWith(seen: true);
      notifyListeners();
    }
  }

  @override
  Future<void> toggleReaction(Message message, String reactionId) async {
    final id = message.id;
    if (id == null) return;
    final asSender = message.senderId == _localUser.id;
    final asRecipient = message.recipientId == _localUser.id;
    if (!asSender && !asRecipient) return;

    final idx = _rawMessages.indexWhere((m) => m.id == id);
    if (idx == -1) return;
    final current = asSender
        ? _rawMessages[idx].senderReactions
        : _rawMessages[idx].recipientReactions;
    final next = List<String>.of(current);
    if (next.contains(reactionId)) {
      next.removeWhere((r) => r == reactionId);
    } else {
      next.add(reactionId);
    }
    _rawMessages[idx] = asSender
        ? _rawMessages[idx].copyWith(senderReactions: next)
        : _rawMessages[idx].copyWith(recipientReactions: next);
    notifyListeners();
  }

  @override
  Future<void> deleteMessage(Message message) async {
    if (message.senderId == _localUser.id && !message.encrypted) {
      final recipient = message.recipientId?.trim();
      if (recipient == null || recipient.isEmpty) {
        await clearActiveUnicast();
        return;
      }
      _rawMessages.removeWhere((m) => m.id == message.id);
      notifyListeners();
      return;
    }
    if (message.senderId == _localUser.id && message.batchId != null) {
      _rawMessages.removeWhere((m) => m.batchId == message.batchId);
    } else {
      _rawMessages.removeWhere((m) => m.id == message.id);
    }
    notifyListeners();
  }

  @override
  Future<void> disposeSession() async {
    _addressBookStore.removeListener(notifyListeners);
    _activeUnicastStore.removeListener(notifyListeners);
    _addressBookStore.dispose();
    _activeUnicastStore.dispose();
  }
}
