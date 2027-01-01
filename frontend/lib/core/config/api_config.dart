import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

class ApiConfig {
  // Optional compile-time override, e.g.:
  // flutter run --dart-define=API_BASE_URL=http://localhost:8000
  static const String _envBaseUrl = String.fromEnvironment('API_BASE_URL');

  static const String androidEmulatorBaseUrl = 'http://10.0.2.2:8000';
  static const String localBaseUrl = 'http://localhost:8000';

  static String baseUrl = _envBaseUrl.isNotEmpty
      ? _envBaseUrl
      : (!kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? androidEmulatorBaseUrl
          : localBaseUrl);

  // Authentication & Google Drive
  static const String authGoogleUrl = '/api/auth/google/url';
  static const String authGooglePoll = '/api/auth/google/poll';
  static const String authGoogleCallback = '/api/auth/google/callback';
  static const String authRegister = '/api/auth/register';
  static const String authLogin = '/api/auth/login';
  static const String authLogout = '/api/auth/logout';
  static const String authSession = '/api/auth/session';
  static const String authBackupCredentials = '/api/auth/backup-credentials';
  static const String authRecoverFromDrive = '/api/auth/recover-from-drive';
  static const String authMe = '/api/auth/me';
  static const String authDisconnect = '/api/auth/disconnect';

  // Memories Diary (Google Drive)
  static const String diaryStatus = '/api/diary/status';
  static const String diaryEntries = '/api/diary/entries';
  static const String diaryPhotos = '/api/diary/photos';
  static const String diaryReminders = '/api/diary/reminders';
}
