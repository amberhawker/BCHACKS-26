import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flutter/foundation.dart';

import 'active_unicast_store.dart';
import 'address_book_store.dart';
import 'ditto_manager.dart';
import 'drawing_model.dart';
import 'local_user_store.dart';
import 'mesh_config.dart';
import 'mesh_peer_resolver.dart';
import 'message.dart';
import 'message_verifier.dart';
import 'messages_repository.dart';
import 'user.dart';

/// Result of either setting the local user's main unicast (which broadcasts to
/// current and future nearby peers) or sending a direct end-to-end encrypted
/// sketch to a saved Address Book recipient.
class SendSketchResult {
  final List<Message> sentMessages;
  final ContactEntry? directRecipient;
  final ActiveUnicast? activeUnicast;
  final bool replacedPreviousUnicast;

  int get recipientCount => sentMessages.length;
  bool get deliveredToAny => sentMessages.isNotEmpty;
  bool get isUnicastSet => activeUnicast != null;
  bool get isDirect => directRecipient != null;
  bool get isEncrypted =>
      sentMessages.isNotEmpty && sentMessages.every((m) => m.encrypted);

  const SendSketchResult(
    this.sentMessages, {
    this.directRecipient,
    this.activeUnicast,
    this.replacedPreviousUnicast = false,
  });
}

/// Reactive controller boundary between the Flutter UI and Ditto persistence.
abstract class MessengerSession implements Listenable {
  LocalUser get localUser;
  String get databaseId;
  bool get isSyncActive;
  MeshConfig get meshConfig;
  bool get includeCloudPeersForDev;
  List<DiscoveredMeshPeer> get nearbyPeers;
  List<ContactEntry> get contacts;
  List<Message> get messages;
  Map<String, User> get usersById;
  ActiveUnicast? get activeUnicast;

  ContactEntry? getContact(String userId);
  Future<Object> resolveDrawingPayload(Message message);
  void setSyncActive(bool active);
  void setIncludeCloudPeersForDev(bool enabled);
  Future<void> updateDisplayName(String name);
  Future<void> renameContact(String userId, String? nickname);
  Future<void> removeContact(String userId);
  Future<void> resetIdentityAndAddressBook();
  Future<SendSketchResult> sendSketch(
    DrawingPayload payload, {
    ContactEntry? recipient,
  });
  Future<void> clearActiveUnicast();
  Future<void> markMessageSeen(String messageId);
  Future<void> toggleReaction(Message message, String reactionId);
  Future<void> deleteMessage(Message message);
  Future<void> disposeSession();
}

/// Production [MessengerSession] backed by [DittoManager], [LocalUserStore],
/// [AddressBookStore], [ActiveUnicastStore], [MeshConfig], and
/// [MessagesRepository].
class DittoMessengerSession extends ChangeNotifier implements MessengerSession {
  final DittoManager _manager;
  final LocalUserStore _localUserStore;
  final AddressBookStore _addressBookStore;
  final ActiveUnicastStore _activeUnicastStore;
  final MessagesRepository _repository;
  final MeshConfig _meshConfig;

  StreamSubscription<QueryResult>? _messagesSub;
  StreamSubscription<QueryResult>? _usersSub;
  StreamSubscription<PresenceGraph>? _presenceSub;

  final Map<String, Future<Object>> _decryptedPayloadCache = {};
  final Map<String, Future<String?>> _senderKeyVerificationCache = {};
  final Map<String, Set<String>> _inFlightUnicastPeersByBatch = {};
  int _messagesStreamGeneration = 0;

  LocalUser _localUser;
  PresenceGraph? _latestGraph;
  bool _includeCloudPeersForDev;
  List<DiscoveredMeshPeer> _nearbyPeers = const [];
  List<Message> _rawObservedMessages = const [];
  List<Message> _messages = const [];
  Map<String, User> _usersById = const {};
  bool _disposed = false;

  DittoMessengerSession._({
    required DittoManager manager,
    required LocalUserStore localUserStore,
    required AddressBookStore addressBookStore,
    required ActiveUnicastStore activeUnicastStore,
    required MessagesRepository repository,
    required LocalUser localUser,
    required MeshConfig meshConfig,
  })  : _manager = manager,
        _localUserStore = localUserStore,
        _addressBookStore = addressBookStore,
        _activeUnicastStore = activeUnicastStore,
        _repository = repository,
        _localUser = localUser,
        _meshConfig = meshConfig,
        _includeCloudPeersForDev = meshConfig.devAllowCloudPeers,
        _latestGraph = repository.latestPresenceGraph {
    _addressBookStore.addListener(_onAddressBookChanged);
    _activeUnicastStore.addListener(_onActiveUnicastChanged);
    _bindStreams();
    _recomputeNearbyPeers();
    _rebuildMessages();
    unawaited(_broadcastActiveUnicastToNewPeers());
  }

