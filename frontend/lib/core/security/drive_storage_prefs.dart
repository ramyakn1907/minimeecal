import 'dart:math';
import 'package:shared_preferences/shared_preferences.dart';

class DriveStoragePrefs {
  static const String _keyToken = 'gdrive_token';
  static const String _keyEmail = 'gdrive_email';
  static const String _keyFolderId = 'gdrive_folder_id';

  static const String _keyAccountToken = 'minimee_account_token';
  static const String _keyAccountUserId = 'minimee_account_user_id';
  static const String _keyAccountName = 'minimee_account_name';
  static const String _keyAccountPassword = 'minimee_account_password';
  static const String _keyDeviceId = 'minimee_device_id';

  Future<void> saveSession({
    required String token,
    required String email,
    String folderId = '',
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyToken, token);
    await prefs.setString(_keyEmail, email);
    await prefs.setString(_keyFolderId, folderId);
  }

  Future<String> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_keyToken) ?? '').trim();
  }

  Future<String> getEmail() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_keyEmail) ?? '').trim();
  }

  Future<String> getFolderId() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_keyFolderId) ?? '').trim();
  }

  Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyToken);
    await prefs.remove(_keyEmail);
    await prefs.remove(_keyFolderId);
  }

  Future<String> getOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = (prefs.getString(_keyDeviceId) ?? '').trim();
    if (existing.isNotEmpty) return existing;
    final rng = Random.secure();
    final suffix = List.generate(12, (_) => rng.nextInt(16).toRadixString(16)).join();
    final id = 'dev_${DateTime.now().millisecondsSinceEpoch}_$suffix';
    await prefs.setString(_keyDeviceId, id);
    return id;
  }

  Future<void> saveAccountSession({
    required String token,
    required String userId,
    required String name,
    String password = '',
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyAccountToken, token);
    await prefs.setString(_keyAccountUserId, userId);
    await prefs.setString(_keyAccountName, name);
    if (password.isNotEmpty) {
      await prefs.setString(_keyAccountPassword, password);
    }
  }

  Future<String> getAccountToken() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_keyAccountToken) ?? '').trim();
  }

  Future<String> getAccountUserId() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_keyAccountUserId) ?? '').trim();
  }

  Future<String> getAccountName() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(_keyAccountName) ?? '').trim();
  }

  Future<String> getAccountPassword() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyAccountPassword) ?? '';
  }

  Future<void> clearAccountSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyAccountToken);
    await prefs.remove(_keyAccountUserId);
    await prefs.remove(_keyAccountName);
    await prefs.remove(_keyAccountPassword);
  }
}
