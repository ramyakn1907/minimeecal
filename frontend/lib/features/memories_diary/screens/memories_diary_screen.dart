import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/services/diary_pdf_service.dart';
import '../../../core/services/reminder_notification_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/kitten_decorations.dart';
import '../../../shared/models/diary_model.dart';
import '../../../shared/services/diary_api_service.dart';
import '../../auth/screens/login_screen.dart';

const List<String> _kMoodOptions = [
  '✨ Grateful',
  '😊 Happy',
  '😌 Calm',
  '🥰 Loved',
  '🎉 Excited',
  '💡 Inspired',
  '🌧️ Reflective',
  '😴 Tired',
];

class MemoriesDiaryScreen extends ConsumerStatefulWidget {
  const MemoriesDiaryScreen({super.key});

  @override
  ConsumerState<MemoriesDiaryScreen> createState() => _MemoriesDiaryScreenState();
}

class _MemoriesDiaryScreenState extends ConsumerState<MemoriesDiaryScreen> {
  bool _isLoading = true;
  bool _isConnected = false;
  String _driveEmail = '';
  String _gdriveToken = '';
  String? _errorMsg;

  // Calendar & view state
  DateTime _focusedMonth = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _selectedDate = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
  bool _showAllTimeline = false;
  bool _calendarExpanded = true;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  List<DiaryEntry> _allEntries = [];
  List<DiaryEntry> _entries = [];
  Map<String, int> _datesWithCounts = {};
  List<DiaryReminder> _reminders = [];
  Map<String, int> _datesWithReminders = {};
  int _totalMemories = 0;

  @override
  void initState() {
    super.initState();
    _initAndLoad();
  }

  @override
  void dispose() {
    ReminderNotificationService.instance.onReminderFired = null;
    _searchCtrl.dispose();
    super.dispose();
  }

