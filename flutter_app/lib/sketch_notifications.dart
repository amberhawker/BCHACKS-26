import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    hide Message;

import 'message.dart';

/// Small seam over the platform notification plugin so incoming-message
/// selection stays testable and app startup never depends on a device service.
abstract class SketchNotifications {
  Future<void> initialize();
  Future<void> showIncomingSketch(Message message);
}

class LocalSketchNotifications implements SketchNotifications {
  LocalSketchNotifications([FlutterLocalNotificationsPlugin? plugin])
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  static const _channelId = 'incoming_sketches';

  @override
  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }

    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_notification'),
        iOS: DarwinInitializationSettings(),
      ),
    );
    _initialized = true;
  }

  @override
  Future<void> showIncomingSketch(Message message) async {
    if (!_initialized) return;
    final sender = message.senderName?.trim();
    final senderLabel = sender == null || sender.isEmpty ? 'Someone' : sender;
    final kind = message.encrypted ? 'an encrypted sketch' : 'a sketch';

    await _plugin.show(
      id: _notificationId(message),
      title: 'New sketch',
      body: '$senderLabel sent you $kind.',
      payload: message.id,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          'Incoming sketches',
          channelDescription: 'Alerts when a nearby peer sends you a sketch.',
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBanner: true,
          presentList: true,
          presentSound: true,
        ),
      ),
    );
  }

  int _notificationId(Message message) {
    final key = message.id ??
        '${message.senderId}:${message.timestamp.microsecondsSinceEpoch}';
    var hash = 0;
    for (final unit in key.codeUnits) {
      hash = ((hash * 31) + unit).toInt() % 0x7fffffff;
    }
    return hash;
  }
}

/// Returns newly arrived incoming messages that should alert the user.
///
/// The session-open cutoff prevents old mesh history replaying as a burst of
/// notifications when the app starts and syncs its existing Ditto store.
List<Message> incomingMessagesRequiringNotification({
  required Iterable<Message> messages,
  required String localUserId,
  required Set<String> previouslyObservedIds,
  required DateTime sessionOpenedAt,
}) {
  final alerts = <Message>[];
  for (final message in messages) {
    final id = message.id;
    if (id == null ||
        previouslyObservedIds.contains(id) ||
        message.deleted ||
        message.seen ||
        message.senderId == localUserId ||
        message.recipientId != localUserId ||
        message.timestamp.isBefore(sessionOpenedAt)) {
      continue;
    }
    alerts.add(message);
  }
  return List.unmodifiable(alerts);
}
