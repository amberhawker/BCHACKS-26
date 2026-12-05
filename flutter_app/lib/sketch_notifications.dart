import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    hide Message;
import 'package:shared_preferences/shared_preferences.dart';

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
  SharedPreferences? _prefs;
  final Set<String> _notifiedMessageKeys = <String>{};

  static const _channelId = 'incoming_sketches';
  static const _notifiedMessageKeysPreference = 'notified_message_keys';
  static const _maxNotifiedMessageKeys = 500;

  @override
  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }

    _prefs = await SharedPreferences.getInstance();
    _notifiedMessageKeys.addAll(
      _prefs!.getStringList(_notifiedMessageKeysPreference) ?? const [],
    );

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
    final notificationKey = _messageKey(message);
    if (_notifiedMessageKeys.contains(notificationKey)) return;
    _notifiedMessageKeys.add(notificationKey);

    final sender = message.senderName?.trim();
    final senderLabel = sender == null || sender.isEmpty ? 'Someone' : sender;
    final kind = message.encrypted ? 'an encrypted sketch' : 'a sketch';

    try {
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
      while (_notifiedMessageKeys.length > _maxNotifiedMessageKeys) {
        _notifiedMessageKeys.remove(_notifiedMessageKeys.first);
      }
      await _prefs?.setStringList(
        _notifiedMessageKeysPreference,
        _notifiedMessageKeys.toList(),
      );
    } catch (_) {
      _notifiedMessageKeys.remove(notificationKey);
      rethrow;
    }
  }

  String _messageKey(Message message) =>
      message.id ??
      '${message.senderId}:${message.recipientId}:${message.timestamp.microsecondsSinceEpoch}';

  int _notificationId(Message message) {
    final key = _messageKey(message);
    var hash = 0;
    for (final unit in key.codeUnits) {
      hash = ((hash * 31) + unit).toInt() % 0x7fffffff;
    }
    return hash;
  }
}

/// Returns newly arrived incoming messages that should alert the user.
///
/// A message with a previously unseen document ID is a new delivery even when
/// its sender-side creation timestamp is old. [LocalSketchNotifications]
/// persists delivered alert keys so restarts do not notify for it again.
List<Message> incomingMessagesRequiringNotification({
  required Iterable<Message> messages,
  required String localUserId,
  required Set<String> previouslyObservedIds,
}) {
  final alerts = <Message>[];
  for (final message in messages) {
    final id = message.id;
    if (id == null ||
        previouslyObservedIds.contains(id) ||
        message.deleted ||
        message.seen ||
        message.senderId == localUserId ||
        message.recipientId != localUserId) {
      continue;
    }
    alerts.add(message);
  }
  return List.unmodifiable(alerts);
}