  String _fmtDate(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
  String _fmtMonth(DateTime d) => DateFormat('yyyy-MM').format(d);

  Future<void> _initAndLoad() async {
    final notifier = ReminderNotificationService.instance;
    await notifier.init();
    notifier.onReminderFired = (item) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 6),
          backgroundColor: const Color(0xFF5B21B6),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
              if (item.body.isNotEmpty)
                Text(item.body, style: const TextStyle(fontSize: 12.5)),
            ],
          ),
          action: SnackBarAction(
            label: 'View',
            textColor: Colors.white,
            onPressed: () => _openRemindersAndNotificationsSheet(),
          ),
        ),
      );
    };
    final api = ref.read(diaryApiServiceProvider);
    await api.captureWebOAuthRedirectIfPresent();
    await _loadDiary();
  }

  void _applyLocalFilters() {
    final monthPrefix = _fmtMonth(_focusedMonth);
    final selectedStr = _fmtDate(_selectedDate);
    final q = _searchQuery.trim().toLowerCase();

    final counts = <String, int>{};
    for (final e in _allEntries) {
      if (e.date.startsWith(monthPrefix)) {
        counts[e.date] = (counts[e.date] ?? 0) + 1;
      }
    }

    final remCounts = <String, int>{};
    for (final r in _reminders) {
      if (!r.enabled || r.date.isEmpty) continue;
      if (r.repeatYearly && r.date.length >= 10 && r.date.substring(5, 7) == monthPrefix.substring(5, 7)) {
        final mapped = '${monthPrefix.substring(0, 4)}-${r.date.substring(5)}';
        remCounts[mapped] = (remCounts[mapped] ?? 0) + 1;
      } else if (r.date.startsWith(monthPrefix)) {
        remCounts[r.date] = (remCounts[r.date] ?? 0) + 1;
      }
    }

    Iterable<DiaryEntry> filtered = _allEntries;
    if (q.isNotEmpty) {
      filtered = filtered.where(
        (e) =>
            e.title.toLowerCase().contains(q) ||
            e.content.toLowerCase().contains(q) ||
            e.mood.toLowerCase().contains(q),
      );
    } else if (!_showAllTimeline) {
      filtered = filtered.where((e) => e.date == selectedStr);
    }

    final sorted = filtered.toList()
      ..sort((a, b) {
        final cmp = b.date.compareTo(a.date);
        if (cmp != 0) return cmp;
        return b.createdAt.compareTo(a.createdAt);
      });

    _entries = sorted;
    _datesWithCounts = counts;
    _datesWithReminders = remCounts;
    _totalMemories = _allEntries.length;
  }

  Future<void> _loadDiary({bool showLoader = true}) async {
    if (showLoader && _allEntries.isEmpty) {
      setState(() {
        _isLoading = true;
        _errorMsg = null;
      });
    } else {
      _errorMsg = null;
    }
    try {
      final api = ref.read(diaryApiServiceProvider);
      final sessionOk = await api.verifySession();
      if (!sessionOk) {
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const LoginScreen(
              initialNotice: 'Session expired. Your account was logged in on another device.',
            ),
          ),
        );
        return;
      }
      final savedEmail = await api.getSavedDriveEmail();
      final diaryStatus = await api.getDiaryStatus();
      final token = await api.getDiaryGdriveToken();

      final connected = diaryStatus['connected'] == true && token.isNotEmpty;
      if (!connected) {
        if (!mounted) return;
        setState(() {
          _isConnected = false;
          _driveEmail = savedEmail;
          _gdriveToken = '';
          _allEntries = [];
          _entries = [];
          _datesWithCounts = {};
          _isLoading = false;
        });
        return;
      }

      final res = await api.getDiaryEntries();

      DiaryReminderListResponse? remRes;
      try {
        remRes = await api.getReminders();
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _isConnected = true;
        _driveEmail = (diaryStatus['account_email'] ?? savedEmail).toString();
        _gdriveToken = token;
        _allEntries = res.entries;
        if (remRes != null) {
          _reminders = remRes.reminders;
        }
        _applyLocalFilters();
        _isLoading = false;
      });
      if (remRes != null) {
        await ReminderNotificationService.instance.syncReminders(remRes.reminders);
      }
      api.backupCredentialsToDriveIfConnected();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMsg = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  Future<void> _openPrintDiaryDialog() async {
    bool isMonthMode = true;
    int selectedYear = _focusedMonth.year;
    int selectedMonth = _focusedMonth.month;

    final currentYear = DateTime.now().year;
    final years = List<int>.generate(21, (i) => currentYear - 10 + i);
    const monthNames = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.print_rounded, color: AppColors.primaryDark, size: 22),
                SizedBox(width: 8),
                Text('Print Memories Diary'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Choose whether to print an entire Year or a specific Month. Each memory will be printed on its own page with a cover page.',
                  style: TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.4),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        label: const Center(child: Text('Month')),
                        selected: isMonthMode,
                        selectedColor: AppColors.primaryContainer,
                        onSelected: (_) => setLocal(() => isMonthMode = true),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ChoiceChip(
                        label: const Center(child: Text('Year')),
                        selected: !isMonthMode,
                        selectedColor: AppColors.primaryContainer,
                        onSelected: (_) => setLocal(() => isMonthMode = false),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: years.contains(selectedYear) ? selectedYear : currentYear,
                  decoration: const InputDecoration(labelText: 'Select Year'),
                  items: years
                      .map((y) => DropdownMenuItem<int>(value: y, child: Text('$y')))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) setLocal(() => selectedYear = val);
                  },
                ),
                if (isMonthMode) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: selectedMonth,
                    decoration: const InputDecoration(labelText: 'Select Month'),
                    items: List.generate(
                      12,
                      (i) => DropdownMenuItem<int>(
                        value: i + 1,
                        child: Text(monthNames[i]),
                      ),
                    ),
                    onChanged: (val) {
                      if (val != null) setLocal(() => selectedMonth = val);
                    },
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                label: const Text('Create PDF'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true) {
      await _generateAndPrintDiaryPdf(
        isMonth: isMonthMode,
        year: selectedYear,
        month: selectedMonth,
      );
    }
  }

  Future<void> _generateAndPrintDiaryPdf({
    required bool isMonth,
    required int year,
    required int month,
  }) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(
              child: Text(
                'Creating your Memories Diary PDF...',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );

    try {
      final api = ref.read(diaryApiServiceProvider);
      final monthPrefix = '$year-${month.toString().padLeft(2, '0')}';
      final yearPrefix = '$year-';

      final res = await api.getDiaryEntries(
        month: isMonth ? monthPrefix : null,
      );

      final filtered = res.entries.where((e) {
        if (isMonth) return e.date.startsWith(monthPrefix);
        return e.date.startsWith(yearPrefix);
      }).toList();

      if (filtered.isEmpty) {
        if (mounted) Navigator.pop(context);
        if (!mounted) return;
        final label = isMonth
            ? DateFormat('MMMM yyyy').format(DateTime(year, month))
            : '$year';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No memories found for $label to print.')),
        );
        return;
      }

      // Download all photos for the selected memories
      final photoBytesByFileId = <String, Uint8List>{};
      for (final entry in filtered) {
        for (final photo in entry.photos.take(4)) {
          if (photoBytesByFileId.containsKey(photo.driveFileId)) continue;
          try {
            final url = api.getDiaryPhotoUrl(photo.driveFileId, token: _gdriveToken);
            final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
            if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
              photoBytesByFileId[photo.driveFileId] = resp.bodyBytes;
            }
          } catch (_) {}
        }
      }

      final periodTitle = isMonth
          ? DateFormat('MMMM yyyy').format(DateTime(year, month))
          : 'Year $year';

      final pdfBytes = await DiaryPdfService.buildDiaryPdf(
        entries: filtered,
        photoBytesByFileId: photoBytesByFileId,
        periodTitle: periodTitle,
        driveEmail: _driveEmail,
      );

      if (mounted) Navigator.pop(context);

      final safeFilename = isMonth
          ? 'Memories_Diary_${year}_${month.toString().padLeft(2, '0')}.pdf'
          : 'Memories_Diary_$year.pdf';

      await Printing.layoutPdf(
        name: safeFilename,
        onLayout: (_) async => pdfBytes,
      );
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not generate PDF: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  Future<void> _connectGoogleDrive() async {
    try {
      final api = ref.read(diaryApiServiceProvider);
      final session = await api.getGoogleAuthSession(purpose: 'drive_diary');
      final url = session['auth_url'] ?? '';
      final sessionId = session['session_id'] ?? '';
      final uri = Uri.parse(url);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication, webOnlyWindowName: '_self')) {
        throw Exception('Could not open browser for Google sign-in.');
      }

      if (!kIsWeb && sessionId.isNotEmpty && mounted) {
        for (var i = 0; i < 60; i++) {
          await Future.delayed(const Duration(seconds: 2));
          if (!mounted) return;
          final done = await api.pollAndSaveGoogleDriveAuth(sessionId);
          if (done) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Google Drive connected for Memories Diary! 📔')),
            );
            await _loadDiary();
            return;
          }
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start Google Drive sign-in: $e')),
      );
    }
  }

  Future<void> _disconnectDrive() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect Google Drive?'),
        content: const Text(
          'Your memories and photos in Google Drive will stay safe. You can reconnect anytime.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await ref.read(diaryApiServiceProvider).disconnectDrive();
    await _loadDiary();
  }

  Future<void> _logoutMinimee() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign Out of Minimee?'),
        content: const Text('This will free your active session so you can log in on another device.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await ref.read(diaryApiServiceProvider).logoutAccount();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not sign out cleanly: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
  }

  Future<void> _openEditor({DiaryEntry? existing}) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => _MemoryEditorPage(
          initialDate: existing != null
              ? (DateTime.tryParse(existing.date) ?? _selectedDate)
              : _selectedDate,
          existing: existing,
          gdriveToken: _gdriveToken,
        ),
      ),
    );
    if (saved == true) {
      await _loadDiary();
    }
  }

  Future<void> _openReader(DiaryEntry entry) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => _MemoryReaderPage(
          entry: entry,
          gdriveToken: _gdriveToken,
        ),
      ),
    );
    if (changed == true) {
      await _loadDiary();
    }
  }

  Future<void> _deleteEntry(DiaryEntry entry) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Memory?'),
        content: Text(
          'This will permanently remove "${entry.title.isEmpty ? 'Untitled memory' : entry.title}" and its photos from your Google Drive.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.expense),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await ref.read(diaryApiServiceProvider).deleteDiaryEntry(entry.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Memory deleted from Google Drive.')),
      );
      await _loadDiary();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Delete failed: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  Future<void> _jumpToDatePicker() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = DateTime(picked.year, picked.month, picked.day);
        _focusedMonth = DateTime(picked.year, picked.month);
        _showAllTimeline = false;
        _applyLocalFilters();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (!_isConnected) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: _buildDriveGate(),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      floatingActionButton: Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFEE7B94), Color(0xFFD25B76)],
          ),
          borderRadius: BorderRadius.circular(30),
          boxShadow: [
            BoxShadow(
              color: AppColors.primary.withValues(alpha: 0.35),
              blurRadius: 12,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        padding: const EdgeInsets.all(3),
        child: DashedBorderBox(
          borderRadius: 27,
          color: Colors.white.withValues(alpha: 0.75),
          strokeWidth: 1.2,
          dashWidth: 4,
          dashSpace: 3,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(27),
              onTap: () => _openEditor(),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.pets_rounded, color: Colors.white, size: 19),
                    SizedBox(width: 8),
                    Text(
                      'New Memory',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: Stack(
          children: [
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFFFDF0EE),
                    Color(0xFFFCE6E4),
                    Color(0xFFFFF8F6),
                  ],
                ),
              ),
              child: RefreshIndicator(
                onRefresh: _loadDiary,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 110),
                  children: [
                    _buildNotionHeader(),
                    const SizedBox(height: 12),
                    _buildSearchAndViewBar(),
                    const SizedBox(height: 14),
                    if (!_showAllTimeline && _searchQuery.trim().isEmpty) ...[
                      _buildCalendarCard(),
                      const SizedBox(height: 16),
                      _buildSelectedDateHeader(),
                      const SizedBox(height: 10),
                      _buildSelectedDateReminders(),
                    ],
                    if (_errorMsg != null)
                      Container(
                        padding: const EdgeInsets.all(14),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: AppColors.expenseBackground,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.expense.withValues(alpha: 0.3)),
                        ),
                        child: Text(_errorMsg!, style: const TextStyle(color: AppColors.expense)),
                      ),
                    if (_entries.isEmpty)
                      _buildEmptyState()
                    else
                      ..._entries.map((entry) => _buildMemoryCard(entry)),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 14,
              bottom: 10,
              child: IgnorePointer(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/images/kitten_sit.jpg',
                    width: 82,
                    height: 82,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDriveGate() {
    return SafeArea(
      child: Stack(
        children: [
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xFFFDF0EE),
                  Color(0xFFFCE6E4),
                  Color(0xFFFFF8F6),
                ],
              ),
            ),
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 96),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(
                    children: [
                      const PinkBowWidget(width: 52, height: 28),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.pets_rounded, size: 16, color: AppColors.textSecondary.withValues(alpha: 0.75)),
                          const SizedBox(width: 6),
                          Text(
                            'Minimee',
                            style: AppTheme.displaySerif(
                              fontSize: 30,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      const Text(
                        '💗 Cozy Kitten Calendar & Memory Space 💗',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primaryDark,
                        ),
                      ),
                      const SizedBox(height: 30),
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(26),
                              border: Border.all(color: AppColors.border, width: 1.3),
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.primary.withValues(alpha: 0.12),
                                  blurRadius: 18,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: DashedBorderBox(
                              borderRadius: 21,
                              color: AppColors.border,
                              padding: const EdgeInsets.fromLTRB(22, 24, 22, 22),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(18),
                                    child: Image.asset(
                                      'assets/images/kitten_avatar.jpg',
                                      width: 72,
                                      height: 72,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    'Connect Your Diary',
                                    style: AppTheme.displaySerif(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  const Text(
                                    'A cozy personal space for your thoughts, daily moments, and photos.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary, height: 1.45),
                                  ),
                                  const SizedBox(height: 16),
                                  Container(
                                    padding: const EdgeInsets.all(13),
                                    decoration: BoxDecoration(
                                      color: AppColors.primaryContainer.withValues(alpha: 0.55),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(color: AppColors.border),
                                    ),
                                    child: const Row(
                                      children: [
                                        Icon(Icons.cloud_done_outlined, color: AppColors.googleDriveGreen, size: 22),
                                        SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            'Connect Google Drive to store your memories, reminders, and photos privately.',
                                            style: TextStyle(fontSize: 12.5, color: AppColors.textPrimary, height: 1.4),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  Container(
                                    decoration: BoxDecoration(
                                      gradient: const LinearGradient(
                                        colors: [Color(0xFFEE7B94), Color(0xFFD25B76)],
                                      ),
                                      borderRadius: BorderRadius.circular(28),
                                      boxShadow: [
                                        BoxShadow(
                                          color: AppColors.primary.withValues(alpha: 0.32),
                                          blurRadius: 10,
                                          offset: const Offset(0, 4),
                                        ),
                                      ],
                                    ),
                                    padding: const EdgeInsets.all(3),
                                    child: DashedBorderBox(
                                      borderRadius: 25,
                                      color: Colors.white.withValues(alpha: 0.75),
                                      strokeWidth: 1.2,
                                      dashWidth: 4,
                                      dashSpace: 3,
                                      child: Material(
                                        color: Colors.transparent,
                                        child: InkWell(
                                          borderRadius: BorderRadius.circular(25),
                                          onTap: _connectGoogleDrive,
                                          child: const Padding(
                                            padding: EdgeInsets.symmetric(vertical: 13),
                                            child: Row(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              children: [
                                                Icon(Icons.add_to_drive_rounded, color: Colors.white, size: 20),
                                                SizedBox(width: 8),
                                                Text(
                                                  'Connect Google Drive',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: 15,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      TextButton.icon(
                                        onPressed: _loadDiary,
                                        icon: const Icon(Icons.refresh_rounded, size: 17),
                                        label: const Text('Check Connection'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _logoutMinimee,
                                        icon: const Icon(Icons.logout_rounded, size: 17, color: AppColors.expense),
                                        label: const Text('Sign Out', style: TextStyle(color: AppColors.expense)),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Positioned(
                            left: 14,
                            top: -32,
                            child: IgnorePointer(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Image.asset(
                                  'assets/images/kitten_peek.jpg',
                                  width: 58,
                                  height: 44,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                          ),
                          const Positioned(
                            right: 10,
                            top: -12,
                            child: IgnorePointer(
                              child: PinkBowWidget(width: 42, height: 24),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 14,
            bottom: 10,
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Image.asset(
                  'assets/images/kitten_sit.jpg',
                  width: 80,
                  height: 80,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotionHeader() {
    return Column(
      children: [
        // Top centered bow + Memories Diary title + paw/pill row
        Stack(
          alignment: Alignment.center,
          children: [
            Column(
              children: [
                const PinkBowWidget(width: 48, height: 26),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.pets_rounded, size: 15, color: AppColors.textSecondary.withValues(alpha: 0.7)),
                    const SizedBox(width: 6),
                    Text(
                      'Memories Diary',
                      style: AppTheme.displaySerif(
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                const Text(
                  '💗 Cozy Kitten Calendar & Memory Space 💗',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primaryDark,
                  ),
                ),
              ],
            ),
            Positioned(
              right: 0,
              top: 22,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: AppColors.border),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withValues(alpha: 0.08),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.pets_rounded, size: 15, color: AppColors.textPrimary),
                    SizedBox(width: 4),
                    Icon(Icons.favorite_rounded, size: 15, color: AppColors.primary),
                    SizedBox(width: 4),
                    Icon(Icons.auto_stories_rounded, size: 15, color: AppColors.accent),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        // Header card with peeking kitten on top-left & bow on top-right
        Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: AppColors.border, width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.10),
                    blurRadius: 16,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: DashedBorderBox(
                borderRadius: 19,
                color: AppColors.border,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.asset(
                        'assets/images/kitten_avatar.jpg',
                        width: 50,
                        height: 50,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 50,
                          height: 50,
                          color: AppColors.primaryContainer,
                          child: const Center(child: Text('🐱', style: TextStyle(fontSize: 24))),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Memories Diary',
                            style: TextStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              const Icon(Icons.favorite_rounded, size: 13, color: AppColors.primary),
                              const SizedBox(width: 5),
                              Text(
                                '$_totalMemories ${_totalMemories == 1 ? 'memory' : 'memories'} saved',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Print Diary PDF',
                      onPressed: _openPrintDiaryDialog,
                      icon: const Icon(
                        Icons.print_rounded,
                        color: AppColors.primary,
                      ),
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable: ReminderNotificationService.instance.unreadCount,
                      builder: (_, unread, __) {
                        return IconButton(
                          tooltip: 'Reminders & Notifications',
                          onPressed: _openRemindersAndNotificationsSheet,
                          icon: Badge(
                            isLabelVisible: unread > 0,
                            label: Text('$unread'),
                            child: const Icon(
                              Icons.notifications_none_rounded,
                              color: AppColors.primary,
                            ),
                          ),
                        );
                      },
                    ),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert_rounded, color: AppColors.textMuted),
                      onSelected: (val) {
                        if (val == 'disconnect') _disconnectDrive();
                        if (val == 'logout') _logoutMinimee();
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'disconnect',
                          child: Row(
                            children: [
                              Icon(Icons.cloud_off_rounded, size: 18, color: AppColors.textSecondary),
                              SizedBox(width: 8),
                              Text('Disconnect Drive'),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'logout',
                          child: Row(
                            children: [
                              Icon(Icons.logout_rounded, size: 18, color: AppColors.expense),
                              SizedBox(width: 8),
                              Text('Sign Out (Minimee)', style: TextStyle(color: AppColors.expense)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 12,
              top: -32,
              child: IgnorePointer(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.asset(
                    'assets/images/kitten_peek.jpg',
                    width: 58,
                    height: 44,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
            const Positioned(
              right: 8,
              top: -12,
              child: IgnorePointer(
                child: PinkBowWidget(width: 40, height: 22),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSearchAndViewBar() {
    return Row(
      children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.06),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (val) {
                setState(() {
                  _searchQuery = val;
                  _applyLocalFilters();
                });
              },
              decoration: InputDecoration(
                hintText: 'Search memories...',
                hintStyle: const TextStyle(fontSize: 13, color: AppColors.textMuted),
                prefixIcon: const Icon(Icons.search_rounded, size: 20, color: AppColors.textSecondary),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {
                            _searchQuery = '';
                            _applyLocalFilters();
                          });
                        },
                      )
                    : null,
                filled: true,
                fillColor: AppColors.surface,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _buildViewModeTab(
          active: !_showAllTimeline,
          icon: Icons.calendar_today_rounded,
          onTap: () {
            setState(() {
              _showAllTimeline = false;
              _applyLocalFilters();
            });
          },
        ),
        const SizedBox(width: 6),
        _buildViewModeTab(
          active: _showAllTimeline,
          icon: Icons.format_list_bulleted_rounded,
          onTap: () {
            setState(() {
              _showAllTimeline = true;
              _applyLocalFilters();
            });
          },
        ),
      ],
    );
  }

  Widget _buildViewModeTab({
    required bool active,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: active ? AppColors.primaryContainer : AppColors.surface,
          shape: BoxShape.circle,
          border: Border.all(color: active ? AppColors.primary.withValues(alpha: 0.45) : AppColors.border),
        ),
        child: Icon(
          icon,
          size: 18,
          color: active ? AppColors.primaryDark : AppColors.textSecondary,
        ),
      ),
    );
  }

  ({String emoji, String subtitle, List<Color> colors}) _monthTheme(int month) {
    switch (month) {
      case 1:
        return (emoji: '🐱🎀', subtitle: 'Cozy New Year', colors: [const Color(0xFFFFE6EB), const Color(0xFFFFF3EC)]);
      case 2:
        return (emoji: '🧸💗', subtitle: 'Sweet Cuddles', colors: [const Color(0xFFFDE0E8), const Color(0xFFFFF0F3)]);
      case 3:
        return (emoji: '🧶🐾', subtitle: 'Soft Spring', colors: [const Color(0xFFFFEDE4), const Color(0xFFFCE8EE)]);
      case 4:
        return (emoji: '🌼🐱', subtitle: 'Daisy Meadow', colors: [const Color(0xFFEBF6EA), const Color(0xFFFFF8E8)]);
      case 5:
        return (emoji: '👓📖', subtitle: 'Study & Stories', colors: [const Color(0xFFFFF2DF), const Color(0xFFFDECE8)]);
      case 6:
        return (emoji: '🍦💕', subtitle: 'Sweet Summer', colors: [const Color(0xFFFFE6EE), const Color(0xFFFFF5E6)]);
      case 7:
        return (emoji: '🕶️🏖️', subtitle: 'Sunny Beach', colors: [const Color(0xFFE6F4FB), const Color(0xFFFFF4E4)]);
      case 8:
        return (emoji: '🐟💤', subtitle: 'Sleepy Naps', colors: [const Color(0xFFFCE6EC), const Color(0xFFF5ECE8)]);
      case 9:
        return (emoji: '🌧️💛', subtitle: 'Rainy Coat', colors: [const Color(0xFFEAF2F8), const Color(0xFFFFF7DC)]);
      case 10:
        return (emoji: '🎃🦇', subtitle: 'Spooky Cute', colors: [const Color(0xFFFFEBDC), const Color(0xFFF7E9E6)]);
      case 11:
        return (emoji: '🧣🍂', subtitle: 'Autumn Scarf', colors: [const Color(0xFFFBE9DF), const Color(0xFFFFF3EA)]);
      default:
        return (emoji: '🎅🎁', subtitle: 'Festive Joy', colors: [const Color(0xFFFDE4E8), const Color(0xFFEAF5EE)]);
    }
  }

  Widget _buildCalendarCard() {
    final year = _focusedMonth.year;
    final month = _focusedMonth.month;
    final firstDayOfMonth = DateTime(year, month, 1);
    final daysInMonth = DateUtils.getDaysInMonth(year, month);
    // Sunday = 0 .. Saturday = 6 (matches S M T W T F S kitten calendar)
    final leadingEmpty = firstDayOfMonth.weekday % 7;
    final totalCells = leadingEmpty + daysInMonth;
    final rowCount = (totalCells / 7).ceil();
    final today = DateTime.now();
    final theme = _monthTheme(month);

    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: AppColors.border, width: 1.3),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.10),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: DashedBorderBox(
        borderRadius: 21,
        color: AppColors.border,
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
        child: Column(
          children: [
            ClipPath(
              clipper: CloudWaveClipper(),
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 20),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: theme.colors),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: Image.asset(
                        'assets/images/kitten_sleep.jpg',
                        width: 96,
                        height: 70,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Text(theme.emoji, style: const TextStyle(fontSize: 32)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: InkWell(
                        onTap: _jumpToDatePicker,
                        borderRadius: BorderRadius.circular(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.pets_rounded, size: 15, color: AppColors.textPrimary),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      DateFormat('MMMM yyyy').format(_focusedMonth),
                                      maxLines: 1,
                                      style: AppTheme.displaySerif(
                                        fontSize: 19,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 2),
                                const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.textSecondary, size: 20),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${theme.subtitle} ${theme.emoji}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primaryDark,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.star_rounded, size: 16, color: Color(0xFFF6C253)),
                        SizedBox(height: 4),
                        Icon(Icons.star_rounded, size: 12, color: Color(0xFFF6C253)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left_rounded, size: 22, color: AppColors.textPrimary),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () {
                      setState(() {
                        _focusedMonth = DateTime(year, month - 1);
                        _applyLocalFilters();
                      });
                    },
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () {
                      final now = DateTime.now();
                      setState(() {
                        _focusedMonth = DateTime(now.year, now.month);
                        _selectedDate = DateTime(now.year, now.month, now.day);
                        _applyLocalFilters();
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.primary.withValues(alpha: 0.25),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: const Text(
                        'Today',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_right_rounded, size: 22, color: AppColors.textPrimary),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                        onPressed: () {
                          setState(() {
                            _focusedMonth = DateTime(year, month + 1);
                            _applyLocalFilters();
                          });
                        },
                      ),
                      IconButton(
                        icon: Icon(
                          _calendarExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: AppColors.textPrimary,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 32),
                        onPressed: () => setState(() => _calendarExpanded = !_calendarExpanded),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_calendarExpanded) ...[
            const SizedBox(height: 2),
            Row(
              children: List.generate(7, (idx) {
                const labels = ['S', 'M', 'T', 'W', 'T', 'F', 'S'];
                final isWeekend = idx == 0 || idx == 6;
                return Expanded(
                  child: Center(
                    child: isWeekend
                        ? Container(
                            width: 24,
                            height: 24,
                            decoration: const BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: Text(
                                labels[idx],
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          )
                        : Text(
                            labels[idx],
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textPrimary,
                            ),
                          ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 6),
            ...List.generate(rowCount, (row) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: List.generate(7, (col) {
                    final cellIndex = row * 7 + col;
                    final dayNum = cellIndex - leadingEmpty + 1;
                    if (dayNum < 1 || dayNum > daysInMonth) {
                      return const Expanded(child: SizedBox(height: 40));
                    }
                    final cellDate = DateTime(year, month, dayNum);
                    final key = _fmtDate(cellDate);
                    final postCount = _datesWithCounts[key] ?? 0;
                    final reminderCount = _datesWithReminders[key] ?? 0;
                    final isSelected = cellDate.year == _selectedDate.year &&
                        cellDate.month == _selectedDate.month &&
                        cellDate.day == _selectedDate.day;
                    final isToday = cellDate.year == today.year &&
                        cellDate.month == today.month &&
                        cellDate.day == today.day;

                    return Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          setState(() {
                            _selectedDate = cellDate;
                            _applyLocalFilters();
                          });
                        },
                        child: Container(
                          height: 40,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            gradient: isSelected
                                ? const LinearGradient(
                                    colors: [Color(0xFFEE7B94), Color(0xFFD25B76)],
                                  )
                                : null,
                            color: isSelected
                                ? null
                                : ((postCount > 0 || reminderCount > 0)
                                    ? AppColors.primaryContainer.withValues(alpha: 0.55)
                                    : Colors.transparent),
                            borderRadius: BorderRadius.circular(12),
                            border: isToday && !isSelected
                                ? Border.all(color: AppColors.primary, width: 1.5)
                                : null,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '$dayNum',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: isSelected || postCount > 0 || reminderCount > 0
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSelected ? Colors.white : AppColors.textPrimary,
                                ),
                              ),
                              if (postCount > 0 || reminderCount > 0) ...[
                                const SizedBox(height: 2),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    ...List.generate(
                                      postCount > 3 ? 3 : postCount,
                                      (_) => Container(
                                        width: 4.5,
                                        height: 4.5,
                                        margin: const EdgeInsets.symmetric(horizontal: 1),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: isSelected ? Colors.white : AppColors.peachAccent,
                                        ),
                                      ),
                                    ),
                                    if (reminderCount > 0)
                                      Container(
                                        width: 5,
                                        height: 5,
                                        margin: const EdgeInsets.symmetric(horizontal: 1),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: isSelected ? Colors.amberAccent : AppColors.textPrimary,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              );
            }),
          ],
        ],
        ),
      ),
    );
  }

  Widget _buildSelectedDateHeader() {
    final label = DateFormat('EEEE, MMM d, yyyy').format(_selectedDate);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('✨ ', style: TextStyle(fontSize: 14)),
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                _entries.isEmpty
                    ? 'No memories recorded for this date yet'
                    : '${_entries.length} ${_entries.length == 1 ? 'memory' : 'memories'}',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: () => _openReminderDialog(),
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFF9F7376),
            backgroundColor: Colors.white,
            side: const BorderSide(color: Color(0xFFF5E9EA)),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
          icon: const Icon(Icons.notifications_active_outlined, size: 16),
          label: const Text('Remind', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 6),
        OutlinedButton.icon(
          onPressed: () => _openEditor(),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.primaryDark,
            backgroundColor: AppColors.surface,
            side: const BorderSide(color: AppColors.border),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
          icon: const Icon(Icons.add_rounded, size: 17),
          label: const Text('Add Post', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
        ),
      ],
    );
  }

  Widget _buildSelectedDateReminders() {
    final selectedStr = _fmtDate(_selectedDate);
    final dayReminders = _reminders.where((r) => r.matchesDate(selectedStr)).toList();
    if (dayReminders.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.notifications_active_rounded, size: 15, color: AppColors.primaryDark),
              SizedBox(width: 6),
              Text(
                'Important Date Reminders',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...dayReminders.map((rem) {
            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      rem.time,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.primaryDark,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                rem.title,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: rem.enabled ? AppColors.textPrimary : AppColors.textMuted,
                                  decoration: rem.enabled ? null : TextDecoration.lineThrough,
                                ),
                              ),
                            ),
                            if (rem.repeatYearly) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppColors.peach,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Text(
                                  'Yearly',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (rem.note.isNotEmpty)
                          Text(
                            rem.note,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                          ),
                      ],
                    ),
                  ),
                  Switch(
                    value: rem.enabled,
                    onChanged: (v) => _toggleReminder(rem, v),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 18, color: AppColors.textSecondary),
                    onPressed: () => _openReminderDialog(existing: rem),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded, size: 18, color: AppColors.expense),
                    onPressed: () => _deleteReminder(rem),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<void> _toggleReminder(DiaryReminder rem, bool enabled) async {
    try {
      await ref.read(diaryApiServiceProvider).updateReminder(id: rem.id, enabled: enabled);
      await _loadDiary();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update reminder: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  Future<void> _deleteReminder(DiaryReminder rem) async {
    try {
      await ref.read(diaryApiServiceProvider).deleteReminder(rem.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reminder deleted from Google Drive.')),
      );
      await _loadDiary();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Delete failed: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
    }
  }

  Future<void> _openReminderDialog({DiaryReminder? existing}) async {
    DateTime pickedDate = existing != null
        ? (DateTime.tryParse(existing.date) ?? _selectedDate)
        : _selectedDate;
    TimeOfDay pickedTime = const TimeOfDay(hour: 9, minute: 0);
    if (existing != null) {
      final parts = existing.time.split(':');
      if (parts.length == 2) {
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h != null && m != null) {
          pickedTime = TimeOfDay(hour: h, minute: m);
        }
      }
    }
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    bool repeatYearly = existing?.repeatYearly ?? false;
    bool saving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final timeStr =
              '${pickedTime.hour.toString().padLeft(2, '0')}:${pickedTime.minute.toString().padLeft(2, '0')}';
          return AlertDialog(
            title: Text(existing == null ? 'Set Important Date Reminder' : 'Edit Reminder'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Reminder Title',
                      hintText: "e.g., Mom's Birthday, Anniversary",
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Note (Optional)',
                      hintText: 'Add a short note...',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final d = await showDatePicker(
                              context: ctx,
                              initialDate: pickedDate,
                              firstDate: DateTime(1950),
                              lastDate: DateTime(2100),
                            );
                            if (d != null) setLocal(() => pickedDate = d);
                          },
                          icon: const Icon(Icons.calendar_today_rounded, size: 16),
                          label: Text(DateFormat('MMM d, yyyy').format(pickedDate)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: ctx,
                            initialTime: pickedTime,
                          );
                          if (t != null) setLocal(() => pickedTime = t);
                        },
                        icon: const Icon(Icons.access_time_rounded, size: 16),
                        label: Text(timeStr),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Repeat every year', style: TextStyle(fontSize: 14)),
                    subtitle: const Text('Great for birthdays & anniversaries', style: TextStyle(fontSize: 12)),
                    value: repeatYearly,
                    onChanged: (v) => setLocal(() => repeatYearly = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: saving
                    ? null
                    : () async {
                        final title = titleCtrl.text.trim();
                        if (title.isEmpty) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(content: Text('Please enter a reminder title.')),
                          );
                          return;
                        }
                        setLocal(() => saving = true);
                        try {
                          final api = ref.read(diaryApiServiceProvider);
                          final dateStr = DateFormat('yyyy-MM-dd').format(pickedDate);
                          if (existing == null) {
                            await api.createReminder(
                              date: dateStr,
                              time: timeStr,
                              title: title,
                              note: noteCtrl.text.trim(),
                              repeatYearly: repeatYearly,
                            );
                          } else {
                            await api.updateReminder(
                              id: existing.id,
                              date: dateStr,
                              time: timeStr,
                              title: title,
                              note: noteCtrl.text.trim(),
                              repeatYearly: repeatYearly,
                            );
                          }
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (e) {
                          setLocal(() => saving = false);
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
                            );
                          }
                        }
                      },
                child: Text(saving ? 'Saving...' : 'Save Reminder'),
              ),
            ],
          );
        },
      ),
    );

    if (saved == true) {
      await _loadDiary();
    }
  }

  Future<void> _openRemindersAndNotificationsSheet() async {
    await ReminderNotificationService.instance.markAllRead();
    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return DefaultTabController(
          length: 2,
          child: DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.7,
            maxChildSize: 0.9,
            builder: (_, scrollCtrl) {
              return Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Reminders & Notifications',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                          ),
                        ),
                        if (ReminderNotificationService.instance.canRequestWebPermission)
                          TextButton.icon(
                            onPressed: () async {
                              final granted = await ReminderNotificationService.instance.requestBrowserPermission();
                              if (ctx.mounted) {
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      granted
                                          ? 'Browser notifications enabled!'
                                          : 'Browser notification permission not granted.',
                                    ),
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.notifications_active_outlined, size: 16),
                            label: const Text('Enable Alerts', style: TextStyle(fontSize: 12)),
                          ),
                        IconButton(
                          tooltip: 'Add Reminder',
                          onPressed: () {
                            Navigator.pop(ctx);
                            _openReminderDialog();
                          },
                          icon: const Icon(Icons.add_alarm_rounded, color: AppColors.primary),
                        ),
                      ],
                    ),
                  ),
                  const TabBar(
                    tabs: [
                      Tab(text: 'Important Dates'),
                      Tab(text: 'Notification Log'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _reminders.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.event_available_rounded, size: 42, color: AppColors.textMuted),
                                      const SizedBox(height: 10),
                                      const Text(
                                        'No important date reminders yet',
                                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                                      ),
                                      const SizedBox(height: 6),
                                      const Text(
                                        'Set reminders for birthdays, anniversaries, or special days.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                                      ),
                                      const SizedBox(height: 14),
                                      ElevatedButton.icon(
                                        onPressed: () {
                                          Navigator.pop(ctx);
                                          _openReminderDialog();
                                        },
                                        icon: const Icon(Icons.add_alarm_rounded),
                                        label: const Text('Add Reminder'),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : ListView.builder(
                                controller: scrollCtrl,
                                padding: const EdgeInsets.all(16),
                                itemCount: _reminders.length,
                                itemBuilder: (_, i) {
                                  final r = _reminders[i];
                                  return Card(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    child: ListTile(
                                      leading: CircleAvatar(
                                        backgroundColor: AppColors.primaryContainer,
                                        child: const Icon(Icons.alarm_rounded, color: AppColors.primary, size: 20),
                                      ),
                                      title: Text(r.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                                      subtitle: Text(
                                        '${r.date} at ${r.time}${r.repeatYearly ? ' · Yearly' : ''}${r.note.isNotEmpty ? '\n${r.note}' : ''}',
                                      ),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            icon: const Icon(Icons.edit_outlined, size: 18),
                                            onPressed: () {
                                              Navigator.pop(ctx);
                                              _openReminderDialog(existing: r);
                                            },
                                          ),
                                          IconButton(
                                            icon: const Icon(Icons.delete_outline_rounded, size: 18, color: AppColors.expense),
                                            onPressed: () {
                                              Navigator.pop(ctx);
                                              _deleteReminder(r);
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                        ValueListenableBuilder<List<ReminderNotificationItem>>(
                          valueListenable: ReminderNotificationService.instance.notifications,
                          builder: (_, items, __) {
                            if (items.isEmpty) {
                              return const Center(
                                child: Text(
                                  'No notifications triggered yet.',
                                  style: TextStyle(color: AppColors.textSecondary),
                                ),
                              );
                            }
                            return ListView.builder(
                              controller: scrollCtrl,
                              padding: const EdgeInsets.all(16),
                              itemCount: items.length,
                              itemBuilder: (_, i) {
                                final n = items[i];
                                return Card(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  child: ListTile(
                                    leading: const Icon(Icons.notifications_active_rounded, color: Color(0xFF7C3AED)),
                                    title: Text(n.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                                    subtitle: Text('${n.body}\n${n.date}'),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildEmptyState() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 22),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFF5E9EA)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFBA8F92).withOpacity(0.05),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          SizedBox(
            width: 88,
            height: 76,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 78,
                  height: 54,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3ECFF),
                    borderRadius: BorderRadius.circular(28),
                  ),
                ),
                Transform.rotate(
                  angle: -0.08,
                  child: Container(
                    width: 56,
                    height: 52,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFDDD6FE)),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFBA8F92).withOpacity(0.10),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Container(
                      margin: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFFFDE68A), Color(0xFFF472B6), Color(0xFFD6B2B5)],
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.landscape_rounded, color: Colors.white, size: 22),
                    ),
                  ),
                ),
                Positioned(
                  right: 10,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.08),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                    child: const Icon(Icons.favorite_rounded, size: 12, color: Color(0xFFEC4899)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            _searchQuery.trim().isNotEmpty
                ? 'No memories match "$_searchQuery"'
                : 'A blank page for ${DateFormat('MMM d').format(_selectedDate)}',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Write whatever is on your mind and attach photos. You can add multiple posts on the same date!',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary, height: 1.4),
          ),
          const SizedBox(height: 18),
          Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFEE7B94), Color(0xFFD25B76)],
              ),
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.30),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => _openEditor(),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.edit_rounded, color: Colors.white, size: 17),
                      SizedBox(width: 8),
                      Text(
                        'Write a Memory',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMemoryCard(DiaryEntry entry) {
    final api = ref.read(diaryApiServiceProvider);
    final parsedCreated = DateTime.tryParse(entry.createdAt)?.toLocal();
    final timeStr = parsedCreated != null ? DateFormat('h:mm a').format(parsedCreated) : '';

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: () => _openReader(entry),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (_showAllTimeline || _searchQuery.trim().isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(right: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.primaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        entry.date,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primaryDark,
                        ),
                      ),
                    ),
                  if (entry.mood.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.peach,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        entry.mood,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  const Spacer(),
                  if (timeStr.isNotEmpty)
                    Text(
                      timeStr,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                    ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_horiz_rounded, size: 20, color: AppColors.textSecondary),
                    onSelected: (val) {
                      if (val == 'edit') _openEditor(existing: entry);
                      if (val == 'delete') _deleteEntry(entry);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            Icon(Icons.edit_outlined, size: 18),
                            SizedBox(width: 8),
                            Text('Edit'),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline_rounded, size: 18, color: AppColors.expense),
                            SizedBox(width: 8),
                            Text('Delete', style: TextStyle(color: AppColors.expense)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (entry.title.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  entry.title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
              ],
              if (entry.photos.isNotEmpty) ...[
                const SizedBox(height: 12),
                Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 185,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceVariant,
                        border: Border.all(color: AppColors.border),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Image.network(
                        api.getDiaryPhotoUrl(
                          entry.photos.first.driveFileId,
                          token: _gdriveToken,
                        ),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Center(
                          child: Icon(Icons.broken_image_outlined, color: AppColors.textMuted),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              if (entry.content.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  entry.content,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    color: AppColors.textSecondary,
                    height: 1.5,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// NOTION-STYLE MEMORY READER PAGE
// =============================================================================
class _MemoryReaderPage extends ConsumerWidget {
  final DiaryEntry entry;
  final String gdriveToken;

  const _MemoryReaderPage({
    required this.entry,
    required this.gdriveToken,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.read(diaryApiServiceProvider);
    final parsedDate = DateTime.tryParse(entry.date);
    final dateLabel = parsedDate != null
        ? DateFormat('EEEE, MMMM d, yyyy').format(parsedDate)
        : entry.date;

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.pop(context, false),
        ),
        title: Text(
          dateLabel,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
        ),
        actions: [
          IconButton(
            tooltip: 'Edit Memory',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final updated = await Navigator.push<bool>(
                context,
                MaterialPageRoute(
                  builder: (_) => _MemoryEditorPage(
                    initialDate: parsedDate ?? DateTime.now(),
                    existing: entry,
                    gdriveToken: gdriveToken,
                  ),
                ),
              );
              if (updated == true && context.mounted) {
                Navigator.pop(context, true);
              }
            },
          ),
          IconButton(
            tooltip: 'Delete Memory',
            icon: const Icon(Icons.delete_outline_rounded, color: AppColors.expense),
            onPressed: () async {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Delete Memory?'),
                  content: const Text('This will remove this memory and its photos from Google Drive.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: AppColors.expense),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Delete', style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ),
              );
              if (confirm != true) return;
              await api.deleteDiaryEntry(entry.id);
              if (context.mounted) Navigator.pop(context, true);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(22, 10, 22, 32),
        children: [
          if (entry.mood.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.peach,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  entry.mood,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          Text(
            entry.title.isEmpty ? 'Untitled Memory' : entry.title,
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
              letterSpacing: -0.4,
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Divider(color: AppColors.border),
          ),
          if (entry.photos.isNotEmpty) ...[
            Center(
              child: Container(
                margin: const EdgeInsets.only(bottom: 18),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: AppColors.border, width: 1.2),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(17),
                  child: Image.network(
                    api.getDiaryPhotoUrl(entry.photos.first.driveFileId, token: gdriveToken),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox(
                      height: 180,
                      child: Center(child: Icon(Icons.broken_image_outlined)),
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (entry.content.isNotEmpty)
            SelectableText(
              entry.content,
              style: const TextStyle(
                fontSize: 16,
                color: AppColors.textPrimary,
                height: 1.7,
              ),
            ),
        ],
      ),
    );
  }
}

// =============================================================================
// NOTION-STYLE MEMORY EDITOR PAGE (CREATE & UPDATE)
// =============================================================================
class _MemoryEditorPage extends ConsumerStatefulWidget {
  final DateTime initialDate;
  final DiaryEntry? existing;
  final String gdriveToken;

  const _MemoryEditorPage({
    required this.initialDate,
    required this.gdriveToken,
    this.existing,
  });

  @override
  ConsumerState<_MemoryEditorPage> createState() => _MemoryEditorPageState();
}

class _MemoryEditorPageState extends ConsumerState<_MemoryEditorPage> {
  late DateTime _date;
  late TextEditingController _titleCtrl;
  late TextEditingController _contentCtrl;
  String _mood = '';
  List<DiaryPhoto> _photos = [];
  bool _isUploadingPhoto = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _date = widget.initialDate;
    _titleCtrl = TextEditingController(text: widget.existing?.title ?? '');
    _contentCtrl = TextEditingController(text: widget.existing?.content ?? '');
    _mood = widget.existing?.mood ?? '';
    _photos = List<DiaryPhoto>.from((widget.existing?.photos ?? []).take(1));
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _contentCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickAndUploadPhoto() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
      maxWidth: 1920,
    );
    if (picked == null) return;

    setState(() => _isUploadingPhoto = true);
    final api = ref.read(diaryApiServiceProvider);
    try {
      final bytes = await picked.readAsBytes();
      final ext = picked.name.split('.').last.toLowerCase();
      final mime = ext == 'png'
          ? 'image/png'
          : (ext == 'webp' ? 'image/webp' : 'image/jpeg');
      final uploaded = await api.uploadDiaryPhoto(
        filename: picked.name.isEmpty ? 'memory.jpg' : picked.name,
        mimeType: mime,
        bytes: bytes,
      );
      if (!mounted) return;
      // Restrict to exactly 1 photo per memory
      setState(() => _photos = [uploaded]);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Photo upload failed: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
    } finally {
      if (mounted) setState(() => _isUploadingPhoto = false);
    }
  }

  Future<void> _save() async {
    if (_titleCtrl.text.trim().isEmpty && _contentCtrl.text.trim().isEmpty && _photos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Write something or attach a photo first!')),
      );
      return;
    }

    setState(() => _isSaving = true);
    final api = ref.read(diaryApiServiceProvider);
    final dateStr = DateFormat('yyyy-MM-dd').format(_date);

    try {
      if (widget.existing == null) {
        await api.createDiaryEntry(
          date: dateStr,
          title: _titleCtrl.text.trim(),
          content: _contentCtrl.text.trim(),
          mood: _mood,
          photos: _photos,
        );
      } else {
        await api.updateDiaryEntry(
          id: widget.existing!.id,
          date: dateStr,
          title: _titleCtrl.text.trim(),
          content: _contentCtrl.text.trim(),
          mood: _mood,
          photos: _photos,
        );
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: ${e.toString().replaceFirst('Exception: ', '')}')),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.read(diaryApiServiceProvider);
    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        elevation: 0,
        title: Text(
          widget.existing == null ? 'New Memory' : 'Edit Memory',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ElevatedButton.icon(
              onPressed: (_isSaving || _isUploadingPhoto) ? null : _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              icon: _isSaving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.cloud_upload_outlined, size: 18),
              label: Text(_isSaving ? 'Saving...' : 'Save to Drive'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 48),
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ActionChip(
                avatar: const Icon(Icons.calendar_today_rounded, size: 16, color: AppColors.primary),
                backgroundColor: AppColors.primaryContainer,
                side: BorderSide.none,
                label: Text(
                  DateFormat('EEE, MMM d, yyyy').format(_date),
                  style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.primary),
                ),
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) setState(() => _date = picked);
                },
              ),
              ActionChip(
                avatar: _isUploadingPhoto
                    ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.add_photo_alternate_outlined, size: 18, color: AppColors.textPrimary),
                backgroundColor: AppColors.surfaceVariant,
                side: const BorderSide(color: AppColors.border),
                label: Text(
                  _isUploadingPhoto
                      ? 'Uploading to Drive...'
                      : (_photos.isEmpty ? 'Add Photo (Max 1)' : 'Replace Photo'),
                ),
                onPressed: _isUploadingPhoto ? null : _pickAndUploadPhoto,
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _kMoodOptions.map((m) {
                final selected = _mood == m;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(m, style: const TextStyle(fontSize: 12.5)),
                    selected: selected,
                    selectedColor: AppColors.peach,
                    backgroundColor: AppColors.surfaceVariant,
                    side: BorderSide(color: selected ? AppColors.peachAccent : AppColors.border),
                    onSelected: (val) => setState(() => _mood = val ? m : ''),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _titleCtrl,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
            decoration: const InputDecoration(
              hintText: 'Untitled memory...',
              hintStyle: TextStyle(color: AppColors.textMuted),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
          ),
          const Divider(color: AppColors.border),
          const SizedBox(height: 12),
          if (_photos.isNotEmpty) ...[
            Center(
              child: Stack(
                children: [
                  Container(
                    height: 200,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(15),
                      child: Image.network(
                        api.getDiaryPhotoUrl(_photos.first.driveFileId, token: widget.gdriveToken),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.image_outlined)),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: InkWell(
                      onTap: () => setState(() => _photos.clear()),
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.close_rounded, size: 16, color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: _contentCtrl,
            maxLines: null,
            minLines: 8,
            keyboardType: TextInputType.multiline,
            style: const TextStyle(
              fontSize: 15.5,
              color: AppColors.textPrimary,
              height: 1.65,
            ),
            decoration: const InputDecoration(
              hintText: 'Write whatever is on your mind...',
              hintStyle: TextStyle(color: AppColors.textMuted),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ],
      ),
    );
  }
}
