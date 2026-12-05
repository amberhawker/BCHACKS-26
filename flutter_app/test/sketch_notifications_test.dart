import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/sketch_notifications.dart';

void main() {
  final timestamp = DateTime.utc(2026, 12, 5, 12);

  Message message({
    String id = 'msg-1',
    String senderId = 'alice',
    String? recipientId = 'me',
    bool seen = false,
    bool deleted = false,
    DateTime? createdAt,
  }) =>
      Message(
        id: id,
        senderId: senderId,
        recipientId: recipientId,
        drawing: const {'strokes': []},
        seen: seen,
        deleted: deleted,
        timestamp: createdAt ?? timestamp,
      );

  group('incomingMessagesRequiringNotification', () {
    test('selects a newly synced incoming sketch even when created earlier',
        () {
      final alerts = incomingMessagesRequiringNotification(
        messages: [
          message(createdAt: DateTime.utc(2026, 12, 4)),
        ],
        localUserId: 'me',
        previouslyObservedIds: const {},
      );

      expect(alerts.map((m) => m.id), ['msg-1']);
    });

    test('suppresses updates, outgoing, seen, deleted, and relayed messages',
        () {
      final alerts = incomingMessagesRequiringNotification(
        messages: [
          message(id: 'already-observed'),
          message(id: 'outgoing', senderId: 'me', recipientId: 'alice'),
          message(id: 'seen', seen: true),
          message(id: 'deleted', deleted: true),
          message(id: 'not-for-me', recipientId: 'someone-else'),
        ],
        localUserId: 'me',
        previouslyObservedIds: const {'already-observed'},
      );

      expect(alerts, isEmpty);
    });
  });
}
