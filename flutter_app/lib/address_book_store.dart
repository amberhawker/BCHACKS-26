import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'message.dart';
import 'message_verifier.dart';
import 'user.dart';

/// A peer automatically enrolled into the local device's Address Book upon
/// receiving a unicast [Message] from them.
@immutable
class ContactEntry {
  final String userId;
  final String name;
  final String? nickname;
  final String? publicKey;
  final DateTime firstSeenAt;
  final DateTime lastReceivedAt;

  ContactEntry({
    required this.userId,
    this.name = '',
    this.nickname,
    this.publicKey,
    DateTime? firstSeenAt,
    DateTime? lastReceivedAt,
  })  : firstSeenAt = (firstSeenAt ?? DateTime.now()).toUtc(),
        lastReceivedAt = (lastReceivedAt ?? DateTime.now()).toUtc();

  bool get hasPublicKey => publicKey != null && publicKey!.trim().isNotEmpty;

  String get shortId => userId.length <= 8 ? userId : userId.substring(0, 8);

  String get displayName {
    final custom = nickname?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    final remote = name.trim();
    if (remote.isNotEmpty) return remote;
    return 'Peer $shortId';
  }

  User toUser() => User(
        id: userId,
        name: displayName,
        publicKey: publicKey,
        createdAt: firstSeenAt,
      );

  ContactEntry copyWith({
    String? name,
    String? nickname,
    bool clearNickname = false,
    String? publicKey,
    DateTime? firstSeenAt,
    DateTime? lastReceivedAt,
  }) =>
      ContactEntry(
        userId: userId,
        name: name ?? this.name,
        nickname: clearNickname ? null : (nickname ?? this.nickname),
        publicKey: publicKey ?? this.publicKey,
        firstSeenAt: firstSeenAt ?? this.firstSeenAt,
        lastReceivedAt: lastReceivedAt ?? this.lastReceivedAt,
      );

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'name': name,
        if (nickname != null && nickname!.trim().isNotEmpty)
          'nickname': nickname!.trim(),
        if (publicKey != null && publicKey!.trim().isNotEmpty)
          'publicKey': publicKey!.trim(),
        'firstSeenAt': firstSeenAt.toUtc().toIso8601String(),
        'lastReceivedAt': lastReceivedAt.toUtc().toIso8601String(),
      };

  factory ContactEntry.fromJson(Map<String, dynamic> json) => ContactEntry(
        userId: json['userId'] as String,
        name: json['name'] as String? ?? '',
        nickname: json['nickname'] as String?,
        publicKey: json['publicKey'] as String?,
        firstSeenAt: json['firstSeenAt'] != null
            ? DateTime.parse(json['firstSeenAt'] as String).toUtc()
            : null,
        lastReceivedAt: json['lastReceivedAt'] != null
            ? DateTime.parse(json['lastReceivedAt'] as String).toUtc()
            : null,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContactEntry &&
          userId == other.userId &&
          name == other.name &&
          nickname == other.nickname &&
          publicKey == other.publicKey &&
          firstSeenAt == other.firstSeenAt &&
          lastReceivedAt == other.lastReceivedAt;

  @override
  int get hashCode => Object.hash(
        userId,
        name,
        nickname,
        publicKey,
        firstSeenAt,
        lastReceivedAt,
      );
}

/// Persists the local device's Address Book in `SharedPreferences`.
///
/// Contacts are local to this device (never synced globally across the mesh)
/// and are automatically added whenever this peer receives a unicast message
/// from another peer. Sender public keys use trust-on-first-use pinning: the
/// first verified key observed for a contact becomes immutable until the
/// contact is manually removed.
class AddressBookStore extends ChangeNotifier {
  static const String _contactsKey = 'address_book_contacts_v1';
  static const String _removedBeforeKey = 'address_book_removed_before_v1';

  final SharedPreferences? _injectedPrefs;
  final Map<String, ContactEntry> _byUserId = {};
  final Map<String, DateTime> _removedAtByUserId = {};

  AddressBookStore([this._injectedPrefs]);

  Future<SharedPreferences> _getPrefs() async =>
      _injectedPrefs ?? await SharedPreferences.getInstance();

  List<ContactEntry> get contacts {
    final list = _byUserId.values.toList()
      ..sort((a, b) => b.lastReceivedAt.compareTo(a.lastReceivedAt));
    return List.unmodifiable(list);
  }

  ContactEntry? getContact(String userId) => _byUserId[userId];

