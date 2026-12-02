import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'message.dart';
import 'user.dart';

/// Thrown when an encrypted [Message] cannot be decrypted by the given
/// [LocalUser] (for example, because the message is addressed to someone else,
/// the sender/recipient metadata was tampered with, or the ciphertext is
/// corrupted).
class MessageDecryptionException implements Exception {
  final String message;
  const MessageDecryptionException(this.message);

  @override
  String toString() => 'MessageDecryptionException: $message';
}

/// End-to-end encryption for [Message] payloads synced over the Ditto mesh.
///
/// Intermediate devices in the mesh sync and relay the encrypted [Message]
/// documents so they can reach the intended [User], while X25519 ECDH +
/// HKDF-SHA256 + ChaCha20-Poly1305 AEAD ensures only the addressed recipient
/// (and the original sender) can decrypt the drawing payload.
class MessageCrypto {
  static const int _version = 1;
  static const String _algorithm = 'x25519-chacha20-poly1305';
  static final List<int> _hkdfInfo = utf8.encode('ditto-mesh-message-v1');
  static final List<int> _unicastAuthHkdfInfo =
      utf8.encode('ditto-mesh-unicast-auth-v1');

  static final X25519 _x25519 = X25519();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final Chacha20 _cipher = Chacha20.poly1305Aead();

  /// Encrypts [drawing] for [recipient] using [sender]'s private key and
  /// [recipient]'s public key.
  ///
  /// The returned map is JSON/Ditto-compatible and binds `sender.id` and
  /// `recipient.id` as Associated Authenticated Data (AAD) so relay peers
  /// cannot tamper with the addressing or ciphertext.
  static Future<Map<String, dynamic>> encryptDrawing({
    required Object drawing,
    required LocalUser sender,
    required User recipient,
  }) async {
    final recipientPubKeyBase64 = recipient.publicKey;
    if (recipientPubKeyBase64 == null || recipientPubKeyBase64.isEmpty) {
      throw ArgumentError(
        'Recipient ${recipient.id} has no publicKey; cannot encrypt message.',
      );
    }

    final senderPubKeyBase64 = sender.user.publicKey ??
        base64Encode((await sender.keyPair.extractPublicKey()).bytes);

    final sharedKey = await _deriveSharedKey(
      localKeyPair: sender.keyPair,
      remotePublicKeyBase64: recipientPubKeyBase64,
      info: _hkdfInfo,
    );

    final plaintext = utf8.encode(jsonEncode(drawing));
    final aad = _buildAad(senderId: sender.id, recipientId: recipient.id);
    final secretBox = await _cipher.encrypt(
      plaintext,
      secretKey: sharedKey,
      aad: aad,
    );

    return {
      'v': _version,
      'alg': _algorithm,
      'senderPublicKey': senderPubKeyBase64,
      'recipientPublicKey': recipientPubKeyBase64,
      'nonce': base64Encode(secretBox.nonce),
      'ciphertext': base64Encode(secretBox.cipherText),
      'mac': base64Encode(secretBox.mac.bytes),
    };
  }

  /// Computes the authentication tag for an unencrypted unicast [message].
  ///
  /// The HMAC key is derived from the X25519 shared secret between [sender]
  /// and the recipient, so only the two endpoints can produce a valid tag for
  /// this sender/recipient pair. The canonical input binds the addressing,
  /// sender metadata, timestamp, batch, and drawing payload while excluding
  /// mutable delivery state such as seen/deleted/reactions.
  static Future<String> authenticateUnicast({
    required Message message,
    required LocalUser sender,
    required String recipientPublicKey,
  }) async {
    final macKey = await _deriveSharedKey(
      localKeyPair: sender.keyPair,
      remotePublicKeyBase64: recipientPublicKey,
      info: _unicastAuthHkdfInfo,
    );
    final mac = await Hmac.sha256().calculateMac(
      _unicastCanonicalBytes(message),
      secretKey: macKey,
    );
    return base64Encode(mac.bytes);
  }

  /// Verifies the authentication tag on an unencrypted unicast [message].
  ///
  /// Returns `false` for encrypted messages, missing or malformed tags, malformed
  /// keys, or any other authentication failure.
  static Future<bool> verifyUnicast({
    required Message message,
    required LocalUser reader,
    required String senderPublicKey,
  }) async {
    final encodedTag = message.auth;
    if (message.encrypted || encodedTag == null || encodedTag.trim().isEmpty) {
      return false;
    }

    try {
      final macKey = await _deriveSharedKey(
        localKeyPair: reader.keyPair,
        remotePublicKeyBase64: senderPublicKey,
        info: _unicastAuthHkdfInfo,
      );
      final expected = await Hmac.sha256().calculateMac(
        _unicastCanonicalBytes(message),
        secretKey: macKey,
      );
      final actual = Mac(base64Decode(encodedTag.trim()));
      return actual == expected;
    } catch (_) {
      return false;
    }
  }

  static List<int> _unicastCanonicalBytes(Message message) => utf8.encode(
        jsonEncode(
          _canonical([
            1,
            message.senderId,
            message.recipientId,
            message.senderPublicKey,
            message.senderName,
            message.batchId,
            message.timestamp.toUtc().toIso8601String(),
            message.drawing,
          ]),
        ),
      );

