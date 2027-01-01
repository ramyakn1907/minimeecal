import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../shared/models/diary_model.dart';

class DiaryPdfService {
  // Cozy Kitten Calendar palette mapped to PdfColor
  static final PdfColor _bgBlush = PdfColor.fromHex('#FDF3F0');
  static final PdfColor _cardIvory = PdfColor.fromHex('#FFFAF7');
  static final PdfColor _borderBlush = PdfColor.fromHex('#F2D8D2');
  static final PdfColor _pinkPrimary = PdfColor.fromHex('#E8758E');
  static final PdfColor _pinkDark = PdfColor.fromHex('#D25B76');
  static final PdfColor _pinkSoft = PdfColor.fromHex('#FCE3E7');
  static final PdfColor _caramel = PdfColor.fromHex('#D99B66');
  static final PdfColor _caramelSoft = PdfColor.fromHex('#FFF1E4');
  static final PdfColor _cocoa = PdfColor.fromHex('#5C3427');
  static final PdfColor _taupe = PdfColor.fromHex('#8D6A5E');
  static final PdfColor _muted = PdfColor.fromHex('#B3958B');

  /// Strips non-BMP emoji characters that standard TTF fonts cannot render as glyphs.
  static String _cleanText(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      // Keep standard printable ASCII, Latin, and common punctuation; skip emoji blocks
      if (rune <= 0x26FF || (rune >= 0x2700 && rune <= 0x27BF ? false : rune <= 0xFFFF)) {
        if (rune >= 0x2600 && rune <= 0x27BF) continue;
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString().replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  }

  static String _cleanMultiline(String input) {
    return input
        .split('\n')
        .map((line) => _cleanText(line))
        .join('\n')
        .trim();
  }

  static pw.Widget _pawEmblem({double size = 28, PdfColor? color}) {
    final c = color ?? _pinkPrimary;
    return pw.SizedBox(
      width: size,
      height: size,
      child: pw.Stack(
        alignment: pw.Alignment.center,
        children: [
          // Main pad
          pw.Positioned(
            bottom: size * 0.08,
            child: pw.Container(
              width: size * 0.50,
              height: size * 0.38,
              decoration: pw.BoxDecoration(
                color: c,
                borderRadius: pw.BorderRadius.circular(size * 0.2),
              ),
            ),
          ),
          // 4 toe pads
          pw.Positioned(
            top: size * 0.22,
            left: size * 0.08,
            child: pw.Container(
              width: size * 0.17,
              height: size * 0.20,
              decoration: pw.BoxDecoration(color: c, shape: pw.BoxShape.circle),
            ),
          ),
          pw.Positioned(
            top: size * 0.08,
            left: size * 0.29,
            child: pw.Container(
              width: size * 0.18,
              height: size * 0.22,
              decoration: pw.BoxDecoration(color: c, shape: pw.BoxShape.circle),
            ),
          ),
          pw.Positioned(
            top: size * 0.08,
            right: size * 0.29,
            child: pw.Container(
              width: size * 0.18,
              height: size * 0.22,
              decoration: pw.BoxDecoration(color: c, shape: pw.BoxShape.circle),
            ),
          ),
          pw.Positioned(
            top: size * 0.22,
            right: size * 0.08,
            child: pw.Container(
              width: size * 0.17,
              height: size * 0.20,
              decoration: pw.BoxDecoration(color: c, shape: pw.BoxShape.circle),
            ),
          ),
        ],
      ),
    );
  }

  static Future<Uint8List> buildDiaryPdf({
    required List<DiaryEntry> entries,
    required Map<String, Uint8List> photoBytesByFileId,
    required String periodTitle, // e.g. "2026" or "December 2026"
    required String driveEmail,
  }) async {
    pw.Font titleFont;
    pw.Font bodyFont;
    pw.Font bodyBoldFont;
    try {
      titleFont = await PdfGoogleFonts.fredokaSemiBold();
      bodyFont = await PdfGoogleFonts.nunitoRegular();
      bodyBoldFont = await PdfGoogleFonts.nunitoBold();
    } catch (_) {
      titleFont = pw.Font.helveticaBold();
      bodyFont = pw.Font.helvetica();
      bodyBoldFont = pw.Font.helveticaBold();
    }

    final doc = pw.Document(
      title: 'Memories Diary - $periodTitle',
      author: 'Memories Diary',
    );

    // Sort chronologically by date ascending, then created_at ascending
    final sorted = List<DiaryEntry>.from(entries)
      ..sort((a, b) {
        final cmpDate = a.date.compareTo(b.date);
        if (cmpDate != 0) return cmpDate;
        return a.createdAt.compareTo(b.createdAt);
      });

    // Count how many memories exist per date for "Entry X of Y" label
    final dateTotals = <String, int>{};
    for (final e in sorted) {
      dateTotals[e.date] = (dateTotals[e.date] ?? 0) + 1;
    }
    final dateSeen = <String, int>{};

    final totalPages = 1 + sorted.length;

    // -------------------------------------------------------------------------
    // PAGE 1: BEAUTIFUL FRONT COVER PAGE
    // -------------------------------------------------------------------------
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.zero,
        build: (context) {
          return pw.Container(
            color: _bgBlush,
            padding: const pw.EdgeInsets.all(28),
            child: pw.Container(
              decoration: pw.BoxDecoration(
                color: _cardIvory,
                borderRadius: pw.BorderRadius.circular(24),
                border: pw.Border.all(color: _pinkPrimary, width: 2),
              ),
              padding: const pw.EdgeInsets.all(14),
              child: pw.Container(
                decoration: pw.BoxDecoration(
                  color: _cardIvory,
                  borderRadius: pw.BorderRadius.circular(18),
                  border: pw.Border.all(color: _borderBlush, width: 1.2),
                ),
                padding: const pw.EdgeInsets.symmetric(horizontal: 36, vertical: 44),
                child: pw.Column(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    // Top emblem row
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        _pawEmblem(size: 26, color: _pinkPrimary),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                          decoration: pw.BoxDecoration(
                            color: _pinkSoft,
                            borderRadius: pw.BorderRadius.circular(20),
                            border: pw.Border.all(color: _borderBlush),
                          ),
                          child: pw.Text(
                            'PERSONAL MEMORY JOURNAL',
                            style: pw.TextStyle(
                              font: bodyBoldFont,
                              fontSize: 10,
                              letterSpacing: 1.6,
                              color: _pinkDark,
                            ),
                          ),
                        ),
                        _pawEmblem(size: 26, color: _pinkPrimary),
                      ],
                    ),

                    // Centerpiece
                    pw.Column(
                      children: [
                        pw.Container(
                          width: 92,
                          height: 92,
                          decoration: pw.BoxDecoration(
                            color: _pinkSoft,
                            shape: pw.BoxShape.circle,
                            border: pw.Border.all(color: _pinkPrimary, width: 2),
                          ),
                          child: pw.Center(
                            child: _pawEmblem(size: 46, color: _cocoa),
                          ),
                        ),
                        pw.SizedBox(height: 24),
                        pw.Text(
                          'Memories Diary',
                          textAlign: pw.TextAlign.center,
                          style: pw.TextStyle(
                            font: titleFont,
                            fontSize: 38,
                            color: _cocoa,
                          ),
                        ),
                        pw.SizedBox(height: 10),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 9),
                          decoration: pw.BoxDecoration(
                            color: _pinkPrimary,
                            borderRadius: pw.BorderRadius.circular(24),
                          ),
                          child: pw.Text(
                            periodTitle,
                            style: pw.TextStyle(
                              font: titleFont,
                              fontSize: 18,
                              color: PdfColors.white,
                            ),
                          ),
                        ),
                        pw.SizedBox(height: 22),
                        pw.Container(
                          width: 140,
                          height: 2,
                          color: _borderBlush,
                        ),
                        pw.SizedBox(height: 22),
                        pw.Container(
                          padding: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                          decoration: pw.BoxDecoration(
                            color: _caramelSoft,
                            borderRadius: pw.BorderRadius.circular(16),
                            border: pw.Border.all(color: _borderBlush),
                          ),
                          child: pw.Column(
                            children: [
                              pw.Text(
                                '${sorted.length} ${sorted.length == 1 ? 'Cherished Memory' : 'Cherished Memories'}',
                                style: pw.TextStyle(
                                  font: bodyBoldFont,
                                  fontSize: 14,
                                  color: _cocoa,
                                ),
                              ),
                              if (sorted.isNotEmpty) ...[
                                pw.SizedBox(height: 4),
                                pw.Text(
                                  '${_formatShortDate(sorted.first.date)}  —  ${_formatShortDate(sorted.last.date)}',
                                  style: pw.TextStyle(
                                    font: bodyFont,
                                    fontSize: 11.5,
                                    color: _taupe,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),

                    // Footer on cover page (no Google Drive name/email)
                    pw.Column(
                      children: [
                        pw.Text(
                          'Every day holds a little magic',
                          style: pw.TextStyle(
                            font: bodyBoldFont,
                            fontSize: 12,
                            color: _pinkDark,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    // -------------------------------------------------------------------------
    // MEMORY PAGES: STRICTLY 1 PAGE = 1 MEMORY
    // -------------------------------------------------------------------------
    for (var i = 0; i < sorted.length; i++) {
      final entry = sorted[i];
      final pageNum = i + 2;
      dateSeen[entry.date] = (dateSeen[entry.date] ?? 0) + 1;
      final indexOnDate = dateSeen[entry.date]!;
      final totalOnDate = dateTotals[entry.date] ?? 1;

      final parsedDate = DateTime.tryParse(entry.date);
      final weekdayAndFullDate = parsedDate != null
          ? DateFormat('EEEE, dd MMMM yyyy').format(parsedDate)
          : entry.date;
      final badgeDate = parsedDate != null
          ? DateFormat('dd MMM yyyy').format(parsedDate).toUpperCase()
          : entry.date;
      final monthYearFooter = parsedDate != null
          ? DateFormat('MMMM yyyy').format(parsedDate)
          : periodTitle;

      final parsedCreated = DateTime.tryParse(entry.createdAt)?.toLocal();
      final timeLabel = parsedCreated != null ? DateFormat('h:mm a').format(parsedCreated) : '';

      final cleanTitle = _cleanText(entry.title.isEmpty ? 'Untitled Memory' : entry.title);
      final cleanMood = _cleanText(entry.mood);
      final cleanContent = _cleanMultiline(entry.content);

      final loadedPhotos = <pw.MemoryImage>[];
      for (final p in entry.photos.take(1)) {
        final bytes = photoBytesByFileId[p.driveFileId];
        if (bytes != null && bytes.isNotEmpty) {
          try {
            loadedPhotos.add(pw.MemoryImage(bytes));
          } catch (_) {}
        }
      }

      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.zero,
          build: (context) {
            return pw.Container(
              color: _bgBlush,
              padding: const pw.EdgeInsets.all(24),
              child: pw.Container(
                decoration: pw.BoxDecoration(
                  color: _cardIvory,
                  borderRadius: pw.BorderRadius.circular(20),
                  border: pw.Border.all(color: _borderBlush, width: 1.5),
                ),
                padding: const pw.EdgeInsets.fromLTRB(26, 22, 26, 18),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    // Top Date Header (Date, Month & Year clearly aligned)
                    pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: pw.BoxDecoration(
                        color: _pinkSoft,
                        borderRadius: pw.BorderRadius.circular(14),
                        border: pw.Border.all(color: _borderBlush),
                      ),
                      child: pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Row(
                            children: [
                              _pawEmblem(size: 18, color: _cocoa),
                              pw.SizedBox(width: 8),
                              pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text(
                                    weekdayAndFullDate,
                                    style: pw.TextStyle(
                                      font: bodyBoldFont,
                                      fontSize: 12.5,
                                      color: _cocoa,
                                    ),
                                  ),
                                  if (timeLabel.isNotEmpty || totalOnDate > 1)
                                    pw.Text(
                                      [
                                        if (timeLabel.isNotEmpty) timeLabel,
                                        if (totalOnDate > 1) 'Memory $indexOnDate of $totalOnDate on this date',
                                      ].join('  ·  '),
                                      style: pw.TextStyle(
                                        font: bodyFont,
                                        fontSize: 9.5,
                                        color: _taupe,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                          pw.Container(
                            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: pw.BoxDecoration(
                              color: _pinkPrimary,
                              borderRadius: pw.BorderRadius.circular(12),
                            ),
                            child: pw.Text(
                              badgeDate,
                              style: pw.TextStyle(
                                font: bodyBoldFont,
                                fontSize: 10,
                                color: PdfColors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    pw.SizedBox(height: 14),

                    // Mood Row (no tags)
                    if (cleanMood.isNotEmpty) ...[
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: pw.BoxDecoration(
                          color: _caramelSoft,
                          borderRadius: pw.BorderRadius.circular(12),
                          border: pw.Border.all(color: _caramel, width: 0.8),
                        ),
                        child: pw.Text(
                          'Mood: $cleanMood',
                          style: pw.TextStyle(
                            font: bodyBoldFont,
                            fontSize: 9.5,
                            color: _cocoa,
                          ),
                        ),
                      ),
                      pw.SizedBox(height: 12),
                    ],

                    // Title
                    pw.Text(
                      cleanTitle,
                      style: pw.TextStyle(
                        font: titleFont,
                        fontSize: 22,
                        color: _cocoa,
                      ),
                    ),
                    pw.SizedBox(height: 8),
                    pw.Container(height: 1.2, color: _borderBlush),
                    pw.SizedBox(height: 12),

                    // Top-middle Photo (horizontally centered below title) + Content below
                    if (loadedPhotos.isNotEmpty) ...[
                      pw.Center(child: _buildPhotosBlock(loadedPhotos)),
                      pw.SizedBox(height: 14),
                    ],

                    pw.Expanded(
                      child: cleanContent.isNotEmpty
                          ? pw.Text(
                              cleanContent,
                              style: pw.TextStyle(
                                font: bodyFont,
                                fontSize: loadedPhotos.isNotEmpty ? 11.5 : 12.5,
                                lineSpacing: 4,
                                color: _cocoa,
                              ),
                            )
                          : pw.Text(
                              '(No written notes for this memory)',
                              style: pw.TextStyle(
                                font: bodyFont,
                                fontSize: 11,
                                color: _muted,
                              ),
                            ),
                    ),

                    // Page Footer
                    pw.SizedBox(height: 10),
                    pw.Container(height: 1, color: _borderBlush),
                    pw.SizedBox(height: 8),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          'Memories Diary  ·  $monthYearFooter',
                          style: pw.TextStyle(
                            font: bodyBoldFont,
                            fontSize: 9.5,
                            color: _taupe,
                          ),
                        ),
                        pw.Text(
                          'Page $pageNum of $totalPages',
                          style: pw.TextStyle(
                            font: bodyBoldFont,
                            fontSize: 9.5,
                            color: _pinkDark,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    }

    return doc.save();
  }

  static pw.Widget _buildPhotosBlock(List<pw.MemoryImage> photos) {
    if (photos.length == 1) {
      return pw.Center(
        child: pw.ConstrainedBox(
          constraints: const pw.BoxConstraints(maxHeight: 240, maxWidth: 420),
          child: pw.Container(
            decoration: pw.BoxDecoration(
              color: _bgBlush,
              borderRadius: pw.BorderRadius.circular(14),
              border: pw.Border.all(color: _borderBlush, width: 1.2),
            ),
            padding: const pw.EdgeInsets.all(4),
            child: pw.ClipRRect(
              horizontalRadius: 10,
              verticalRadius: 10,
              child: pw.Image(photos.first, fit: pw.BoxFit.contain),
            ),
          ),
        ),
      );
    }

    final rows = <pw.Widget>[];
    for (var i = 0; i < photos.length; i += 2) {
      final first = photos[i];
      final second = (i + 1 < photos.length) ? photos[i + 1] : null;
      rows.add(
        pw.Row(
          children: [
            pw.Expanded(
              child: pw.Container(
                height: 120,
                decoration: pw.BoxDecoration(
                  color: _bgBlush,
                  borderRadius: pw.BorderRadius.circular(12),
                  border: pw.Border.all(color: _borderBlush),
                ),
                padding: const pw.EdgeInsets.all(3),
                child: pw.ClipRRect(
                  horizontalRadius: 9,
                  verticalRadius: 9,
                  child: pw.Image(first, fit: pw.BoxFit.cover),
                ),
              ),
            ),
            if (second != null) ...[
              pw.SizedBox(width: 10),
              pw.Expanded(
                child: pw.Container(
                  height: 120,
                  decoration: pw.BoxDecoration(
                    color: _bgBlush,
                    borderRadius: pw.BorderRadius.circular(12),
                    border: pw.Border.all(color: _borderBlush),
                  ),
                  padding: const pw.EdgeInsets.all(3),
                  child: pw.ClipRRect(
                    horizontalRadius: 9,
                    verticalRadius: 9,
                    child: pw.Image(second, fit: pw.BoxFit.cover),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
      if (i + 2 < photos.length) {
        rows.add(pw.SizedBox(height: 8));
      }
    }
    return pw.Column(children: rows);
  }

  static String _formatShortDate(String isoDate) {
    final parsed = DateTime.tryParse(isoDate);
    if (parsed == null) return isoDate;
    return DateFormat('dd MMM yyyy').format(parsed);
  }
}