  static Future<DittoMessengerSession> open({
    DittoManager? manager,
    LocalUserStore localUserStore = const LocalUserStore(),
    AddressBookStore? addressBookStore,
    ActiveUnicastStore? activeUnicastStore,
    MeshConfig? meshConfig,
  }) async {
    final config = meshConfig ?? MeshConfig.fromDotEnv();
    final dittoManager = manager ?? DittoManager();
    final bookStore = addressBookStore ?? AddressBookStore();
    final unicastStore = activeUnicastStore ?? ActiveUnicastStore();
    await bookStore.load();
    await unicastStore.load();

    final localUser = await localUserStore.loadOrCreate();
    await dittoManager.open();

    final repository = MessagesRepository(
      dittoManager.ditto,
      localUser: localUser,
    );
    repository.start();
    await repository.upsertUser(localUser.user);

    return DittoMessengerSession._(
      manager: dittoManager,
      localUserStore: localUserStore,
      addressBookStore: bookStore,
      activeUnicastStore: unicastStore,
      repository: repository,
      localUser: localUser,
      meshConfig: config,
    );
  }

  void _onAddressBookChanged() {
    _safeNotify();
  }

  void _onActiveUnicastChanged() {
    _rebuildMessages();
    _safeNotify();
  }

  void _rebuildMessages() {
    _messages = buildDisplayMessages(
      _rawObservedMessages,
      localUser: _localUser.user,
      activeUnicast: _activeUnicastStore.activeUnicast,
    );
  }

  void _bindStreams() {
    _bindMessagesStream();

    _usersSub = _repository.userChanges?.listen((result) async {
      final map = <String, User>{};
      for (final item in result.items) {
        try {
          final user = User.fromJson(Map<String, dynamic>.from(item.value));
          map[user.id] = user;
        } catch (e) {
          debugPrint('Skipping malformed user document: $e');
        }
      }
      _usersById = Map.unmodifiable(map);
      _recomputeNearbyPeers();
      await _addressBookStore.enrollFromMessages(
        _rawObservedMessages,
        localUserId: _localUser.id,
        knownUsersById: _usersById,
      );
      await _broadcastActiveUnicastToNewPeers();
      _safeNotify();
    });

    _presenceSub = _repository.presenceChanges.listen((graph) {
      _latestGraph = graph;
      _recomputeNearbyPeers();
      _safeNotify();
      unawaited(_broadcastActiveUnicastToNewPeers());
    });
  }