  static Object? _canonical(Object? value) {
    if (value is Map) {
      final entries = [
        for (final entry in value.entries)
          MapEntry(entry.key.toString(), _canonical(entry.value)),
      ]..sort((a, b) => a.key.compareTo(b.key));
      final result = <String, Object?>{};
      for (final entry in entries) {
        result[entry.key] = entry.value;
      }
      return result;
    }
    if (value is List) {
      return value.map(_canonical).toList();
    }
    if (value is double && value.isFinite && value == value.roundToDouble()) {
      return value.toInt();
    }
    return value;
  }

  /// Decrypts [message.drawing] for [reader].
  ///
  /// - If [message.encrypted] is `false`, returns [message.drawing] as-is.
  /// - If [reader] is the addressed recipient, [peer] (the sender's [User]
  ///   record) is optional: when omitted, the `senderPublicKey` embedded in the
  ///   encrypted envelope is used so decryption works even if the sender's
  ///   `User` document hasn't synced across the mesh yet. When [peer] is
  ///   provided, its `publicKey` is verified against the envelope.
  /// - If [reader] is the original sender, pass the recipient as [peer] so the
  ///   sender can also read their own sent message.
  /// - Any other user (such as an intermediate mesh relay device) receives a
  ///   [MessageDecryptionException].
  static Future<Object> decryptDrawing({
    required Message message,
    required LocalUser reader,
    User? peer,
  }) async {
    if (!message.encrypted) {
      return message.drawing;
    }

    final recipientId = message.recipientId;
    if (recipientId == null) {
      throw const MessageDecryptionException(
        'Encrypted message is missing recipientId.',
      );
    }

    final isRecipient = reader.id == recipientId;
    final isSender = reader.id == message.senderId;
    if (!isRecipient && !isSender) {
      throw MessageDecryptionException(
        'Message is not addressed to user ${reader.id}.',
      );
    }

    final rawDrawing = message.drawing;
    if (rawDrawing is! Map) {
      throw const MessageDecryptionException(
        'Encrypted drawing payload is not a valid envelope map.',
      );
    }
    final envelope = Map<String, dynamic>.from(rawDrawing);

    if (envelope['v'] != _version || envelope['alg'] != _algorithm) {
      throw MessageDecryptionException(
        'Unsupported encryption envelope: v=${envelope['v']}, alg=${envelope['alg']}',
      );
    }

    final String remotePublicKeyBase64;
    if (isRecipient) {
      final rawSenderKey = envelope['senderPublicKey'];
      final envelopeSenderKey = rawSenderKey is String ? rawSenderKey : null;
      if (peer?.publicKey != null &&
          envelopeSenderKey != null &&
          peer!.publicKey != envelopeSenderKey) {
        throw const MessageDecryptionException(
          'Sender public key does not match expected peer.',
        );
      }
      final resolvedKey = peer?.publicKey ?? envelopeSenderKey;
      if (resolvedKey == null || resolvedKey.isEmpty) {
        throw const MessageDecryptionException(
          'Missing sender public key to decrypt message.',
        );
      }
      remotePublicKeyBase64 = resolvedKey;
    } else {
      final rawRecipientKey = envelope['recipientPublicKey'];
      final envelopeRecipientKey =
          rawRecipientKey is String ? rawRecipientKey : null;
      if (peer?.publicKey != null &&
          envelopeRecipientKey != null &&
          peer!.publicKey != envelopeRecipientKey) {
        throw const MessageDecryptionException(
          'Recipient public key does not match expected peer.',
        );
      }
      final recipientKey = peer?.publicKey ?? envelopeRecipientKey;
      if (recipientKey == null || recipientKey.isEmpty) {
        throw const MessageDecryptionException(
          'Recipient peer with publicKey is required for the sender to decrypt.',
        );
      }
      remotePublicKeyBase64 = recipientKey;
    }

    try {
      final sharedKey = await _deriveSharedKey(
        localKeyPair: reader.keyPair,
        remotePublicKeyBase64: remotePublicKeyBase64,
        info: _hkdfInfo,
      );

      final secretBox = SecretBox(
        base64Decode(envelope['ciphertext'] as String),
        nonce: base64Decode(envelope['nonce'] as String),
        mac: Mac(base64Decode(envelope['mac'] as String)),
      );

      final aad = _buildAad(
        senderId: message.senderId,
        recipientId: recipientId,
      );

      final plaintext = await _cipher.decrypt(
        secretBox,
        secretKey: sharedKey,
        aad: aad,
      );

      return jsonDecode(utf8.decode(plaintext)) as Object;
    } on MessageDecryptionException {
      rethrow;
    } catch (e) {
      throw MessageDecryptionException('Failed to decrypt message: $e');
    }
  }

  static Future<SecretKey> _deriveSharedKey({
    required SimpleKeyPair localKeyPair,
    required String remotePublicKeyBase64,
    required List<int> info,
  }) async {
    final remotePublicKey = SimplePublicKey(
      base64Decode(remotePublicKeyBase64),
      type: KeyPairType.x25519,
    );
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: localKeyPair,
      remotePublicKey: remotePublicKey,
    );
    // Some X25519 backends return an all-zero secret for low-order keys.
    final secretBytes = await sharedSecret.extractBytes();
    if (secretBytes.every((byte) => byte == 0)) {
      throw ArgumentError('Invalid X25519 peer public key.');
    }
    return _hkdf.deriveKey(
      secretKey: sharedSecret,
      info: info,
    );
  }

  static List<int> _buildAad({
    required String senderId,
    required String recipientId,
  }) =>
      utf8.encode('$senderId:$recipientId');
}
