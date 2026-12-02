import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/message_crypto.dart';
import 'package:flutter_quickstart/message_verifier.dart';
import 'package:flutter_quickstart/user.dart';

void main() {
  group('MessageVerifier', () {
    Future<Message> signedPlaintext(
      LocalUser sender,
      LocalUser recipient,
    ) async {
      final unsigned = Message(
        id: 'plain-1',
        senderId: sender.id,
        recipientId: recipient.id,
        drawing: const {'strokes': []},
        timestamp: DateTime.utc(2026, 11, 29, 12),
        senderName: sender.user.name,
        senderPublicKey: sender.user.publicKey,
        batchId: 'batch-plain',
      );
      final auth = await MessageCrypto.authenticateUnicast(
        message: unsigned,
        sender: sender,
        recipientPublicKey: recipient.user.publicKey!,
      );
      return unsigned.copyWith(auth: auth);
    }

    test('encrypted Bob to Alice returns Bob key with no pin or matching pin',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final message = await Message.createEncrypted(
        sender: bob,
        recipient: alice.user,
        drawing: const {'secret': true},
      );

      expect(
        await MessageVerifier.verifyIncoming(message, reader: alice),
        bob.user.publicKey,
      );
      expect(
        await MessageVerifier.verifyIncoming(
          message,
          reader: alice,
          pinnedKey: bob.user.publicKey,
        ),
        bob.user.publicKey,
      );
    });

    test('encrypted forgery using Carol keypair fails with Bob pinned key',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final carol = await LocalUser.generate(name: 'Carol');
      final carolAsBob = LocalUser(
        user: User(
          id: bob.id,
          name: 'Bob',
          publicKey: carol.user.publicKey,
        ),
        keyPair: carol.keyPair,
      );
      final envelope = await MessageCrypto.encryptDrawing(
        drawing: const {'forged': true},
        sender: carolAsBob,
        recipient: alice.user,
      );
      final forged = Message(
        id: 'forged-encrypted',
        senderId: bob.id,
        recipientId: alice.id,
        drawing: envelope,
        encrypted: true,
        timestamp: DateTime.utc(2026, 11, 29, 12),
        senderName: 'Bob',
        senderPublicKey: carol.user.publicKey,
      );

      expect(
        await MessageVerifier.verifyIncoming(
          forged,
          reader: alice,
          pinnedKey: bob.user.publicKey,
        ),
        isNull,
      );
    });

    test('encrypted message with mismatched top-level sender key returns null',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final carol = await LocalUser.generate(name: 'Carol');
      final message = await Message.createEncrypted(
        sender: bob,
        recipient: alice.user,
        drawing: const {'secret': true},
      );
      final mismatched = message.copyWith(
        senderPublicKey: carol.user.publicKey,
      );

      expect(
        await MessageVerifier.verifyIncoming(mismatched, reader: alice),
        isNull,
      );
    });

    test('plaintext without auth returns null', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final message = Message(
        id: 'plain-no-auth',
        senderId: bob.id,
        recipientId: alice.id,
        drawing: const {'strokes': []},
        timestamp: DateTime.utc(2026, 11, 29, 12),
        senderName: 'Bob',
        senderPublicKey: bob.user.publicKey,
      );

      expect(
        await MessageVerifier.verifyIncoming(message, reader: alice),
        isNull,
      );
    });

    test('plaintext with valid auth returns claimed key', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final message = await signedPlaintext(bob, alice);

      expect(
        await MessageVerifier.verifyIncoming(message, reader: alice),
        bob.user.publicKey,
      );
    });

    test('plaintext with valid auth but pin mismatch returns null', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final carol = await LocalUser.generate(name: 'Carol');
      final message = await signedPlaintext(bob, alice);

      expect(
        await MessageVerifier.verifyIncoming(
          message,
          reader: alice,
          pinnedKey: carol.user.publicKey,
        ),
        isNull,
      );
    });

    test('fingerprint changes when drawing changes', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final message = await signedPlaintext(bob, alice);
      final changed = message.copyWith(drawing: const {'strokes': [1]});

      expect(
        MessageVerifier.fingerprint(message),
        isNot(MessageVerifier.fingerprint(changed)),
      );
    });

    test('fingerprint is stable across a JSON round-trip', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final message = await signedPlaintext(bob, alice);
      final roundTripped = Message.fromJson(
        jsonDecode(jsonEncode(message.toJson())) as Map<String, dynamic>,
      );

      expect(
        MessageVerifier.fingerprint(roundTripped),
        MessageVerifier.fingerprint(message),
      );
    });
  });
}
