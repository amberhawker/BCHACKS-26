import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flutter/foundation.dart';

import 'mesh_peer_resolver.dart';
import 'message.dart';
import 'message_crypto.dart';
import 'user.dart';

/// Owns the `users` and `messages` collections plus Ditto `presence` metadata
/// against a ready [Ditto] instance.
///
/// Mesh relay design:
/// - Subscriptions sync **all** `users` and `messages` documents across peers
///   so intermediate devices automatically store-and-forward messages across
///   multi-hop P2P links.
/// - Unaddressed messages are fanned out as individual unencrypted unicast
///   documents (`recipientId = peer.userId`, `encrypted = false`) to every peer
///   currently reachable within `maxHops` in the [PresenceGraph].
/// - Local observers only surface messages explicitly addressed to or sent by
///   the current [LocalUser].
class MessagesRepository {
  final Ditto _ditto;
  LocalUser _localUser;

  SyncSubscription? _usersSubscription;
  SyncSubscription? _messagesSubscription;
  StoreObserver? _usersObserver;
  StoreObserver? _messagesObserver;
  PresenceObserver? _presenceObserver;

  final StreamController<PresenceGraph> _presenceController =
      StreamController<PresenceGraph>.broadcast();
  PresenceGraph? _latestPresenceGraph;

  MessagesRepository(this._ditto, {required LocalUser localUser})
      : _localUser = localUser;

  LocalUser get localUser => _localUser;

  PresenceGraph? get latestPresenceGraph => _latestPresenceGraph;

  Stream<PresenceGraph> get presenceChanges => _presenceController.stream;

  /// Registers mesh-wide sync subscriptions, local store observers, and
  /// presence metadata/observation.
  void start() {
    _publishPresenceMetadata();

    _usersSubscription = _ditto.sync.registerSubscription(
      "SELECT * FROM users",
    );
    _messagesSubscription = _ditto.sync.registerSubscription(
      "SELECT * FROM messages",
    );

    _usersObserver = _ditto.store.registerObserver(
      "SELECT * FROM users WHERE NOT deleted",
    );
    _registerMessagesObserver();

    _presenceObserver = _ditto.presence.observe((graph) {
      _latestPresenceGraph = graph;
      if (!_presenceController.isClosed) {
        _presenceController.add(graph);
      }
    });
  }

  void _registerMessagesObserver() {
    _messagesObserver?.cancel();
    _messagesObserver = _ditto.store.registerObserver(
      "SELECT * FROM messages WHERE NOT deleted "
      "AND (recipientId = :userId OR senderId = :userId) "
      "ORDER BY timestamp DESC",
      arguments: {"userId": _localUser.id},
    );
  }

  void _publishPresenceMetadata() {
    _ditto.presence.peerMetadata = MeshPeerResolver.buildLocalPeerMetadata(
      _localUser.user,
    );
  }

  /// Stream of active users discovered in the mesh.
  Stream<QueryResult>? get userChanges => _usersObserver?.changes;

  /// Stream of unicast messages addressed to or sent by [localUser].
  Stream<QueryResult>? get messageChanges => _messagesObserver?.changes;

  /// Updates the cached [LocalUser] (for example after changing display name or
  /// resetting local identity), refreshes `ditto.presence.peerMetadata`, and
  /// publishes the updated public [User] profile to Ditto.
  ///
  /// Returns `true` if `localUser.id` changed and [messageChanges] was rebound
  /// to a new observer.
  Future<bool> updateLocalUser(LocalUser updated) async {
    final idChanged = _localUser.id != updated.id;
    _localUser = updated;
    _publishPresenceMetadata();
    if (idChanged && _messagesObserver != null) {
      _registerMessagesObserver();
    }
    await upsertUser(updated.user);
    return idChanged;
  }

  /// Publishes [user]'s public profile (including its public key, never its
  /// private key) to the Ditto mesh.
  Future<void> upsertUser(User user) async {
    await _ditto.store.execute(
      "INSERT INTO users DOCUMENTS (:user) ON ID CONFLICT DO UPDATE",
      arguments: {"user": user.toJson()},
    );
  }

  /// Inserts a single authenticated, unencrypted unicast [Message] addressed to
  /// [recipientId], readable by any mesh participant but forgeable only by the
  /// two endpoints sharing the X25519 secret.
  Future<Message> sendUnencryptedMessage({
    required String recipientId,
    required String recipientPublicKey,
    required Object drawing,
    String? batchId,
    DateTime? timestamp,
  }) async {
    final trimmedName = _localUser.user.name.trim();
    final unsigned = Message(
      id: generateId(),
      senderId: _localUser.id,
      recipientId: recipientId,
      drawing: drawing,
      encrypted: false,
      timestamp: timestamp,
      senderName: trimmedName.isEmpty ? null : trimmedName,
      senderPublicKey: _localUser.user.publicKey,
      batchId: batchId,
    );
    final auth = await MessageCrypto.authenticateUnicast(
      message: unsigned,
      sender: _localUser,
      recipientPublicKey: recipientPublicKey,
    );
    final message = unsigned.copyWith(auth: auth);
    await _ditto.store.execute(
      "INSERT INTO messages DOCUMENTS (:message)",
      arguments: {"message": message.toJson()},
    );
    return message;
  }