  /// Loads persisted contacts and removal tombstones from local storage.
  Future<void> load() async {
    final prefs = await _getPrefs();
    _byUserId.clear();
    _removedAtByUserId.clear();

    final rawContacts = prefs.getString(_contactsKey);
    if (rawContacts != null && rawContacts.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawContacts);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              try {
                final entry = ContactEntry.fromJson(
                  Map<String, dynamic>.from(item),
                );
                if (entry.userId.isNotEmpty) {
                  _byUserId[entry.userId] = entry;
                }
              } catch (_) {
                // Skip malformed individual contact entry.
              }
            }
          }
        }
      } catch (_) {
        // Ignore corrupted JSON payload and start clean.
      }
    }

    final rawRemoved = prefs.getString(_removedBeforeKey);
    if (rawRemoved != null && rawRemoved.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawRemoved);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final key = entry.key;
            final val = entry.value;
            if (key is String && val is String) {
              final parsed = DateTime.tryParse(val)?.toUtc();
              if (parsed != null) {
                _removedAtByUserId[key] = parsed;
              }
            }
          }
        }
      } catch (_) {
        // Ignore corrupted removal map.
      }
    }

    notifyListeners();
  }

  /// Inspects verified observed messages and automatically enrolls/updates
  /// senders of unicasts addressed to [localUserId].
  ///
  /// The first non-empty sender key claimed by an enrolled message is pinned.
  /// Later messages claiming a different key are ignored entirely so a mesh
  /// peer cannot substitute keys or rewrite the pinned contact metadata. A
  /// synced `users` document may refresh a display name, but never the pinned
  /// key. Removing a contact is the explicit pin reset.
  ///
  /// Only persists and notifies listeners when at least one contact actually
  /// changed, avoiding redundant disk writes across observer emissions.
  Future<bool> enrollFromMessages(
    Iterable<Message> messages, {
    required String localUserId,
    Map<String, User> knownUsersById = const {},
  }) async {
    // Sort oldest -> newest so enrollment order matches arrival order and the
    // first claimed key becomes the pin.
    final incomingUnicasts = messages
        .where(
          (m) =>
              !m.deleted &&
              m.recipientId == localUserId &&
              m.senderId.isNotEmpty &&
              m.senderId != localUserId,
        )
        .toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    var changed = false;

    for (final msg in incomingUnicasts) {
      final senderId = msg.senderId;
      final removedBefore = _removedAtByUserId[senderId];
      if (removedBefore != null && !msg.timestamp.isAfter(removedBefore)) {
        // Ignore historical messages predating manual contact deletion.
        continue;
      }

      final existing = _byUserId[senderId];
      final syncedUser = knownUsersById[senderId];
      final messageKey = MessageVerifier.claimedSenderKey(msg);
      final pinnedKey = _nonEmpty(existing?.publicKey);

      if (pinnedKey != null && messageKey != null && messageKey != pinnedKey) {
        debugPrint(
          'Ignoring message from $senderId claiming a different sender public key',
        );
        continue;
      }

      final resolvedPublicKey = pinnedKey ?? messageKey;

      final resolvedName =
          _nonEmpty(syncedUser?.name) ??
          _nonEmpty(msg.senderName) ??
          existing?.name ??
          '';

      final msgTime = msg.timestamp.toUtc();
      final nextEntry = existing == null
          ? ContactEntry(
              userId: senderId,
              name: resolvedName,
              publicKey: resolvedPublicKey,
              firstSeenAt: msgTime,
              lastReceivedAt: msgTime,
            )
          : existing.copyWith(
              name: resolvedName,
              publicKey: resolvedPublicKey,
              firstSeenAt: msgTime.isBefore(existing.firstSeenAt)
                  ? msgTime
                  : existing.firstSeenAt,
              lastReceivedAt: msgTime.isAfter(existing.lastReceivedAt)
                  ? msgTime
                  : existing.lastReceivedAt,
            );

      if (existing != nextEntry) {
        _byUserId[senderId] = nextEntry;
        changed = true;
      }
    }

    // Also refresh remote names for already-enrolled contacts when a synced
    // `User` profile arrives or updates. Synced user documents are writable by
    // mesh peers, so they must never replace a pinned public key.
    for (final entry in List.of(_byUserId.entries)) {
      final synced = knownUsersById[entry.key];
      if (synced == null || synced.deleted) continue;
      final current = entry.value;
      final updated = current.copyWith(
        name: _nonEmpty(synced.name) ?? current.name,
      );
      if (updated != current) {
        _byUserId[entry.key] = updated;
        changed = true;
      }
    }

    if (changed) {
      await _persist();
      notifyListeners();
    }
    return changed;
  }

  /// Sets or clears a local custom [nickname] for [userId].
  Future<void> setNickname(String userId, String? nickname) async {
    final existing = _byUserId[userId];
    if (existing == null) return;
    final trimmed = nickname?.trim();
    final updated = (trimmed == null || trimmed.isEmpty)
        ? existing.copyWith(clearNickname: true)
        : existing.copyWith(nickname: trimmed);
    if (updated == existing) return;
    _byUserId[userId] = updated;
    await _persist();
    notifyListeners();
  }

  /// Removes [userId] from the Address Book and records a removal timestamp so
  /// older cached messages don't immediately re-enroll the contact. Only a new
  /// unicast received after [now] will re-add them.
  Future<void> removeContact(String userId, {DateTime? now}) async {
    final existed = _byUserId.remove(userId) != null;
    _removedAtByUserId[userId] = (now ?? DateTime.now()).toUtc();
    await _persist();
    if (existed) {
      notifyListeners();
    }
  }

  /// Clears all saved contacts and removal tombstones.
  Future<void> clear() async {
    _byUserId.clear();
    _removedAtByUserId.clear();
    final prefs = await _getPrefs();
    await prefs.remove(_contactsKey);
    await prefs.remove(_removedBeforeKey);
    notifyListeners();
  }

  Future<void> _persist() async {
    final prefs = await _getPrefs();
    final serializedContacts = jsonEncode(
      _byUserId.values.map((c) => c.toJson()).toList(),
    );
    final serializedRemoved = jsonEncode(
      _removedAtByUserId.map(
        (userId, time) => MapEntry(userId, time.toUtc().toIso8601String()),
      ),
    );
    await prefs.setString(_contactsKey, serializedContacts);
    await prefs.setString(_removedBeforeKey, serializedRemoved);
  }

  static String? _nonEmpty(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
