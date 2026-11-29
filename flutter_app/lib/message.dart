import 'message_crypto.dart';
import 'user.dart';

/// A drawing message synced via Ditto.
///
/// Ditto does not expose a user-queryable document creation timestamp (its
/// internal Hybrid Logical Clock is used only for CRDT conflict resolution),
/// so [timestamp] is stored explicitly as a UTC ISO-8601 string.
///
/// For private messages that mesh through intermediate devices, construct the
/// message with [Message.createEncrypted] so [drawing] holds an end-to-end
/// encrypted envelope that relay peers can sync but cannot read.
class Message {
  final String? id;
  final String senderId;
  final String? recipientId;
  final Object drawing;
  final bool encrypted;
  final bool seen;
  final bool deleted;
  final DateTime timestamp;
  final List<String> senderReactions;
  final List<String> recipientReactions;

  /// Optional sender display name attached on outgoing unicasts so peers can
  /// identify and enroll the sender immediately upon receipt.
  final String? senderName;

  /// Optional base64 X25519 public key attached on unencrypted nearby unicasts
  /// so recipients can address encrypted messages back without waiting on the
  /// `users` collection.
  final String? senderPublicKey;

  /// Optional base64 HMAC authenticating an unencrypted unicast using the
  /// sender/recipient X25519 shared secret.
  final String? auth;

  /// Optional identifier grouping multiple nearby-unicast copies created from
  /// a single unaddressed send action.
  final String? batchId;

  Message({
    this.id,
    required this.senderId,
    this.recipientId,
    required this.drawing,
    this.encrypted = false,
    this.seen = false,
    this.deleted = false,
    this.senderReactions = const [],
    this.recipientReactions = const [],
    DateTime? timestamp,
    this.senderName,
    this.senderPublicKey,
    this.auth,
    this.batchId,
  }) : timestamp = timestamp ?? DateTime.now().toUtc();

  /// Creates an unencrypted [Message] addressed using [User] instances instead
  /// of raw IDs.
  factory Message.fromUsers({
    String? id,
    required User sender,
    User? recipient,
    required Object drawing,
    bool seen = false,
    bool deleted = false,
    DateTime? timestamp,
    String? batchId,
  }) =>
      Message(
        id: id,
        senderId: sender.id,
        recipientId: recipient?.id,
        drawing: drawing,
        seen: seen,
        deleted: deleted,
        timestamp: timestamp,
        senderName: sender.name.trim().isEmpty ? null : sender.name.trim(),
        senderPublicKey: sender.publicKey,
        batchId: batchId,
      );

  /// Creates an end-to-end encrypted [Message] addressed from [sender] to
  /// [recipient].
  ///
  /// Intermediate devices in the Ditto mesh can sync and forward the resulting
  /// document, but only [recipient] (and [sender]) can decrypt [drawing].
  static Future<Message> createEncrypted({
    String? id,
    required LocalUser sender,
    required User recipient,
    required Object drawing,
    bool seen = false,
    bool deleted = false,
    DateTime? timestamp,
  }) async {
    final encryptedEnvelope = await MessageCrypto.encryptDrawing(
      drawing: drawing,
      sender: sender,
      recipient: recipient,
    );
    final trimmedName = sender.user.name.trim();
    return Message(
      id: id,
      senderId: sender.id,
      recipientId: recipient.id,
      drawing: encryptedEnvelope,
      encrypted: true,
      seen: seen,
      deleted: deleted,
      timestamp: timestamp,
      senderName: trimmedName.isEmpty ? null : trimmedName,
      senderPublicKey: sender.user.publicKey,
    );
  }

  /// Decrypts [drawing] for [reader], or returns [drawing] directly if this
  /// message is not encrypted.
  ///
  /// Throws [MessageDecryptionException] if [reader] is not addressed by this
  /// message or if the payload cannot be authenticated.
  Future<Object> decryptDrawing(LocalUser reader, {User? peer}) =>
      MessageCrypto.decryptDrawing(
        message: this,
        reader: reader,
        peer: peer,
      );

  /// Returns `true` if this message was sent by [user].
  bool isFrom(User user) => senderId == user.id;

  /// Returns `true` if this message is addressed to [user].
  bool isFor(User user) => recipientId == user.id;

  static List<String> _reactionList(Object? value) => [
        if (value is List)
          for (final item in value)
            if (item is String) item,
      ];

  /// Returns the reaction ids written by [userId]'s side of this 1:1 message.
  List<String> reactionsBy(String userId) {
    if (senderId == userId) return senderReactions;
    if (recipientId == userId) return recipientReactions;
    return const [];
  }

  /// Both participants' reaction ids, for rendering.
  List<String> get allReactions => [...senderReactions, ...recipientReactions];

  /// Returns `true` if [user] is allowed to read this message (either it is
  /// unencrypted, or [user] is the sender or addressed recipient).
  bool canBeReadBy(User user) => !encrypted || isFrom(user) || isFor(user);

  factory Message.fromJson(Map<String, dynamic> json) => Message(
        id: json['_id'] as String?,
        senderId: json['senderId'] as String,
        recipientId: json['recipientId'] as String?,
        drawing: json['drawing'] as Object,
        encrypted: json['encrypted'] as bool? ?? false,
        seen: json['seen'] as bool? ?? false,
        deleted: json['deleted'] as bool? ?? false,
        timestamp: DateTime.parse(json['timestamp'] as String),
        senderName: json['senderName'] as String?,
        senderPublicKey: json['senderPublicKey'] as String?,
        auth: json['auth'] as String?,
        batchId: json['batchId'] as String?,
        senderReactions: _reactionList(json['senderReactions']),
        recipientReactions: _reactionList(json['recipientReactions']),
      );

  Map<String, dynamic> toJson() => {
        if (id != null) '_id': id,
        'senderId': senderId,
        'recipientId': recipientId,
        'drawing': drawing,
        if (encrypted) 'encrypted': true,
        'seen': seen,
        'deleted': deleted,
        'timestamp': timestamp.toUtc().toIso8601String(),
        if (senderName != null) 'senderName': senderName,
        if (senderPublicKey != null) 'senderPublicKey': senderPublicKey,
        if (auth != null) 'auth': auth,
        if (batchId != null) 'batchId': batchId,
        if (senderReactions.isNotEmpty) 'senderReactions': senderReactions,
        if (recipientReactions.isNotEmpty)
          'recipientReactions': recipientReactions,
      };

  Message copyWith({
    String? id,
    String? senderId,
    String? recipientId,
    Object? drawing,
    bool? encrypted,
    bool? seen,
    bool? deleted,
    DateTime? timestamp,
    String? senderName,
    String? senderPublicKey,
    String? auth,
    String? batchId,
    List<String>? senderReactions,
    List<String>? recipientReactions,
  }) =>
      Message(
        id: id ?? this.id,
        senderId: senderId ?? this.senderId,
        recipientId: recipientId ?? this.recipientId,
        drawing: drawing ?? this.drawing,
        encrypted: encrypted ?? this.encrypted,
        seen: seen ?? this.seen,
        deleted: deleted ?? this.deleted,
        timestamp: timestamp ?? this.timestamp,
        senderName: senderName ?? this.senderName,
        senderPublicKey: senderPublicKey ?? this.senderPublicKey,
        auth: auth ?? this.auth,
        batchId: batchId ?? this.batchId,
        senderReactions: senderReactions ?? this.senderReactions,
        recipientReactions: recipientReactions ?? this.recipientReactions,
      );
}
