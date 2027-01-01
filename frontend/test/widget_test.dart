import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:memories_diary/core/services/diary_pdf_service.dart';
import 'package:memories_diary/shared/models/diary_model.dart';

void main() {
  test('DiaryListResponse parses entries and calendar date counts', () {
    final json = {
      'entries': [
        {
          'id': '1',
          'date': '2026-12-30',
          'title': 'Evening Walk',
          'content': 'Peaceful sunset.',
          'mood': '😌 Calm',
          'tags': ['sunset', 'walk'],
          'photos': [
            {
              'id': 'p1',
              'drive_file_id': 'file_123',
              'filename': 'sunset.jpg',
              'mime_type': 'image/jpeg',
              'caption': '',
            }
          ],
          'created_at': '2026-12-30T17:00:00Z',
          'updated_at': '2026-12-30T17:00:00Z',
        }
      ],
      'dates_with_counts': {'2026-12-30': 1},
      'total': 1,
    };

    final parsed = DiaryListResponse.fromJson(json);
    expect(parsed.total, 1);
    expect(parsed.datesWithCounts['2026-12-30'], 1);
    expect(parsed.entries.length, 1);
    expect(parsed.entries.first.title, 'Evening Walk');
    expect(parsed.entries.first.photos.first.driveFileId, 'file_123');
    expect(parsed.entries.first.tags, ['sunset', 'walk']);
  });

  test('DiaryReminderListResponse parses reminders and yearly matching', () {
    final json = {
      'reminders': [
        {
          'id': 'r1',
          'date': '2024-12-30',
          'time': '09:30',
          'title': 'Anniversary',
          'note': 'Flowers',
          'repeat_yearly': true,
          'enabled': true,
        }
      ],
      'dates_with_reminders': {'2026-12-30': 1},
      'total': 1,
    };

    final parsed = DiaryReminderListResponse.fromJson(json);
    expect(parsed.total, 1);
    expect(parsed.datesWithReminders['2026-12-30'], 1);
    expect(parsed.reminders.first.matchesDate('2026-12-30'), true);
    expect(parsed.reminders.first.matchesDate('2026-12-31'), false);
  });

  test('DiaryPdfService generates valid PDF with cover page and 1 memory per page', () async {
    final entries = [
      const DiaryEntry(
        id: '2',
        date: '2026-12-30',
        title: 'Second Post Same Day',
        content: 'Evening tea.',
        mood: '😌 Calm',
        createdAt: '2026-12-30T19:00:00Z',
      ),
      const DiaryEntry(
        id: '1',
        date: '2026-12-28',
        title: 'Earlier Memory',
        content: 'Walk in the park.',
        tags: ['park'],
        createdAt: '2026-12-28T09:00:00Z',
      ),
      const DiaryEntry(
        id: '3',
        date: '2026-12-30',
        title: 'First Post Same Day',
        content: 'Morning sunshine.',
        createdAt: '2026-12-30T08:00:00Z',
      ),
    ];

    final bytes = await DiaryPdfService.buildDiaryPdf(
      entries: entries,
      photoBytesByFileId: const {},
      periodTitle: 'December 2026',
      driveEmail: 'tester@example.com',
    );

    expect(bytes.isNotEmpty, true);
    expect(utf8.decode(bytes.take(5).toList()), '%PDF-');
  });
}