  void _bindMessagesStream() {
    _messagesStreamGeneration++;
    _messagesSub?.cancel();
    _messagesSub = _repository.messageChanges?.listen((result) async {
      final generation = ++_messagesStreamGeneration;
      final parsed = <Message>[];
      for (final item in result.items) {
        try {
          parsed.add(Message.fromJson(Map<String, dynamic>.from(item.value)));
        } catch (e) {
          debugPrint('Skipping malformed message document: $e');
        }
      }
      parsed.sort((a, b) => b.timestamp.compareTo(a.timestamp));

      bool isIncoming(Message message) =>
          message.recipientId == _localUser.id &&
          message.senderId != _localUser.id;

      final verificationFutures = <String, Future<String?>>{};
      for (final message in parsed.where(isIncoming)) {
        final fingerprint = MessageVerifier.fingerprint(message);
        verificationFutures[fingerprint] =
            _senderKeyVerificationCache.putIfAbsent(
          fingerprint,
          () => MessageVerifier.verifyIncoming(
            message,
            reader: _localUser,
            pinnedKey:
                _addressBookStore.getContact(message.senderId)?.publicKey,
          ),
        );
      }
      if (verificationFutures.isNotEmpty) {
        await Future.wait(verificationFutures.values);
      }
      if (_disposed || generation != _messagesStreamGeneration) return;

      final verifiedKeys = <String, String?>{};
      for (final entry in verificationFutures.entries) {
        verifiedKeys[entry.key] = await entry.value;
      }

      final verifiedParsed = <Message>[];
      for (final message in parsed) {
        if (message.senderId != _localUser.id && !isIncoming(message)) {
          debugPrint('Dropping message not addressed to local user');
          continue;
        }
        if (isIncoming(message)) {
          final fingerprint = MessageVerifier.fingerprint(message);
          if (verifiedKeys[fingerprint] == null) {
            debugPrint(
              'Dropping unverified message ${message.id ?? '(no id)'} from ${message.senderId}',
            );
            continue;
          }
        }
        verifiedParsed.add(message);
      }

      await _addressBookStore.enrollFromMessages(
        verifiedParsed,
        localUserId: _localUser.id,
        knownUsersById: _usersById,
      );
      if (_disposed || generation != _messagesStreamGeneration) return;

      final filtered = <Message>[];
      for (final message in verifiedParsed) {
        if (isIncoming(message)) {
          final contact = _addressBookStore.getContact(message.senderId);
          final contactKey = contact?.publicKey?.trim();
          if (contact != null &&
              contact.hasPublicKey &&
              MessageVerifier.claimedSenderKey(message) != contactKey) {
            debugPrint(
              'Dropping message ${message.id ?? '(no id)'} conflicting with pinned key for ${message.senderId}',
            );
            continue;
          }
        }
        filtered.add(message);
      }
      _rawObservedMessages = List.unmodifiable(filtered);

      final active = _activeUnicastStore.activeUnicast;
      if (active != null) {
        final alreadySentTo = filtered
            .where(
              (m) =>
                  !m.deleted &&
                  m.senderId == _localUser.id &&
                  m.batchId == active.batchId &&
                  m.recipientId != null &&
                  m.recipientId!.isNotEmpty,
            )
            .map((m) => m.recipientId!);
        await _activeUnicastStore.markPeersDelivered(
          active.batchId,
          alreadySentTo,
        );
      }

      _rebuildMessages();
      _safeNotify();
    });
  }

  void _recomputeNearbyPeers() {
    if (!_manager.isSyncActive) {
      _nearbyPeers = const [];
      return;
    }
    final graph = _latestGraph ?? _safeGraphFallback();
    if (graph == null) {
      _nearbyPeers = const [];
      return;
    }
    _nearbyPeers = MeshPeerResolver.resolveReachablePeers(
      graph: graph,
      localUserId: _localUser.id,
      maxHops: _meshConfig.maxHops,
      allowCloudForDev:
          _meshConfig.devAllowCloudPeers && _includeCloudPeersForDev,
      knownUsersById: _usersById,
    );
  }

  PresenceGraph? _safeGraphFallback() {
    try {
      return _manager.ditto.presence.graph;
    } catch (_) {
      return null;
    }
  }

  /// Sends the local user's [activeUnicast] to any currently reachable mesh
  /// peers that have not yet received it, guarding against duplicate concurrent
  /// sends when presence and user streams emit back-to-back.
  Future<List<Message>> _broadcastActiveUnicastToNewPeers() async {
    if (_disposed || !_manager.isSyncActive) return const [];
    final active = _activeUnicastStore.activeUnicast;
    if (active == null) return const [];

    final batchId = active.batchId;
    final inFlight =
        _inFlightUnicastPeersByBatch.putIfAbsent(batchId, () => <String>{});
    final targets = active.selectUndeliveredPeers(
      _nearbyPeers,
      localUserId: _localUser.id,
      inFlightPeerIds: inFlight,
    );
    if (targets.isEmpty) return const [];

    for (final peer in targets) {
      inFlight.add(peer.userId);
    }

    final sent = <Message>[];
    final deliveredIds = <String>[];
    final now = DateTime.now().toUtc();

    try {
      for (final peer in targets) {
        if (_disposed || _activeUnicastStore.activeUnicast?.batchId != batchId) {
          break;
        }
        try {
          final contact = _addressBookStore.getContact(peer.userId);
          final pinnedKey = contact != null && contact.hasPublicKey
              ? contact.publicKey!.trim()
              : null;
          final nearbyKey = peer.publicKey?.trim();
          final recipientPublicKey = pinnedKey ??
              (nearbyKey != null && nearbyKey.isNotEmpty ? nearbyKey : null);
          if (recipientPublicKey == null) {
            debugPrint(
              'Skipping active unicast to ${peer.userId}: missing recipient public key',
            );
            continue;
          }
          final msg = await _repository.sendUnencryptedMessage(
            recipientId: peer.userId,
            recipientPublicKey: recipientPublicKey,
            drawing: active.drawing,
            batchId: batchId,
            timestamp: now,
          );
          if (_disposed ||
              _activeUnicastStore.activeUnicast?.batchId != batchId) {
            if (msg.id != null) {
              await _repository.deleteMessage(msg.id!, batchId: batchId);
            }
            break;
          }
          sent.add(msg);
          deliveredIds.add(peer.userId);
        } catch (e) {
          debugPrint('Failed broadcasting active unicast to ${peer.userId}: $e');
        } finally {
          inFlight.remove(peer.userId);
        }
      }
    } finally {
      for (final peer in targets) {
        inFlight.remove(peer.userId);
      }
      if (inFlight.isEmpty) {
        _inFlightUnicastPeersByBatch.remove(batchId);
      }
    }

    if (deliveredIds.isNotEmpty) {
      await _activeUnicastStore.markPeersDelivered(batchId, deliveredIds);
    }
    return sent;
  }

