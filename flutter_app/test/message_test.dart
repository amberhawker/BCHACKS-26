import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_quickstart/message.dart';

void main() {
  group('Message model', () {
    test('defaults seen, deleted, and UTC timestamp when omitted', () {
      final before = DateTime.now().toUtc();
      final message = Message(
        senderId: 'user-alice',
        drawing: const {'strokes': []},
      );
      final after = DateTime.now().toUtc();

      expect(message.id, isNull);
      expect(message.senderId, 'user-alice');
      expect(message.recipientId, isNull);
      expect(message.drawing, const {'strokes': []});
      expect(message.seen, false);
      expect(message.deleted, false);
      expect(message.timestamp.isUtc, true);
      expect(
        message.timestamp.isAfter(before) ||
            message.timestamp.isAtSameMomentAs(before),
        true,
      );
      expect(
        message.timestamp.isBefore(after) ||
            message.timestamp.isAtSameMomentAs(after),
        true,
      );
    });

    test('fromJson creates a Message with correct fields', () {
      final json = {
        '_id': 'msg-1',
        'senderId': 'user-alice',
        'recipientId': 'user-bob',
        'drawing': {
          'strokes': [
            [0, 0, 10, 10],
          ],
        },
        'seen': true,
        'deleted': false,
        'timestamp': '2026-11-28T20:00:00.000Z',
      };

      final message = Message.fromJson(json);

      expect(message.id, 'msg-1');
      expect(message.senderId, 'user-alice');
      expect(message.recipientId, 'user-bob');
      expect(message.drawing, json['drawing']);
      expect(message.seen, true);
      expect(message.deleted, false);
      expect(message.timestamp, DateTime.utc(2026, 11, 28, 20));
    });

    test('toJson produces correct map and omits null id', () {
      final timestamp = DateTime.utc(2026, 11, 28, 20, 30);
      final message = Message(
        senderId: 'user-alice',
        recipientId: 'user-bob',
        drawing: 'base64-or-svg',
        seen: false,
        deleted: false,
        timestamp: timestamp,
      );

      final json = message.toJson();

      expect(json.containsKey('_id'), false);
      expect(json['senderId'], 'user-alice');
      expect(json['recipientId'], 'user-bob');
      expect(json['drawing'], 'base64-or-svg');
      expect(json['seen'], false);
      expect(json['deleted'], false);
      expect(json['timestamp'], '2026-11-28T20:30:00.000Z');
    });

    test('fromJson and toJson roundtrip', () {
      final original = {
        '_id': 'msg-rt-1',
        'senderId': 'user-alice',
        'recipientId': null,
        'drawing': [1, 2, 3],
        'seen': true,
        'deleted': true,
        'timestamp': '2026-11-28T21:15:00.000Z',
      };

      final message = Message.fromJson(original);
      final result = message.toJson();

      expect(result, equals(original));
    });

    test('copyWith updates specified fields', () {
      final timestamp = DateTime.utc(2026, 11, 28, 20);
      final original = Message(
        id: 'msg-1',
        senderId: 'user-alice',
        recipientId: 'user-bob',
        drawing: const {},
        timestamp: timestamp,
      );

      final updated = original.copyWith(seen: true, deleted: true);

      expect(updated.id, 'msg-1');
      expect(updated.senderId, 'user-alice');
      expect(updated.recipientId, 'user-bob');
      expect(updated.seen, true);
      expect(updated.deleted, true);
      expect(updated.timestamp, timestamp);
    });

    test('reaction lists round-trip through JSON', () {
      final original = {
        '_id': 'msg-react-1',
        'senderId': 'user-alice',
        'recipientId': 'user-bob',
        'drawing': const {},
        'seen': false,
        'deleted': false,
        'timestamp': '2026-11-28T21:15:00.000Z',
        'senderReactions': ['heart', 'star'],
        'recipientReactions': ['laugh'],
      };

      final message = Message.fromJson(original);

      expect(message.senderReactions, ['heart', 'star']);
      expect(message.recipientReactions, ['laugh']);
      expect(message.toJson(), equals(original));
    });

    test('reaction fields default empty and skip non-string entries', () {
      final missing = Message.fromJson({
        'senderId': 'user-alice',
        'recipientId': 'user-bob',
        'drawing': const {},
        'timestamp': '2026-11-28T21:15:00.000Z',
      });
      expect(missing.senderReactions, isEmpty);
      expect(missing.recipientReactions, isEmpty);
      expect(missing.toJson().containsKey('senderReactions'), isFalse);
      expect(missing.toJson().containsKey('recipientReactions'), isFalse);

      final mixed = Message.fromJson({
        'senderId': 'user-alice',
        'recipientId': 'user-bob',
        'drawing': const {},
        'timestamp': '2026-11-28T21:15:00.000Z',
        'senderReactions': ['heart', 4, null, 'wow'],
        'recipientReactions': 'not-a-list',
      });
      expect(mixed.senderReactions, ['heart', 'wow']);
      expect(mixed.recipientReactions, isEmpty);
    });

    test('reactionsBy returns sender, recipient, or empty for a stranger', () {
      final message = Message(
        senderId: 'user-alice',
        recipientId: 'user-bob',
        drawing: const {},
        senderReactions: const ['heart'],
        recipientReactions: const ['wow', 'star'],
      );

      expect(message.reactionsBy('user-alice'), ['heart']);
      expect(message.reactionsBy('user-bob'), ['wow', 'star']);
      expect(message.reactionsBy('user-carol'), isEmpty);
      expect(message.allReactions, ['heart', 'wow', 'star']);
    });

    test('auth round-trips through JSON and copyWith', () {
      final message = Message.fromJson({
        'senderId': 'user-alice',
        'recipientId': 'user-bob',
        'drawing': const {},
        'timestamp': '2026-11-28T21:15:00.000Z',
        'auth': 'dGFn',
      });

      expect(message.auth, 'dGFn');
      expect(message.toJson()['auth'], 'dGFn');
      expect(message.copyWith(auth: 'bmV3').auth, 'bmV3');
    });
  });
}
