import 'dart:convert';

import 'message.dart';
import 'message_crypto.dart';
import 'user.dart';

/// Pure sender-key verification helpers for messages received from the mesh.
class MessageVerifier {
  /// The public key a message claims for its sender: the encrypted envelope's
  /// `senderPublicKey` for encrypted messages, or the top-level
  /// `senderPublicKey` for plaintext messages.
  static String? claimedSenderKey(Message message) {
    final Object? raw;
    if (message.encrypted) {
      final drawing = message.drawing;
      raw = drawing is Map ? drawing['senderPublicKey'] : null;
    } else {
      raw = message.senderPublicKey;
    }
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Stable content fingerprint for verification/decryption caches.
  ///
  /// Mutable delivery state (seen/deleted/reactions) is deliberately excluded,
  /// while the payload, authentication tag, addressing, sender metadata, and
  /// encrypted flag are canonicalized so Ditto/JSON map ordering does not
  /// change the fingerprint.
  static String fingerprint(Message message) => jsonEncode(
        _canonical([
          message.id,
          message.senderId,
          message.recipientId,
          message.senderPublicKey,
          message.senderName,
          message.batchId,
          message.timestamp.toUtc().toIso8601String(),
          message.drawing,
          message.encrypted,
          message.auth,
        ]),
      );

  /// Verifies an incoming message addressed to [reader] and returns the
  /// authenticated sender public key, or `null` if it cannot be verified.
  ///
  /// When [pinnedKey] is provided, the message's claimed key must exactly match
  /// it before cryptographic verification is attempted.
  static Future<String?> verifyIncoming(
    Message message, {
    required LocalUser reader,
    String? pinnedKey,
  }) async {
    if (message.recipientId != reader.id || message.senderId == reader.id) {
      return null;
    }

    final claimed = claimedSenderKey(message);
    if (claimed == null) return null;
    if (pinnedKey != null && claimed != pinnedKey) return null;

    if (message.encrypted) {
      final topLevelKey = message.senderPublicKey?.trim();
      if (topLevelKey != null &&
          topLevelKey.isNotEmpty &&
          topLevelKey != claimed) {
        return null;
      }
      try {
        await MessageCrypto.decryptDrawing(
          message: message,
          reader: reader,
          peer: User(id: message.senderId, publicKey: claimed),
        );
        return claimed;
      } catch (_) {
        return null;
      }
    }

    final valid = await MessageCrypto.verifyUnicast(
      message: message,
      reader: reader,
      senderPublicKey: claimed,
    );
    return valid ? claimed : null;
  }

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
}
