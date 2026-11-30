import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'message.dart';

class ScrapbookEntry {
  final Message message;
  final String senderName;

  const ScrapbookEntry({required this.message, required this.senderName});

  static String keyFor(Message message) => jsonEncode(
        message.id != null
            ? [message.id]
            : [
                message.senderId,
                message.recipientId,
                message.timestamp.microsecondsSinceEpoch,
              ],
      );

  factory ScrapbookEntry.fromJson(Map<String, dynamic> json) => ScrapbookEntry(
        message: Message.fromJson(json['message'] as Map<String, dynamic>),
        senderName: json['senderName'] as String,
      );

  Map<String, dynamic> toJson() => {
        'message': message.toJson(),
        'senderName': senderName,
      };
}

class ScrapbookStore {
  const ScrapbookStore();

  String _prefix(String ownerId) => 'scrapbook.$ownerId.';

  String _key(String ownerId, Message message) =>
      '${_prefix(ownerId)}${ScrapbookEntry.keyFor(message)}';

  Future<bool> isSaved(String ownerId, Message message) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_key(ownerId, message));
  }

  Future<void> setSaved(
    String ownerId,
    ScrapbookEntry entry, {
    required bool saved,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _key(ownerId, entry.message);
    try {
      final ok = saved
          ? await prefs.setString(key, jsonEncode(entry.toJson()))
          : await prefs.remove(key);
      if (!ok) {
        throw StateError('Could not update Scrapbook');
      }
    } catch (_) {
      await prefs.reload();
      rethrow;
    }
  }

  Future<List<ScrapbookEntry>> load(String ownerId) async {
    final prefs = await SharedPreferences.getInstance();
    final entries = <ScrapbookEntry>[];
    for (final key in prefs.getKeys().where(
          (key) => key.startsWith(_prefix(ownerId)),
        )) {
      final raw = prefs.get(key);
      if (raw is! String) continue;
      try {
        entries.add(
          ScrapbookEntry.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    entries.sort((a, b) {
      final byTime = b.message.timestamp.compareTo(a.message.timestamp);
      if (byTime != 0) return byTime;
      return ScrapbookEntry.keyFor(a.message)
          .compareTo(ScrapbookEntry.keyFor(b.message));
    });
    return List.unmodifiable(entries);
  }
}