  /// Soft-deletes any previous outgoing unicast documents in Ditto so only one
  /// main unicast from this user stays live in the mesh at a time.
  Future<void> _retirePreviousUnicasts({String? previousBatchId}) async {
    final retiredBatches = <String>{};
    if (previousBatchId != null && previousBatchId.isNotEmpty) {
      retiredBatches.add(previousBatchId);
      await _repository.deleteUnicastBatch(previousBatchId);
    }
    for (final msg in _rawObservedMessages) {
      if (msg.deleted || msg.encrypted || msg.senderId != _localUser.id) {
        continue;
      }
      final batch = msg.batchId;
      if (batch != null && batch.isNotEmpty) {
        if (retiredBatches.add(batch)) {
          await _repository.deleteUnicastBatch(batch);
        }
      } else if (msg.id != null) {
        await _repository.deleteMessage(msg.id!);
      }
    }
  }

  /// Collapses sibling outgoing unicasts sharing the same `batchId` into a
  /// single representative [Message] so a fan-out to N nearby peers renders as
  /// one Sent card in the sender's Inbox.
  static List<Message> collapseOutgoingBatches(
    List<Message> sortedMessages, {
    required String localUserId,
  }) {
    final seenBatchIds = <String>{};
    final result = <Message>[];
    for (final message in sortedMessages) {
      final batch = message.batchId;
      if (message.senderId == localUserId && batch != null && batch.isNotEmpty) {
        if (!seenBatchIds.add(batch)) continue;
      }
      result.add(message);
    }
    return List.unmodifiable(result);
  }

  /// Builds the Inbox message list enforcing the single-main-unicast contract:
  /// - Outgoing unencrypted unicasts keep the newest wire copy per recipient
  ///   so each peer's thread shows what was sent to them, and [activeUnicast]
  ///   is appended as the representative Sent card (even when 0 peers have
  ///   come in range yet).
  /// - Incoming unencrypted unicasts keep only the newest introduction per
  ///   remote sender, while all encrypted direct messages are preserved.
  static List<Message> buildDisplayMessages(
    List<Message> sortedMessages, {
    required User localUser,
    required ActiveUnicast? activeUnicast,
  }) {
    final localUserId = localUser.id;
    final seenIncomingUnicastSenders = <String>{};
    final seenOutgoingUnicastRecipients = <String>{};
    final result = <Message>[];

    for (final message in sortedMessages) {
      if (message.deleted) continue;
      if (message.senderId == localUserId) {
        if (!message.encrypted) {
          final recipient = message.recipientId?.trim();
          if (recipient == null || recipient.isEmpty) continue;
          if (!seenOutgoingUnicastRecipients.add(recipient)) continue;
        }
        result.add(message);
        continue;
      }
      if (!message.encrypted) {
        if (!seenIncomingUnicastSenders.add(message.senderId)) continue;
      }
      result.add(message);
    }

    if (activeUnicast != null) {
      result.add(activeUnicast.toRepresentativeMessage(sender: localUser));
      result.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    }

    return List.unmodifiable(result);
  }

  User? _lookupKnownPeer(String? userId) {
    if (userId == null || userId.isEmpty) return null;
    final contact = _addressBookStore.getContact(userId);
    if (contact != null && contact.hasPublicKey) {
      return contact.toUser();
    }
    return null;
  }

