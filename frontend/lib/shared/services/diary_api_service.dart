import 'dart:convert';
import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/api_config.dart';
import '../../core/network/api_client.dart';
import '../../core/security/drive_storage_prefs.dart';
import '../models/diary_model.dart';

final diaryApiServiceProvider = Provider<DiaryApiService>((ref) {
  return DiaryApiService(ApiClient(), DriveStoragePrefs());
});

class DiaryApiService {
  final ApiClient _client;
  final DriveStoragePrefs _prefs;

  DiaryApiService(this._client, this._prefs);

  // ---------------- MINIMEE SINGLE-SESSION ACCOUNT AUTH ----------------
  Future<bool> isAccountLoggedIn() async {
    final token = await _prefs.getAccountToken();
    final userId = await _prefs.getAccountUserId();
    return token.isNotEmpty && userId.isNotEmpty;
  }

  Future<String> getLoggedInUserId() => _prefs.getAccountUserId();
  Future<String> getLoggedInUserName() => _prefs.getAccountName();

  Future<void> registerAccount({
    required String userId,
    required String password,
    required String name,
  }) async {
    final deviceId = await _prefs.getOrCreateDeviceId();
    final res = await _client.post(ApiConfig.authRegister, {
      'user_id': userId.trim(),
      'password': password,
      'name': name.trim(),
      'device_id': deviceId,
    });
    final token = (res['access_token'] ?? '').toString();
    final user = Map<String, dynamic>.from(res['user'] ?? {});
    if (token.isEmpty) {
      throw Exception('Server did not return a session token.');
    }
    await _prefs.saveAccountSession(
      token: token,
      userId: (user['user_id'] ?? userId).toString(),
      name: (user['name'] ?? name).toString(),
      password: password,
    );
    await backupCredentialsToDriveIfConnected();
  }

  Future<void> loginAccount({
    required String userId,
    required String password,
    bool forceLogin = false,
  }) async {
    final deviceId = await _prefs.getOrCreateDeviceId();
    final res = await _client.post(ApiConfig.authLogin, {
      'user_id': userId.trim(),
      'password': password,
      'device_id': deviceId,
      'force_login': forceLogin,
    });
    final token = (res['access_token'] ?? '').toString();
    final user = Map<String, dynamic>.from(res['user'] ?? {});
    if (token.isEmpty) {
      throw Exception('Server did not return a session token.');
    }
    await _prefs.saveAccountSession(
      token: token,
      userId: (user['user_id'] ?? userId).toString(),
      name: (user['name'] ?? userId).toString(),
      password: password,
    );
    await backupCredentialsToDriveIfConnected();
  }

  Future<void> backupCredentialsToDriveIfConnected() async {
    try {
      final driveToken = await _prefs.getToken();
      final userId = await _prefs.getAccountUserId();
      final password = await _prefs.getAccountPassword();
      final name = await _prefs.getAccountName();
      if (driveToken.isEmpty || userId.isEmpty || password.isEmpty) return;
      await _client.post(
        ApiConfig.authBackupCredentials,
        {'user_id': userId, 'password': password, 'name': name},
        token: driveToken,
      );
    } catch (_) {}
  }

  Future<Map<String, String>> recoverCredentialsFromDrive() async {
    final driveToken = await _requireToken();
    final res = await _client.post(
      ApiConfig.authRecoverFromDrive,
      {},
      token: driveToken,
    );
    return {
      'user_id': (res['user_id'] ?? '').toString(),
      'password': (res['password'] ?? '').toString(),
      'name': (res['name'] ?? '').toString(),
    };
  }

  Future<void> logoutAccount() async {
    final userId = await _prefs.getAccountUserId();
    final deviceId = await _prefs.getOrCreateDeviceId();
    if (userId.isNotEmpty) {
      await _client.post(ApiConfig.authLogout, {
        'user_id': userId,
        'device_id': deviceId,
      });
    }
    await _prefs.clearAccountSession();
    await _prefs.clearSession();
  }

  Future<void> clearLocalAccountSession() async {
    await _prefs.clearAccountSession();
    await _prefs.clearSession();
  }

