import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_quickstart/address_book_store.dart';
import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/user.dart';

void main() {
  group('AddressBookStore', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('auto-enrolls peer on incoming unicast and persists across restarts',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final charlie = await LocalUser.generate(name: 'Charlie');

      final store = AddressBookStore();
      await store.load();
      expect(store.contacts, isEmpty);

      final t1 = DateTime.utc(2026, 11, 28, 22, 0);
      final incomingFromBob = Message(
        id: 'm1',
        senderId: bob.id,
        recipientId: alice.id,
        senderName: 'Bob',
        senderPublicKey: bob.user.publicKey,
        drawing: const {'strokes': []},
        timestamp: t1,
      );

      // Unaddressed message or message addressed to someone else is ignored.
      final unaddressed = Message(
        id: 'm2',
        senderId: charlie.id,
        recipientId: null,
        senderName: 'Charlie',
        drawing: const {'strokes': []},
        timestamp: t1,
      );
      final outgoingFromAlice = Message(
        id: 'm3',
        senderId: alice.id,
        recipientId: charlie.id,
        drawing: const {'strokes': []},
        timestamp: t1,
      );

      final changed = await store.enrollFromMessages(
        [incomingFromBob, unaddressed, outgoingFromAlice],
        localUserId: alice.id,
      );

      expect(changed, isTrue);
      expect(store.contacts.length, 1);
      expect(store.contacts.first.userId, bob.id);
      expect(store.contacts.first.displayName, 'Bob');
      expect(store.contacts.first.publicKey, bob.user.publicKey);

      // Re-running with identical data is a no-op (returns false).
      final repeatChanged = await store.enrollFromMessages(
        [incomingFromBob],
        localUserId: alice.id,
      );
      expect(repeatChanged, isFalse);

      // Restart store from SharedPreferences -> Bob is still enrolled.
      final reloaded = AddressBookStore();
      await reloaded.load();
      expect(reloaded.contacts.length, 1);
      expect(reloaded.getContact(bob.id)?.publicKey, bob.user.publicKey);
    });

    test('preserves local nickname when remote peer updates display name',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');

      final store = AddressBookStore();
      await store.load();

      await store.enrollFromMessages(
        [
          Message(
            id: 'm1',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: const {'strokes': []},
            timestamp: DateTime.utc(2026, 11, 28, 22, 0),
          ),
        ],
        localUserId: alice.id,
      );

      await store.setNickname(bob.id, 'Bobby');
      expect(store.getContact(bob.id)?.displayName, 'Bobby');

      // Remote name changes to "Robert" via synced User record.
      await store.enrollFromMessages(
        const [],
        localUserId: alice.id,
        knownUsersById: {
          bob.id: bob.user.copyWith(name: 'Robert'),
        },
      );

      final updated = store.getContact(bob.id)!;
      expect(updated.name, 'Robert');
      expect(updated.displayName, 'Bobby');
    });

    test(
      'removing a contact prevents old messages from resurrecting them until a newer unicast arrives',
      () async {
        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');

        final store = AddressBookStore();
        await store.load();

        final oldMsg = Message(
          id: 'm-old',
          senderId: bob.id,
          recipientId: alice.id,
          senderName: 'Bob',
          senderPublicKey: bob.user.publicKey,
          drawing: const {'strokes': []},
          timestamp: DateTime.utc(2026, 11, 28, 22, 0),
        );

        await store.enrollFromMessages([oldMsg], localUserId: alice.id);
        expect(store.contacts.length, 1);

        // User deletes Bob at 22:05.
        await store.removeContact(
          bob.id,
          now: DateTime.utc(2026, 11, 28, 22, 5),
        );
        expect(store.contacts, isEmpty);

        // Observer re-emits oldMsg -> Bob stays deleted!
        await store.enrollFromMessages([oldMsg], localUserId: alice.id);
        expect(store.contacts, isEmpty);

        // Bob sends a brand-new unicast at 22:10 -> re-enrolled!
        final newMsg = Message(
          id: 'm-new',
          senderId: bob.id,
          recipientId: alice.id,
          senderName: 'Bob Returns',
          senderPublicKey: bob.user.publicKey,
          drawing: const {'strokes': []},
          timestamp: DateTime.utc(2026, 11, 28, 22, 10),
        );
        await store.enrollFromMessages(
          [oldMsg, newMsg],
          localUserId: alice.id,
        );
        expect(store.contacts.length, 1);
        expect(store.getContact(bob.id)?.displayName, 'Bob Returns');
      },
    );

    test('the first message pins its claimed sender key', () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final store = AddressBookStore();
      await store.load();

      await store.enrollFromMessages(
        [
          Message(
            id: 'pin-first',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: const {'strokes': []},
            timestamp: DateTime.utc(2026, 11, 28, 22),
          ),
        ],
        localUserId: alice.id,
      );

      expect(store.getContact(bob.id)?.publicKey, bob.user.publicKey);
    });

    test(
      'a later message with a different key changes neither key nor metadata',
      () async {
        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final carol = await LocalUser.generate(name: 'Carol');
        final store = AddressBookStore();
        await store.load();
        final firstTime = DateTime.utc(2026, 11, 28, 22);

        await store.enrollFromMessages(
          [
            Message(
              id: 'pin-original',
              senderId: bob.id,
              recipientId: alice.id,
              senderName: 'Bob',
              senderPublicKey: bob.user.publicKey,
              drawing: const {'strokes': []},
              timestamp: firstTime,
            ),
          ],
          localUserId: alice.id,
        );

        await store.enrollFromMessages(
          [
            Message(
              id: 'pin-attack',
              senderId: bob.id,
              recipientId: alice.id,
              senderName: 'Evil Bob',
              senderPublicKey: carol.user.publicKey,
              drawing: const {'strokes': ['attack']},
              timestamp: DateTime.utc(2026, 11, 28, 23),
            ),
          ],
          localUserId: alice.id,
        );

        final contact = store.getContact(bob.id)!;
        expect(contact.publicKey, bob.user.publicKey);
        expect(contact.name, 'Bob');
        expect(contact.lastReceivedAt, firstTime);
      },
    );

    test(
      'a synced user with a different key can update name but never key',
      () async {
        final alice = await LocalUser.generate(name: 'Alice');
        final bob = await LocalUser.generate(name: 'Bob');
        final carol = await LocalUser.generate(name: 'Carol');
        final store = AddressBookStore();
        await store.load();

        await store.enrollFromMessages(
          [
            Message(
              id: 'pin-original',
              senderId: bob.id,
              recipientId: alice.id,
              senderName: 'Bob',
              senderPublicKey: bob.user.publicKey,
              drawing: const {'strokes': []},
              timestamp: DateTime.utc(2026, 11, 28, 22),
            ),
          ],
          localUserId: alice.id,
        );

        await store.enrollFromMessages(
          const [],
          localUserId: alice.id,
          knownUsersById: {
            bob.id: bob.user.copyWith(
              name: 'Robert',
              publicKey: carol.user.publicKey,
            ),
          },
        );

        final contact = store.getContact(bob.id)!;
        expect(contact.name, 'Robert');
        expect(contact.publicKey, bob.user.publicKey);
      },
    );

    test('after removal, a new message with a new key re-enrolls that key',
        () async {
      final alice = await LocalUser.generate(name: 'Alice');
      final bob = await LocalUser.generate(name: 'Bob');
      final carol = await LocalUser.generate(name: 'Carol');
      final store = AddressBookStore();
      await store.load();

      await store.enrollFromMessages(
        [
          Message(
            id: 'pin-original',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob',
            senderPublicKey: bob.user.publicKey,
            drawing: const {'strokes': []},
            timestamp: DateTime.utc(2026, 11, 28, 22),
          ),
        ],
        localUserId: alice.id,
      );
      await store.removeContact(
        bob.id,
        now: DateTime.utc(2026, 11, 28, 22, 5),
      );

      await store.enrollFromMessages(
        [
          Message(
            id: 'pin-reset',
            senderId: bob.id,
            recipientId: alice.id,
            senderName: 'Bob New Key',
            senderPublicKey: carol.user.publicKey,
            drawing: const {'strokes': []},
            timestamp: DateTime.utc(2026, 11, 28, 22, 10),
          ),
        ],
        localUserId: alice.id,
      );

      final contact = store.getContact(bob.id)!;
      expect(contact.publicKey, carol.user.publicKey);
      expect(contact.name, 'Bob New Key');
    });
  });
}