  /// Fans out one unencrypted unicast [Message] per peer in [peers], sharing a
  /// common [batchId] so all deliveries of a user's active main unicast stay
  /// grouped under a single introduction batch.
  Future<List<Message>> sendNearbyUnicasts({
    required Iterable<DiscoveredMeshPeer> peers,
    required Object drawing,
    String? batchId,
    DateTime? timestamp,
  }) async {
    final targetKeys = <String, String>{};
    for (final peer in peers) {
      if (peer.userId.isEmpty || peer.userId == _localUser.id) continue;
      final key = peer.publicKey?.trim();
      if (key == null || key.isEmpty) {
        debugPrint(
          'Skipping unauthenticated nearby unicast to ${peer.userId}: missing public key',
        );
        continue;
      }
      targetKeys.putIfAbsent(peer.userId, () => key);
    }
    if (targetKeys.isEmpty) return const [];

    final sharedBatchId =
        (batchId != null && batchId.isNotEmpty) ? batchId : generateId();
    final now = (timestamp ?? DateTime.now()).toUtc();
    final sent = <Message>[];

    for (final targetUserId in targetKeys.keys) {
      final msg = await sendUnencryptedMessage(
        recipientId: targetUserId,
        recipientPublicKey: targetKeys[targetUserId]!,
        drawing: drawing,
        batchId: sharedBatchId,
        timestamp: now,
      );
      sent.add(msg);
    }
    return sent;
  }

  /// Soft-deletes all outgoing copies belonging to [batchId], for explicit
  /// user-initiated batch deletion and the identity-reset privacy wipe.
  Future<void> deleteUnicastBatch(String batchId) async {
    if (batchId.isEmpty) return;
    await _ditto.store.execute(
      "UPDATE messages SET deleted = true "
      "WHERE senderId = :userId AND batchId = :batchId",
      arguments: {"userId": _localUser.id, "batchId": batchId},
    );
  }

  /// Encrypts [drawing] for [recipient] and inserts the resulting [Message]
  /// into Ditto for multi-hop mesh delivery.
  Future<Message> sendEncryptedMessage({
    required User recipient,
    required Object drawing,
  }) async {
    final message = await Message.createEncrypted(
      id: generateId(),
      sender: _localUser,
      recipient: recipient,
      drawing: drawing,
    );
    await _ditto.store.execute(
      "INSERT INTO messages DOCUMENTS (:message)",
      arguments: {"message": message.toJson()},
    );
    return message;
  }

  /// Marks a message as seen.
  Future<void> markSeen(String id) async {
    await _ditto.store.execute(
      "UPDATE messages SET seen = true WHERE _id = :id",
      arguments: {"id": id},
    );
  }

  /// Replaces the reaction list owned by one side of a 1:1 message.
  Future<void> setReactions(
    String id, {
    required bool asSender,
    required List<String> reactions,
  }) async {
    await _ditto.store.execute(
      asSender
          ? "UPDATE messages SET senderReactions = :reactions WHERE _id = :id"
          : "UPDATE messages SET recipientReactions = :reactions WHERE _id = :id",
      arguments: {"id": id, "reactions": reactions},
    );
  }

  /// Soft-deletes a message (and any sibling copies if [batchId] is provided
  /// for an outgoing nearby-unicast batch).
  Future<void> deleteMessage(String id, {String? batchId}) async {
    if (batchId != null && batchId.isNotEmpty) {
      await _ditto.store.execute(
        "UPDATE messages SET deleted = true "
        "WHERE senderId = :userId AND batchId = :batchId",
        arguments: {"userId": _localUser.id, "batchId": batchId},
      );
      return;
    }
    await _ditto.store.execute(
      "UPDATE messages SET deleted = true WHERE _id = :id",
      arguments: {"id": id},
    );
  }

  /// Cancels all subscriptions and observers on teardown.
  void dispose() {
    _presenceObserver?.stop();
    _usersObserver?.cancel();
    _messagesObserver?.cancel();
    _usersSubscription?.cancel();
    _messagesSubscription?.cancel();
    _presenceObserver = null;
    _usersObserver = null;
    _messagesObserver = null;
    _usersSubscription = null;
    _messagesSubscription = null;
    _presenceController.close();
  }
}
