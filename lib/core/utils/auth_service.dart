import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'resonanse_api_client.dart';
import 'secure_storage.dart';
import 'user_utils.dart';

/// Сервис аутентификации.
/// Хранит секреты в Android Keystore и управляет их жизненным циклом.
class AuthService {
  AuthService._();

  static final AuthService instance = AuthService._();

  String? _token;
  String? _userId;

  String? get token => _token;
  String? get userId => _userId;
  bool get isAuthenticated => _token != null && _userId != null;

  /// Загрузить сохранённый токен из хранилища.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _token = await _readAndMigrateSecret(prefs, 'auth_token');
    _userId = prefs.getString('auth_user_id');
    // A token without its identity (or vice versa) is unusable and usually
    // indicates an interrupted migration/restore. Do not keep a half-authenticated
    // in-memory state that can produce confusing API failures.
    if ((_token == null) != (_userId == null)) {
      _token = null;
      _userId = null;
      await SecureStorage.delete('auth_token');
      await prefs.remove('auth_token');
      await prefs.remove('auth_user_id');
    }
  }

  Future<String?> _readAndMigrateSecret(
    SharedPreferences prefs,
    String key,
  ) async {
    try {
      final String? secureValue = await SecureStorage.read(key);
      if (secureValue != null) return secureValue;
      final String? legacyValue = prefs.getString(key);
      if (legacyValue != null) {
        await SecureStorage.write(key, legacyValue);
        await prefs.remove(key);
      }
      return legacyValue;
    } on PlatformException catch (error) {
      debugPrint('[AuthService] Secure storage unavailable: ${error.code}');
      return prefs.getString(key);
    }
  }

  Future<void> _writeSecret(String key, String value) async {
    await SecureStorage.write(key, value);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }

  /// Зарегистрировать или авторизовать userId на сервере.
  Future<AuthenticationResult> authenticate(String userId) async {
    try {
      await ResonanseApiClient.ensureResolved();

      final prefs = await SharedPreferences.getInstance();
      String? ownershipKey = await _readAndMigrateSecret(
        prefs,
        'auth_ownership_key',
      );
      ownershipKey ??= _generateOwnershipKey();

      final response = await ResonanseApiClient.postJson(
        '/auth/register',
        <String, dynamic>{'userId': userId, 'ownershipKey': ownershipKey},
        // Старый валидный токен нужен один раз для безопасной миграции аккаунта.
        skipAuth: _token == null,
      );

      if (response.statusCode != 200) {
        debugPrint('[AuthService] Registration failed: ${response.statusCode}');
        return AuthenticationResult.authFailed;
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      _token = data['token'] as String?;
      _userId = data['userId'] as String?;

      if (_token == null || _userId == null) {
        debugPrint('[AuthService] Invalid registration response');
        return AuthenticationResult.authFailed;
      }

      await _writeSecret('auth_token', _token!);
      await prefs.setString('auth_user_id', _userId!);
      await _writeSecret('auth_ownership_key', ownershipKey);

      final String? username = await getUsername();
      final String nickname = await getNickname() ?? '';
      if (username != null && username.isNotEmpty) {
        final ProfileSaveResult profileResult =
            await saveServerProfile(username, nickname);
        if (profileResult == ProfileSaveResult.usernameTaken) {
          return AuthenticationResult.usernameTaken;
        }
        if (profileResult != ProfileSaveResult.success) {
          return AuthenticationResult.profileSyncFailed;
        }
      }

      debugPrint('[AuthService] Authenticated as $_userId');
      return AuthenticationResult.success;
    } catch (e) {
      debugPrint('[AuthService] Authentication error: $e');
      return AuthenticationResult.authFailed;
    }
  }

  String _generateOwnershipKey() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<String?> createWebSocketTicket() async {
    if (_token == null) return null;
    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/ws-ticket',
        <String, dynamic>{},
      );
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return data['ticket'] as String?;
    } catch (e) {
      debugPrint('[AuthService] WebSocket ticket request failed: $e');
      return null;
    }
  }

  /// Попробовать обновить токен, если он близок к истечению.
  Future<void> tryRefresh() async {
    if (_token == null) return;

    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/refresh',
        <String, dynamic>{},
        skipAuth: false,
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final newToken = data['token'] as String?;
        if (newToken != null && newToken != _token) {
          _token = newToken;
          await _writeSecret('auth_token', _token!);
          debugPrint('[AuthService] Token refreshed');
        }
      }
    } catch (e) {
      debugPrint('[AuthService] Token refresh failed: $e');
    }
  }

  /// Сбросить токен (logout).
  Future<void> clear({bool forgetAccount = false}) async {
    _token = null;
    _userId = null;
    final prefs = await SharedPreferences.getInstance();
    await SecureStorage.delete('auth_token');
    await prefs.remove('auth_token');
    await prefs.remove('auth_user_id');
    if (forgetAccount) {
      await SecureStorage.delete('auth_ownership_key');
      await prefs.remove('auth_ownership_key');
    }
  }

  /// Получить заголовок Authorization.
  String? get authHeader {
    if (_token == null) return null;
    return 'Bearer $_token';
  }
}

enum AuthenticationResult {
  success,
  authFailed,
  usernameTaken,
  profileSyncFailed,
}
