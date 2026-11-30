import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/scrapbook_store.dart';
import 'package:flutter_quickstart/user.dart';

import 'support/fake_messenger_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'stores encrypted snapshots, loads newest first, scopes by owner, and removes independently',
    () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final otherOwner = await LocalUser.generate(name: 'Other');
      const store = ScrapbookStore();
      final base = DateTime.utc(2026, 1, 20, 12);

      final plaintext = sampleSketch(0.1, 0.1, 0.8, 0.8).toJson();
      final encrypted = await Message.createEncrypted(
        id: 'encrypted-1',
        sender: bob,
        recipient: alice.user,
        drawing: plaintext,
        timestamp: base,
      );
      final nearby = Message(
        id: 'nearby-1',
        senderId: bob.id,
        recipientId: alice.id,
        senderName: 'Bob',
        senderPublicKey: bob.user.publicKey,
        drawing: sampleSketch(0.2, 0.2, 0.7, 0.7).toJson(),
        timestamp: base.add(const Duration(minutes: 5)),
      );

      await store.setSaved(
        alice.id,
        ScrapbookEntry(message: encrypted, senderName: 'Bob'),
        saved: true,
      );
      await store.setSaved(
        alice.id,
        ScrapbookEntry(message: nearby, senderName: 'Bob'),
        saved: true,
      );

      final prefs = await SharedPreferences.getInstance();
      final encryptedKey = prefs.getKeys().firstWhere((key) =>
          key.contains('scrapbook.${alice.id}.') &&
          key.contains('encrypted-1'));
      final persisted = prefs.getString(encryptedKey)!;
      expect(persisted, isNot(contains('"rle"')));

      final decoded = ScrapbookEntry.fromJson(
          jsonDecode(persisted) as Map<String, dynamic>);
      expect(decoded.message.encrypted, isTrue);
      expect(decoded.message.drawing, equals(encrypted.drawing));
      final decryptedPayload = await decoded.message.decryptDrawing(bob);
      expect(jsonEncode(decryptedPayload), jsonEncode(plaintext));

      final loaded = await store.load(alice.id);
      expect(loaded, hasLength(2));
      expect(loaded.first.message.id, 'nearby-1');
      expect(loaded.last.message.id, 'encrypted-1');
      expect(loaded.first.senderName, 'Bob');
      expect(
          jsonEncode(loaded.first.message.drawing), jsonEncode(nearby.drawing));

      expect(await store.load(otherOwner.id), isEmpty);
      expect(await store.isSaved(alice.id, encrypted), isTrue);
      expect(await store.isSaved(otherOwner.id, encrypted), isFalse);

      await store.setSaved(
        alice.id,
        ScrapbookEntry(message: encrypted, senderName: 'Bob'),
        saved: true,
      );
      expect(await store.load(alice.id), hasLength(2));

      await store.setSaved(
        alice.id,
        ScrapbookEntry(message: encrypted, senderName: 'Bob'),
        saved: false,
      );
      final remaining = await store.load(alice.id);
      expect(remaining, hasLength(1));
      expect(remaining.single.message.id, 'nearby-1');
    },
  );

  test('load skips malformed records without dropping valid entries', () async {
    final owner = await LocalUser.generate(name: 'Alice');
    final sender = await LocalUser.generate(name: 'Bob');
    const store = ScrapbookStore();
    final message = Message(
      id: 'good-1',
      senderId: sender.id,
      recipientId: owner.id,
      drawing: sampleSketch(0.1, 0.1, 0.8, 0.8).toJson(),
    );
    await store.setSaved(
      owner.id,
      ScrapbookEntry(message: message, senderName: 'Bob'),
      saved: true,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('scrapbook.${owner.id}.broken', '{not-json');

    final loaded = await store.load(owner.id);
    expect(loaded, hasLength(1));
    expect(loaded.single.message.id, 'good-1');
  });
}
