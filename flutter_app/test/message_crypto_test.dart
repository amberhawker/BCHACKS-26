import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/message_crypto.dart';
import 'package:flutter_quickstart/user.dart';

void main() {
  group('End-to-end encrypted mesh messaging', () {
    test(
      'encrypts drawing so mesh relays cannot read it, while recipient can decrypt',
      () async {
        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final charlie = await LocalUser.generate(name: 'Charlie (Relay)');

        const secretDrawing = {
          'strokes': [
            {'color': '#ff0000', 'points': [10, 20, 30, 40]},
          ],
          'caption': 'secret doodle for Bob',
        };

        // Alice creates an encrypted message addressed to Bob.
        final sent = await Message.createEncrypted(
          id: 'msg-mesh-1',
          sender: alice,
          recipient: bob.user,
          drawing: secretDrawing,
        );

        expect(sent.encrypted, true);
        expect(sent.senderId, alice.id);
        expect(sent.recipientId, bob.id);
        expect(sent.canBeReadBy(bob.user), true);
        expect(sent.canBeReadBy(alice.user), true);
        expect(sent.canBeReadBy(charlie.user), false);

        // Simulate Ditto mesh sync: serialize to JSON, relay through Charlie,
        // and deserialize on Bob's device.
        final wireJson = sent.toJson();
        final serializedWire = jsonEncode(wireJson);

        // Plaintext drawing must not appear anywhere on the wire.
        expect(serializedWire, isNot(contains('secret doodle for Bob')));
        expect(serializedWire, isNot(contains('#ff0000')));

        final relayedOnCharlie = Message.fromJson(
          jsonDecode(serializedWire) as Map<String, dynamic>,
        );
        final relayedOnBob = Message.fromJson(
          jsonDecode(serializedWire) as Map<String, dynamic>,
        );

        // Charlie (intermediate mesh device) cannot decrypt it.
        await expectLater(
          () => relayedOnCharlie.decryptDrawing(charlie),
          throwsA(isA<MessageDecryptionException>()),
        );

        // Bob can decrypt it even without Alice's User doc synced yet.
        final decryptedByBob = await relayedOnBob.decryptDrawing(bob);
        expect(decryptedByBob, equals(secretDrawing));

        // Bob can also verify against Alice's synced User record.
        final decryptedVerified = await relayedOnBob.decryptDrawing(
          bob,
          peer: alice.user,
        );
        expect(decryptedVerified, equals(secretDrawing));

        // Alice (the sender) can also read her own sent message, both with
        // and without passing Bob's User record (using embedded recipientPublicKey).
        final decryptedByAlice = await sent.decryptDrawing(
          alice,
          peer: bob.user,
        );
        expect(decryptedByAlice, equals(secretDrawing));

        final decryptedByAliceSelfContained = await sent.decryptDrawing(alice);
        expect(decryptedByAliceSelfContained, equals(secretDrawing));
      },
    );

    test(
      'relay device cannot decrypt even if it rewrites recipientId to itself',
      () async {
        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final charlie = await LocalUser.generate(name: 'Charlie');

        final sent = await Message.createEncrypted(
          sender: alice,
          recipient: bob.user,
          drawing: const {'secret': true},
        );

        // Charlie tampers with recipientId to bypass the recipient check.
        final spoofed = sent.copyWith(recipientId: charlie.id);

        await expectLater(
          () => spoofed.decryptDrawing(charlie),
          throwsA(isA<MessageDecryptionException>()),
        );
      },
    );

    test('tampered ciphertext or senderId fails authentication', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');

      final sent = await Message.createEncrypted(
        sender: alice,
        recipient: bob.user,
        drawing: const ['stroke-1'],
      );

      // Tamper with senderId (covered by AAD).
      final wrongSender = sent.copyWith(senderId: 'impostor-id');
      await expectLater(
        () => wrongSender.decryptDrawing(bob),
        throwsA(isA<MessageDecryptionException>()),
      );

      // Tamper with ciphertext bytes.
      final envelope = Map<String, dynamic>.from(sent.drawing as Map);
      final bytes = base64Decode(envelope['ciphertext'] as String);
      bytes[0] ^= 0xff;
      envelope['ciphertext'] = base64Encode(bytes);
      final tampered = sent.copyWith(drawing: envelope);

      await expectLater(
        () => tampered.decryptDrawing(bob),
        throwsA(isA<MessageDecryptionException>()),
      );
    });

    test('LocalUser private key export/restore decrypts previously sent messages',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');

      // Private key is never included in User.toJson().
      final exportedPrivateKey = await bob.exportPrivateKey();
      expect(jsonEncode(bob.user.toJson()), isNot(contains(exportedPrivateKey)));

      final sent = await Message.createEncrypted(
        sender: alice,
        recipient: bob.user,
        drawing: 'hello after restart',
      );

      // Restore Bob on app restart from synced User + local private key.
      final restoredBob = await LocalUser.fromPrivateKey(
        user: User.fromJson(bob.user.toJson()),
        privateKeyBase64: exportedPrivateKey,
      );

      final decrypted = await sent.decryptDrawing(restoredBob);
      expect(decrypted, 'hello after restart');
    });

    test('unencrypted broadcast message remains readable by any user', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final charlie = await LocalUser.generate(name: 'Charlie');

      final broadcast = Message.fromUsers(
        sender: alice.user,
        drawing: const {'public': 'hello mesh'},
      );

      expect(broadcast.encrypted, false);
      expect(broadcast.canBeReadBy(charlie.user), true);
      expect(
        await broadcast.decryptDrawing(charlie),
        equals(const {'public': 'hello mesh'}),
      );
    });
  });

  group('Authenticated plaintext unicasts', () {
    Future<Message> signedUnicast(
      LocalUser sender,
      LocalUser recipient, {
      Object drawing = const {'strokes': []},
      String? senderName,
      String? batchId,
      DateTime? timestamp,
    }) async {
      final unsigned = Message(
        id: 'unicast-test',
        senderId: sender.id,
        recipientId: recipient.id,
        drawing: drawing,
        timestamp: timestamp ?? DateTime.utc(2026, 11, 29, 12),
        senderName: senderName ?? sender.user.name,
        senderPublicKey: sender.user.publicKey,
        batchId: batchId ?? 'batch-1',
      );
      final auth = await MessageCrypto.authenticateUnicast(
        message: unsigned,
        sender: sender,
        recipientPublicKey: recipient.user.publicKey!,
      );
      return unsigned.copyWith(auth: auth);
    }

    test('Alice to Bob round-trip verifies', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');

      final signed = await signedUnicast(alice, bob);

      expect(
        await MessageCrypto.verifyUnicast(
          message: signed,
          reader: bob,
          senderPublicKey: alice.user.publicKey!,
        ),
        isTrue,
      );
    });

    test('verification fails when any authenticated field is tampered with',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final carol = await LocalUser.generate(name: 'Carol');
      final signed = await signedUnicast(alice, bob);

      final tampered = <String, Message>{
        'drawing': signed.copyWith(drawing: const {'strokes': [1]}),
        'senderId': signed.copyWith(senderId: carol.id),
        'recipientId': signed.copyWith(recipientId: carol.id),
        'senderPublicKey':
            signed.copyWith(senderPublicKey: carol.user.publicKey),
        'senderName': signed.copyWith(senderName: 'Mallory'),
        'batchId': signed.copyWith(batchId: 'batch-2'),
        'timestamp': signed.copyWith(
          timestamp: signed.timestamp.add(const Duration(seconds: 1)),
        ),
      };

      for (final entry in tampered.entries) {
        expect(
          await MessageCrypto.verifyUnicast(
            message: entry.value,
            reader: bob,
            senderPublicKey: alice.user.publicKey!,
          ),
          isFalse,
          reason: entry.key,
        );
      }
    });

    test('verification fails when auth is missing', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final signed = await signedUnicast(alice, bob);
      final unsigned = Message(
        id: signed.id,
        senderId: signed.senderId,
        recipientId: signed.recipientId,
        drawing: signed.drawing,
        timestamp: signed.timestamp,
        senderName: signed.senderName,
        senderPublicKey: signed.senderPublicKey,
        batchId: signed.batchId,
      );

      expect(
        await MessageCrypto.verifyUnicast(
          message: unsigned,
          reader: bob,
          senderPublicKey: alice.user.publicKey!,
        ),
        isFalse,
      );
    });

    test('third party cannot forge a tag for a message claiming another sender',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final carol = await LocalUser.generate(name: 'Carol');

      final forged = Message(
        id: 'forged',
        senderId: bob.id,
        recipientId: alice.id,
        drawing: const {'strokes': ['carol wrote this']},
        timestamp: DateTime.utc(2026, 11, 29, 12),
        senderName: 'Bob',
        senderPublicKey: bob.user.publicKey,
      );
      final carolTag = await MessageCrypto.authenticateUnicast(
        message: forged,
        sender: carol,
        recipientPublicKey: alice.user.publicKey!,
      );
      final taggedForgery = forged.copyWith(auth: carolTag);

      expect(
        await MessageCrypto.verifyUnicast(
          message: taggedForgery,
          reader: alice,
          senderPublicKey: bob.user.publicKey!,
        ),
        isFalse,
      );
    });

    test('canonicalization survives reordered maps and integral doubles',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final signed = await signedUnicast(
        alice,
        bob,
        drawing: const {
          'z': 2,
          'a': {'x': 1, 'y': 'same'},
        },
      );
      final canonicalEquivalent = signed.copyWith(
        drawing: {
          'a': {'y': 'same', 'x': 1.0},
          'z': 2.0,
        },
      );

      expect(
        await MessageCrypto.verifyUnicast(
          message: canonicalEquivalent,
          reader: bob,
          senderPublicKey: alice.user.publicKey!,
        ),
        isTrue,
      );
    });

    test('auth survives a JSON round-trip', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final signed = await signedUnicast(
        alice,
        bob,
        drawing: const {
          'strokes': [
            {'width': 2, 'points': [0, 1, 2]},
          ],
        },
      );

      final decoded = Message.fromJson(
        jsonDecode(jsonEncode(signed.toJson())) as Map<String, dynamic>,
      );

      expect(decoded.auth, signed.auth);
      expect(
        await MessageCrypto.verifyUnicast(
          message: decoded,
          reader: bob,
          senderPublicKey: alice.user.publicKey!,
        ),
        isTrue,
      );
    });
  });
}