  @override
  Future<Object> resolveDrawingPayload(Message message) {
    if (!message.encrypted) {
      return SynchronousFuture<Object>(message.drawing);
    }
    final cacheKey = MessageVerifier.fingerprint(message);
    return _decryptedPayloadCache.putIfAbsent(cacheKey, () async {
      try {
        final peerId = message.senderId == _localUser.id
            ? message.recipientId
            : message.senderId;
        final peer = _lookupKnownPeer(peerId);
        return await message.decryptDrawing(_localUser, peer: peer);
      } catch (e) {
        _decryptedPayloadCache.remove(cacheKey);
        rethrow;
      }
    });
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  LocalUser get localUser => _localUser;

  @override
  String get databaseId => _manager.databaseId;

  @override
  bool get isSyncActive => _manager.isSyncActive;

  @override
  MeshConfig get meshConfig => _meshConfig;

  @override
  bool get includeCloudPeersForDev =>
      _meshConfig.devAllowCloudPeers && _includeCloudPeersForDev;

  @override
  List<DiscoveredMeshPeer> get nearbyPeers => _nearbyPeers;

  @override
  List<ContactEntry> get contacts => _addressBookStore.contacts;

  @override
  ContactEntry? getContact(String userId) => _addressBookStore.getContact(userId);

  @override
  List<Message> get messages => _messages;

  @override
  Map<String, User> get usersById => _usersById;

  @override
  ActiveUnicast? get activeUnicast => _activeUnicastStore.activeUnicast;

  @override
  void setSyncActive(bool active) {
    if (active) {
      _manager.startSync();
    } else {
      _manager.stopSync();
    }
    _recomputeNearbyPeers();
    _safeNotify();
    if (active) {
      unawaited(_broadcastActiveUnicastToNewPeers());
    }
  }

  @override
  void setIncludeCloudPeersForDev(bool enabled) {
    if (!_meshConfig.devAllowCloudPeers) return;
    if (_includeCloudPeersForDev == enabled) return;
    _includeCloudPeersForDev = enabled;
    _recomputeNearbyPeers();
    _safeNotify();
    if (enabled) {
      unawaited(_broadcastActiveUnicastToNewPeers());
    }
  }

  @override
  Future<void> updateDisplayName(String name) async {
    final trimmed = name.trim();
    final safeName = trimmed.length <= MeshPeerResolver.maxDisplayNameChars
        ? trimmed
        : trimmed.substring(0, MeshPeerResolver.maxDisplayNameChars);
    final updatedUser = _localUser.user.copyWith(name: safeName);
    final updatedLocal = LocalUser(
      user: updatedUser,
      keyPair: _localUser.keyPair,
    );
    await _localUserStore.save(updatedLocal);
    final rebound = await _repository.updateLocalUser(updatedLocal);
    _localUser = updatedLocal;
    _rebuildMessages();
    if (rebound) {
      _bindMessagesStream();
    }
    _safeNotify();
  }

  @override
  Future<void> renameContact(String userId, String? nickname) =>
      _addressBookStore.setNickname(userId, nickname);

  @override
  Future<void> removeContact(String userId) async {
    _senderKeyVerificationCache.clear();
    await _addressBookStore.removeContact(userId);
  }

  @override
  Future<void> resetIdentityAndAddressBook() async {
    final previousBatchId = _activeUnicastStore.activeUnicast?.batchId;
    await _retirePreviousUnicasts(previousBatchId: previousBatchId);
    await _activeUnicastStore.clear();
    await _localUserStore.clear();
    await _addressBookStore.clear();
    _inFlightUnicastPeersByBatch.clear();
    _decryptedPayloadCache.clear();
    _senderKeyVerificationCache.clear();
    _rawObservedMessages = const [];
    _messages = const [];

    final freshLocalUser = await _localUserStore.loadOrCreate();
    _localUser = freshLocalUser;
    await _repository.updateLocalUser(freshLocalUser);
    _bindMessagesStream();
    _recomputeNearbyPeers();
    _rebuildMessages();
    _safeNotify();
  }

  @override
  Future<SendSketchResult> sendSketch(
    DrawingPayload payload, {
    ContactEntry? recipient,
  }) async {
    if (recipient != null) {
      final resolvedUser = _lookupKnownPeer(recipient.userId);
      final pubKey = resolvedUser?.publicKey;
      if (resolvedUser == null || pubKey == null || pubKey.trim().isEmpty) {
        throw StateError(
          '${recipient.displayName} has no public key saved yet; cannot encrypt.',
        );
      }
      final plaintext = payload.toJson();
      final encryptedMessage = await _repository.sendEncryptedMessage(
        recipient: resolvedUser,
        drawing: plaintext,
      );
      _decryptedPayloadCache[MessageVerifier.fingerprint(encryptedMessage)] =
          SynchronousFuture<Object>(plaintext);
      return SendSketchResult([encryptedMessage], directRecipient: recipient);
    }

    final previous = _activeUnicastStore.activeUnicast;
    final hadPrevious = previous != null;
    await _retirePreviousUnicasts(previousBatchId: previous?.batchId);

    final active = await _activeUnicastStore.setUnicast(
      drawing: payload.toJson(),
    );
    _rebuildMessages();
    _safeNotify();

    _recomputeNearbyPeers();
    final sentNow = await _broadcastActiveUnicastToNewPeers();
    return SendSketchResult(
      sentNow,
      activeUnicast: _activeUnicastStore.activeUnicast ?? active,
      replacedPreviousUnicast: hadPrevious,
    );
  }

  @override
  Future<void> clearActiveUnicast() async {
    final previous = _activeUnicastStore.activeUnicast;
    await _activeUnicastStore.clear();
    await _retirePreviousUnicasts(previousBatchId: previous?.batchId);
    _rebuildMessages();
    _safeNotify();
  }

  @override
  Future<void> markMessageSeen(String messageId) async {
    final index = _messages.indexWhere((m) => m.id == messageId);
    if (index != -1 && !_messages[index].seen) {
      final updated = List<Message>.of(_messages);
      updated[index] = updated[index].copyWith(seen: true);
      _messages = List.unmodifiable(updated);
      _safeNotify();
    }
    await _repository.markSeen(messageId);
  }

  @override
  Future<void> toggleReaction(Message message, String reactionId) async {
    final id = message.id;
    if (id == null) return;
    final asSender = message.senderId == _localUser.id;
    final asRecipient = message.recipientId == _localUser.id;
    if (!asSender && !asRecipient) return;

    final current =
        asSender ? message.senderReactions : message.recipientReactions;
    final next = List<String>.of(current);
    if (next.contains(reactionId)) {
      next.removeWhere((r) => r == reactionId);
    } else {
      next.add(reactionId);
    }

    Message patched(Message target) => asSender
        ? target.copyWith(senderReactions: next)
        : target.copyWith(recipientReactions: next);

    var changed = false;
    final raw = List<Message>.of(_rawObservedMessages);
    for (var i = 0; i < raw.length; i++) {
      if (raw[i].id == id) {
        raw[i] = patched(raw[i]);
        changed = true;
      }
    }
    final visible = List<Message>.of(_messages);
    for (var i = 0; i < visible.length; i++) {
      if (visible[i].id == id) {
        visible[i] = patched(visible[i]);
        changed = true;
      }
    }
    if (changed) {
      _rawObservedMessages = List.unmodifiable(raw);
      _messages = List.unmodifiable(visible);
      _safeNotify();
    }

    await _repository.setReactions(
      id,
      asSender: asSender,
      reactions: next,
    );
  }

  @override
  Future<void> deleteMessage(Message message) async {
    final id = message.id;
    if (id == null) return;
    _decryptedPayloadCache.remove(MessageVerifier.fingerprint(message));

    if (message.senderId == _localUser.id && !message.encrypted) {
      final recipient = message.recipientId?.trim();
      if (recipient == null || recipient.isEmpty) {
        await clearActiveUnicast();
        return;
      }
      _messages = List.unmodifiable(_messages.where((m) => m.id != id));
      _safeNotify();
      await _repository.deleteMessage(id);
      return;
    }

    final batch =
        message.senderId == _localUser.id ? message.batchId : null;
    _messages = List.unmodifiable(
      _messages.where((m) {
        if (batch != null && batch.isNotEmpty) {
          return m.batchId != batch;
        }
        return m.id != id;
      }),
    );
    _safeNotify();
    await _repository.deleteMessage(id, batchId: batch);
  }

  @override
  Future<void> disposeSession() async {
    if (_disposed) return;
    _disposed = true;
    _addressBookStore.removeListener(_onAddressBookChanged);
    _activeUnicastStore.removeListener(_onActiveUnicastChanged);
    await _presenceSub?.cancel();
    await _messagesSub?.cancel();
    await _usersSub?.cancel();
    _repository.dispose();
    await _manager.close();
    _addressBookStore.dispose();
    _activeUnicastStore.dispose();
    super.dispose();
  }
}