  /// Returns true if session is valid, false if invalidated by another device.
  /// If offline/unreachable, returns true so local usage isn't blocked.
  Future<bool> verifySession() async {
    final token = await _prefs.getAccountToken();
    if (token.isEmpty) return false;
    try {
      await _client.get(ApiConfig.authSession, token: token);
      return true;
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('another device') ||
          msg.contains('session expired') ||
          msg.contains('(401)')) {
        await _prefs.clearAccountSession();
        return false;
      }
      return true;
    }
  }

  /// Captures ?token=...&email=...&folder_id=... when returning from Google OAuth on Web.
  Future<bool> captureWebOAuthRedirectIfPresent() async {
    if (!kIsWeb) return false;
    final params = Uri.base.queryParameters;
    final token = (params['token'] ?? '').trim();
    final email = (params['email'] ?? '').trim();
    final folderId = (params['folder_id'] ?? '').trim();
    if (token.isNotEmpty && email.isNotEmpty) {
      await _prefs.saveSession(token: token, email: email, folderId: folderId);
      return true;
    }
    return false;
  }

  Future<Map<String, String>> getGoogleAuthSession({
    String purpose = 'drive_diary',
    String? returnUrl,
    String? loginHint,
  }) async {
    final defaultReturn = kIsWeb && (Uri.base.scheme == 'http' || Uri.base.scheme == 'https')
        ? Uri.base.origin
        : 'mobile_app';
    final params = <String, dynamic>{
      'purpose': purpose,
      'return_url': returnUrl ?? defaultReturn,
    };
    if (loginHint != null && loginHint.trim().isNotEmpty) {
      params['login_hint'] = loginHint.trim();
    }
    final res = await _client.get(ApiConfig.authGoogleUrl, queryParams: params);
    final url = res['auth_url'] ?? res['authorization_url'];
    if (url == null || url.toString().isEmpty) {
      throw Exception('Backend did not return a valid Google authentication URL.');
    }
    return {
      'auth_url': url.toString(),
      'session_id': (res['session_id'] ?? '').toString(),
    };
  }

  Future<bool> pollAndSaveGoogleDriveAuth(String sessionId) async {
    if (sessionId.isEmpty) return false;
    try {
      final res = await _client.get(
        ApiConfig.authGooglePoll,
        queryParams: {'session_id': sessionId},
      );
      if (res['status'] == 'completed') {
        final token = (res['token'] ?? '').toString();
        final email = (res['email'] ?? '').toString();
        final folderId = (res['folder_id'] ?? '').toString();
        if (token.isNotEmpty && email.isNotEmpty) {
          await _prefs.saveSession(token: token, email: email, folderId: folderId);
          await backupCredentialsToDriveIfConnected();
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  Future<String> getDiaryGdriveToken() => _prefs.getToken();

  Future<String> getSavedDriveEmail() => _prefs.getEmail();

  Future<String> _requireToken() async {
    final token = await getDiaryGdriveToken();
    if (token.isEmpty) {
      throw Exception('Please connect your Google Drive account to use Memories Diary.');
    }
    return token;
  }

  Future<void> disconnectDrive() async {
    final token = await getDiaryGdriveToken();
    if (token.isNotEmpty) {
      try {
        await _client.post(ApiConfig.authDisconnect, {}, token: token);
      } catch (_) {}
    }
    await _prefs.clearSession();
  }

  String getDiaryPhotoUrl(String driveFileId, {String? token}) {
    final base = ApiConfig.baseUrl.endsWith('/')
        ? ApiConfig.baseUrl.substring(0, ApiConfig.baseUrl.length - 1)
        : ApiConfig.baseUrl;
    final url = '$base${ApiConfig.diaryPhotos}/$driveFileId';
    if (token != null && token.isNotEmpty) {
      return '$url?token=${Uri.encodeComponent(token)}';
    }
    return url;
  }

  Future<Map<String, dynamic>> getDiaryStatus() async {
    final token = await getDiaryGdriveToken();
    if (token.isEmpty) {
      return {'connected': false, 'entries_count': 0};
    }
    try {
      final res = await _client.get(ApiConfig.diaryStatus, token: token);
      return Map<String, dynamic>.from(res);
    } catch (_) {
      return {'connected': false, 'entries_count': 0};
    }
  }

  Future<DiaryListResponse> getDiaryEntries({
    String? date,
    String? month,
    String? search,
  }) async {
    final token = await _requireToken();
    final params = <String, dynamic>{};
    if (date != null && date.isNotEmpty) params['date'] = date;
    if (month != null && month.isNotEmpty) params['month'] = month;
    if (search != null && search.trim().isNotEmpty) params['search'] = search.trim();
    final res = await _client.get(
      ApiConfig.diaryEntries,
      queryParams: params.isEmpty ? null : params,
      token: token,
    );
    return DiaryListResponse.fromJson(Map<String, dynamic>.from(res));
  }

  Future<DiaryPhoto> uploadDiaryPhoto({
    required String filename,
    required String mimeType,
    required Uint8List bytes,
    String caption = '',
  }) async {
    final token = await _requireToken();
    final res = await _client.post(
      ApiConfig.diaryPhotos,
      {
        'filename': filename,
        'mime_type': mimeType,
        'base64_data': base64Encode(bytes),
        'caption': caption,
      },
      token: token,
    );
    return DiaryPhoto.fromJson(Map<String, dynamic>.from(res['photo'] ?? {}));
  }

  Future<DiaryEntry> createDiaryEntry({
    required String date,
    String title = '',
    required String content,
    String mood = '',
    List<String> tags = const [],
    List<DiaryPhoto> photos = const [],
  }) async {
    final token = await _requireToken();
    final res = await _client.post(
      ApiConfig.diaryEntries,
      {
        'date': date,
        'title': title,
        'content': content,
        'mood': mood,
        'tags': tags,
        'photos': photos.map((p) => p.toJson()).toList(),
      },
      token: token,
    );
    return DiaryEntry.fromJson(Map<String, dynamic>.from(res['entry'] ?? {}));
  }

  Future<DiaryEntry> updateDiaryEntry({
    required String id,
    String? date,
    String? title,
    String? content,
    String? mood,
    List<String>? tags,
    List<DiaryPhoto>? photos,
  }) async {
    final token = await _requireToken();
    final body = <String, dynamic>{};
    if (date != null) body['date'] = date;
    if (title != null) body['title'] = title;
    if (content != null) body['content'] = content;
    if (mood != null) body['mood'] = mood;
    if (tags != null) body['tags'] = tags;
    if (photos != null) body['photos'] = photos.map((p) => p.toJson()).toList();
    final res = await _client.put(
      '${ApiConfig.diaryEntries}/$id',
      body,
      token: token,
    );
    return DiaryEntry.fromJson(Map<String, dynamic>.from(res['entry'] ?? {}));
  }

  Future<void> deleteDiaryEntry(String id) async {
    final token = await _requireToken();
    await _client.delete(
      '${ApiConfig.diaryEntries}/$id',
      token: token,
    );
  }

  // ---------------- IMPORTANT DATE REMINDERS ----------------
  Future<DiaryReminderListResponse> getReminders({String? month}) async {
    final token = await _requireToken();
    final params = <String, dynamic>{};
    if (month != null && month.isNotEmpty) params['month'] = month;
    final res = await _client.get(
      ApiConfig.diaryReminders,
      queryParams: params.isEmpty ? null : params,
      token: token,
    );
    return DiaryReminderListResponse.fromJson(Map<String, dynamic>.from(res));
  }

  Future<DiaryReminder> createReminder({
    required String date,
    required String time,
    required String title,
    String note = '',
    bool repeatYearly = false,
    bool enabled = true,
  }) async {
    final token = await _requireToken();
    final res = await _client.post(
      ApiConfig.diaryReminders,
      {
        'date': date,
        'time': time,
        'title': title,
        'note': note,
        'repeat_yearly': repeatYearly,
        'enabled': enabled,
      },
      token: token,
    );
    return DiaryReminder.fromJson(Map<String, dynamic>.from(res['reminder'] ?? {}));
  }

  Future<DiaryReminder> updateReminder({
    required String id,
    String? date,
    String? time,
    String? title,
    String? note,
    bool? repeatYearly,
    bool? enabled,
  }) async {
    final token = await _requireToken();
    final body = <String, dynamic>{};
    if (date != null) body['date'] = date;
    if (time != null) body['time'] = time;
    if (title != null) body['title'] = title;
    if (note != null) body['note'] = note;
    if (repeatYearly != null) body['repeat_yearly'] = repeatYearly;
    if (enabled != null) body['enabled'] = enabled;
    final res = await _client.put(
      '${ApiConfig.diaryReminders}/$id',
      body,
      token: token,
    );
    return DiaryReminder.fromJson(Map<String, dynamic>.from(res['reminder'] ?? {}));
  }

  Future<void> deleteReminder(String id) async {
    final token = await _requireToken();
    await _client.delete(
      '${ApiConfig.diaryReminders}/$id',
      token: token,
    );
  }
}
