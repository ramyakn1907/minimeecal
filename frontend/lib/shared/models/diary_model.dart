class DiaryPhoto {
  final String id;
  final String driveFileId;
  final String filename;
  final String mimeType;
  final String caption;

  const DiaryPhoto({
    required this.id,
    required this.driveFileId,
    this.filename = 'memory.jpg',
    this.mimeType = 'image/jpeg',
    this.caption = '',
  });

  factory DiaryPhoto.fromJson(Map<String, dynamic> json) {
    return DiaryPhoto(
      id: (json['id'] ?? '').toString(),
      driveFileId: (json['drive_file_id'] ?? '').toString(),
      filename: (json['filename'] ?? 'memory.jpg').toString(),
      mimeType: (json['mime_type'] ?? 'image/jpeg').toString(),
      caption: (json['caption'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'drive_file_id': driveFileId,
        'filename': filename,
        'mime_type': mimeType,
        'caption': caption,
      };
}

class DiaryEntry {
  final String id;
  final String date; // YYYY-MM-DD
  final String title;
  final String content;
  final String mood;
  final List<String> tags;
  final List<DiaryPhoto> photos;
  final String createdAt;
  final String updatedAt;

  const DiaryEntry({
    required this.id,
    required this.date,
    this.title = '',
    this.content = '',
    this.mood = '',
    this.tags = const [],
    this.photos = const [],
    this.createdAt = '',
    this.updatedAt = '',
  });

  factory DiaryEntry.fromJson(Map<String, dynamic> json) {
    final rawPhotos = json['photos'] as List<dynamic>? ?? [];
    final rawTags = json['tags'] as List<dynamic>? ?? [];
    return DiaryEntry(
      id: (json['id'] ?? '').toString(),
      date: (json['date'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      mood: (json['mood'] ?? '').toString(),
      tags: rawTags.map((e) => e.toString()).where((e) => e.isNotEmpty).toList(),
      photos: rawPhotos
          .whereType<Map>()
          .map((e) => DiaryPhoto.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      createdAt: (json['created_at'] ?? '').toString(),
      updatedAt: (json['updated_at'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'date': date,
        'title': title,
        'content': content,
        'mood': mood,
        'tags': tags,
        'photos': photos.map((p) => p.toJson()).toList(),
        'created_at': createdAt,
        'updated_at': updatedAt,
      };
}

class DiaryListResponse {
  final List<DiaryEntry> entries;
  final Map<String, int> datesWithCounts;
  final int total;

  const DiaryListResponse({
    required this.entries,
    required this.datesWithCounts,
    required this.total,
  });

  factory DiaryListResponse.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'] as List<dynamic>? ?? [];
    final rawCounts = json['dates_with_counts'] as Map? ?? {};
    final counts = <String, int>{};
    rawCounts.forEach((k, v) {
      counts[k.toString()] = (v as num?)?.toInt() ?? 0;
    });
    return DiaryListResponse(
      entries: rawEntries
          .whereType<Map>()
          .map((e) => DiaryEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      datesWithCounts: counts,
      total: (json['total'] as num?)?.toInt() ?? rawEntries.length,
    );
  }
}


class DiaryReminder {
  final String id;
  final String date; // YYYY-MM-DD
  final String time; // HH:MM
  final String title;
  final String note;
  final bool repeatYearly;
  final bool enabled;
  final String createdAt;
  final String updatedAt;

  const DiaryReminder({
    required this.id,
    required this.date,
    this.time = '09:00',
    required this.title,
    this.note = '',
    this.repeatYearly = false,
    this.enabled = true,
    this.createdAt = '',
    this.updatedAt = '',
  });

  factory DiaryReminder.fromJson(Map<String, dynamic> json) {
    return DiaryReminder(
      id: (json['id'] ?? '').toString(),
      date: (json['date'] ?? '').toString(),
      time: (json['time'] ?? '09:00').toString(),
      title: (json['title'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      repeatYearly: json['repeat_yearly'] == true,
      enabled: json['enabled'] != false,
      createdAt: (json['created_at'] ?? '').toString(),
      updatedAt: (json['updated_at'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'date': date,
        'time': time,
        'title': title,
        'note': note,
        'repeat_yearly': repeatYearly,
        'enabled': enabled,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  /// Returns true if this reminder applies to [targetDate] (YYYY-MM-DD).
  bool matchesDate(String targetDate) {
    if (date == targetDate) return true;
    if (repeatYearly && date.length >= 10 && targetDate.length >= 10) {
      return date.substring(5, 10) == targetDate.substring(5, 10);
    }
    return false;
  }
}

class DiaryReminderListResponse {
  final List<DiaryReminder> reminders;
  final Map<String, int> datesWithReminders;
  final int total;

  const DiaryReminderListResponse({
    required this.reminders,
    required this.datesWithReminders,
    required this.total,
  });

  factory DiaryReminderListResponse.fromJson(Map<String, dynamic> json) {
    final rawReminders = json['reminders'] as List<dynamic>? ?? [];
    final rawCounts = json['dates_with_reminders'] as Map? ?? {};
    final counts = <String, int>{};
    rawCounts.forEach((k, v) {
      counts[k.toString()] = (v as num?)?.toInt() ?? 0;
    });
    return DiaryReminderListResponse(
      reminders: rawReminders
          .whereType<Map>()
          .map((e) => DiaryReminder.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      datesWithReminders: counts,
      total: (json['total'] as num?)?.toInt() ?? rawReminders.length,
    );
  }
}
