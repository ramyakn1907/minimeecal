import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../shared/models/diary_model.dart';
import 'web_notifier_stub.dart' if (dart.library.js_interop) 'web_notifier_web.dart';

class ReminderNotificationItem {
  final String id;
  final String reminderId;
  final String date;
  final String title;
  final String body;
  final String firedAt;
  final bool read;

  const ReminderNotificationItem({
    required this.id,
    required this.reminderId,
    required this.date,
    required this.title,
    required this.body,
    required this.firedAt,
    this.read = false,
  });

  factory ReminderNotificationItem.fromJson(Map<String, dynamic> json) {
    return ReminderNotificationItem(
      id: (json['id'] ?? '').toString(),
      reminderId: (json['reminder_id'] ?? '').toString(),
      date: (json['date'] ?? '').toString(),
      title: (json['title'] ?? 'Reminder').toString(),
      body: (json['body'] ?? '').toString(),
      firedAt: (json['fired_at'] ?? '').toString(),
      read: json['read'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'reminder_id': reminderId,
        'date': date,
        'title': title,
        'body': body,
        'fired_at': firedAt,
        'read': read,
      };

  ReminderNotificationItem copyWith({bool? read}) => ReminderNotificationItem(
        id: id,
        reminderId: reminderId,
        date: date,
        title: title,
        body: body,
        firedAt: firedAt,
        read: read ?? this.read,
      );
}

class ReminderNotificationService {
  ReminderNotificationService._();
  static final ReminderNotificationService instance = ReminderNotificationService._();

  static const String _kNotificationsKey = 'diary_notifications_v1';
  static const String _kFiredKeysKey = 'diary_fired_reminders_v1';

  final ValueNotifier<List<ReminderNotificationItem>> notifications =
      ValueNotifier<List<ReminderNotificationItem>>([]);
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  void Function(ReminderNotificationItem item)? onReminderFired;

  List<DiaryReminder> _cachedReminders = [];
  Timer? _nextTimer;
  Timer? _periodicTimer;

  bool get canRequestWebPermission => kIsWeb && !isWebNotificationGranted;
  bool get isBrowserNotificationEnabled => kIsWeb && isWebNotificationGranted;

  Future<bool> requestBrowserPermission() => requestWebNotificationPermission();

  Future<void> init() async {
    await _loadNotifications();
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _checkDueReminders();
    });
  }

  void dispose() {
    _nextTimer?.cancel();
    _periodicTimer?.cancel();
  }

  Future<void> syncReminders(List<DiaryReminder> reminders) async {
    _cachedReminders = List<DiaryReminder>.from(reminders);
    await _checkDueReminders();
    _scheduleNextToday();
  }

  Future<void> _loadNotifications() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kNotificationsKey);
    if (raw == null || raw.isEmpty) {
      notifications.value = [];
      unreadCount.value = 0;
      return;
    }
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      final list = decoded
          .whereType<Map>()
          .map((e) => ReminderNotificationItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      notifications.value = list;
      unreadCount.value = list.where((n) => !n.read).length;
    } catch (_) {
      notifications.value = [];
      unreadCount.value = 0;
    }
  }

  Future<void> _saveNotifications(List<ReminderNotificationItem> items) async {
    final trimmed = items.take(50).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kNotificationsKey,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );
    notifications.value = trimmed;
    unreadCount.value = trimmed.where((n) => !n.read).length;
  }

  Future<void> markAllRead() async {
    final updated = notifications.value.map((n) => n.copyWith(read: true)).toList();
    await _saveNotifications(updated);
  }

  Future<void> clearAll() async {
    await _saveNotifications([]);
  }

  DateTime? _scheduledAtForDay(DiaryReminder rem, DateTime day) {
    final parts = rem.time.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return null;
    return DateTime(day.year, day.month, day.day, h, m);
  }

  Future<void> _checkDueReminders() async {
    if (_cachedReminders.isEmpty) return;
    final now = DateTime.now();
    final todayStr = DateFormat('yyyy-MM-dd').format(now);

    final prefs = await SharedPreferences.getInstance();
    final fired = (prefs.getStringList(_kFiredKeysKey) ?? []).toSet();
    bool firedAny = false;

    for (final rem in _cachedReminders) {
      if (!rem.enabled || !rem.matchesDate(todayStr)) continue;
      final dueAt = _scheduledAtForDay(rem, now);
      if (dueAt == null || dueAt.isAfter(now)) continue;

      final occKey = '${rem.id}_${todayStr}_${rem.time}';
      if (fired.contains(occKey)) continue;

      fired.add(occKey);
      firedAny = true;

      final item = ReminderNotificationItem(
        id: '${rem.id}_${now.millisecondsSinceEpoch}',
        reminderId: rem.id,
        date: todayStr,
        title: '🔔 ${rem.title}',
        body: rem.note.isNotEmpty
            ? rem.note
            : 'Important date reminder for ${DateFormat('MMM d, yyyy').format(now)}',
        firedAt: now.toIso8601String(),
      );

      final updatedList = [item, ...notifications.value];
      await _saveNotifications(updatedList);

      if (kIsWeb) {
        showWebNotification(item.title, item.body);
      }
      onReminderFired?.call(item);
    }

    if (firedAny) {
      // Keep last 200 keys
      final trimmedKeys = fired.toList();
      if (trimmedKeys.length > 200) {
        trimmedKeys.removeRange(0, trimmedKeys.length - 200);
      }
      await prefs.setStringList(_kFiredKeysKey, trimmedKeys);
    }
  }

  void _scheduleNextToday() {
    _nextTimer?.cancel();
    final now = DateTime.now();
    final todayStr = DateFormat('yyyy-MM-dd').format(now);
    DateTime? earliest;

    for (final rem in _cachedReminders) {
      if (!rem.enabled || !rem.matchesDate(todayStr)) continue;
      final dueAt = _scheduledAtForDay(rem, now);
      if (dueAt == null || !dueAt.isAfter(now)) continue;
      if (earliest == null || dueAt.isBefore(earliest)) {
        earliest = dueAt;
      }
    }

    if (earliest == null) return;
    final delay = earliest.difference(now) + const Duration(seconds: 1);
    _nextTimer = Timer(delay, () async {
      await _checkDueReminders();
      _scheduleNextToday();
    });
  }
}
