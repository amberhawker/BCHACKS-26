import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_quickstart/message.dart';
import 'package:flutter_quickstart/sketch_notifications.dart';

void main() {
  final openedAt = DateTime.utc(2026, 12, 5, 12);

  Message message({
    String id = 'msg-1',
    String senderId = 'alice',
    String? recipientId = 'me',
    bool seen = false,
    bool deleted = false,
    DateTime? timestamp,
  }) =>
      Message(
        id: id,
        senderId: senderId,
        recipientId: recipientId,
        drawing: const {'strokes': []},
        seen: seen,
        deleted: deleted,
        timestamp: timestamp ?? openedAt.add(const Duration(seconds: 1)),
      );

  group('incomingMessagesRequiringNotification', () {
    test('selects a new unread incoming sketch', () {
      final alerts = incomingMessagesRequiringNotification(
        messages: [message()],
        localUserId: 'me',
        previouslyObservedIds: const {},
        sessionOpenedAt: openedAt,
      );

      expect(alerts.map((m) => m.id), ['msg-1']);
    });

    test('suppresses history, updates, outgoing, seen, and deleted messages',
        () {
      final alerts = incomingMessagesRequiringNotification(
        messages: [
          message(
            id: 'old-history',
            timestamp: openedAt.subtract(const Duration(seconds: 1)),
          ),
          message(id: 'already-observed'),
          message(id: 'outgoing', senderId: 'me', recipientId: 'alice'),
          message(id: 'seen', seen: true),
          message(id: 'deleted', deleted: true),
          message(id: 'not-for-me', recipientId: 'someone-else'),
        ],
        localUserId: 'me',
        previouslyObservedIds: const {'already-observed'},
        sessionOpenedAt: openedAt,
      );

      expect(alerts, isEmpty);
    });
  });
}
