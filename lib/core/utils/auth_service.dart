import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'resonanse_api_client.dart';
import 'secure_storage.dart';
import 'user_utils.dart';

/// Password-based authentication with a recovery key kept in Android Keystore.
///
/// Passwords are only sent to the server for the current operation and are
/// never persisted by the application.
class AuthService {
  AuthService._();

  static final AuthService instance = AuthService._();

  static const String _tokenKey = 'auth_token';
  static const String _userIdKey = 'auth_user_id';
  // Legacy unscoped key. New recovery credentials are stored per account.
  static const String _ownershipKey = 'auth_ownership_key';
  static const String currentPolicyVersion = '2026-08-03';

  String? _token;
  String? _userId;
  String? _rememberedUsername;
  String? _lastErrorMessage;
  String? _pendingRecoveryKey;
  bool _secureStorageAvailable = true;
  Future<bool>? _refreshFuture;

  static const Duration _refreshWindow = Duration(days: 7);

  String? get token => _token;
  String? get userId => _userId;
  String? get rememberedUsername => _rememberedUsername;
  String? get lastErrorMessage => _lastErrorMessage;
  bool get isAuthenticated => _token != null && _userId != null;
  bool get hasSavedSession => isAuthenticated;
  bool get isSecureStorageAvailable => _secureStorageAvailable;

  String? takePendingRecoveryKey() {
    final String? key = _pendingRecoveryKey;
    _pendingRecoveryKey = null;
    return key;
  }

  /// Loads local state only. Network validation is performed by
  /// [resumeSession], after the backend status check has completed.
  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    // Legacy UserUtils builds duplicated this correlation identifier outside
    // Android Keystore. It was never read for authentication and is removed
    // unconditionally during migration.
    await prefs.remove('userId');
    _lastErrorMessage = null;
    _rememberedUsername = await getUsername();
    try {
      _token = await _readAndMigrateSecret(prefs, _tokenKey);
      _userId = await _readAndMigrateSecret(prefs, _userIdKey);
      await _migrateLegacyOwnershipKey(prefs);
      _secureStorageAvailable = true;
    } on PlatformException catch (error) {
      _token = null;
      _userId = null;
      _markSecureStorageUnavailable(error);
      return;
    }

    // An interrupted migration can leave only one half of the session.
    if ((_token == null) != (_userId == null)) {
      await _clearSessionSecrets(prefs);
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
      _markSecureStorageUnavailable(error);
      rethrow;
    }
  }

  Future<void> _writeSecret(String key, String value) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    try {
      await SecureStorage.write(key, value);
      await prefs.remove(key);
      _secureStorageAvailable = true;
    } on PlatformException catch (error) {
      _markSecureStorageUnavailable(error);
      rethrow;
    }
  }

  Future<void> _deleteSecret(String key) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    try {
      await SecureStorage.delete(key);
    } on PlatformException catch (error) {
      _markSecureStorageUnavailable(error);
    }
    await prefs.remove(key);
  }

  Future<void> _clearSessionSecrets(SharedPreferences prefs) async {
    _token = null;
    _userId = null;
    try {
      await SecureStorage.delete(_tokenKey);
      await SecureStorage.delete(_userIdKey);
    } on PlatformException catch (error) {
      _markSecureStorageUnavailable(error);
    }
    await prefs.remove(_tokenKey);
    await prefs.remove(_userIdKey);
    await prefs.remove('userId');
  }

  void _markSecureStorageUnavailable(PlatformException error) {
    _secureStorageAvailable = false;
    _lastErrorMessage =
        'Защищённое хранилище устройства недоступно. '
        'Перезапустите приложение или проверьте системную защиту устройства.';
    debugPrint('[AuthService] Secure storage unavailable: ${error.code}');
  }

  String _ownershipKeyForUsername(String username) =>
      '$_ownershipKey/${normalizeUsername(username)}';

  Future<String?> _resolveAccountUsername([String? rawUsername]) async {
    final String normalized = normalizeUsername(
      rawUsername ?? _rememberedUsername ?? await getUsername() ?? '',
    );
    return normalized.isEmpty ? null : normalized;
  }

  Future<void> _migrateLegacyOwnershipKey(SharedPreferences prefs) async {
    final String? username = await _resolveAccountUsername();
    if (username == null) return;

    final String scopedKey = _ownershipKeyForUsername(username);
    final String? existing = await _readAndMigrateSecret(prefs, scopedKey);
    if (existing != null) return;

    final String? legacy = await _readAndMigrateSecret(prefs, _ownershipKey);
    if (legacy == null) return;

    await _writeSecret(scopedKey, legacy);
    await _deleteSecret(_ownershipKey);
  }

  Map<String, dynamic>? _decodeResponse(String body) {
    try {
      final Object? decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  String? _responseMessage(Map<String, dynamic>? data) {
    final String message = data?['error']?.toString().trim() ?? '';
    return message.isEmpty ? null : message;
  }

  AuthenticationResult _responseResult(
    int statusCode,
    Map<String, dynamic>? data,
  ) {
    _lastErrorMessage = _responseMessage(data);
    switch (data?['code']) {
      case 'username_taken':
        return AuthenticationResult.usernameTaken;
      case 'invalid_credentials':
        return AuthenticationResult.invalidCredentials;
      case 'invalid_recovery':
        return AuthenticationResult.invalidRecovery;
    }
    if (statusCode >= 400 && statusCode < 500) {
      return AuthenticationResult.rejected;
    }
    return AuthenticationResult.unavailable;
  }

  Future<bool> _acceptSession(
    Map<String, dynamic>? data, {
    String? ownershipKey,
    String? accountUsername,
  }) async {
    final String token = data?['token']?.toString() ?? '';
    final String userId = data?['userId']?.toString() ?? '';
    if (token.isEmpty || userId.isEmpty) return false;

    final String username = data?['username']?.toString().trim() ?? '';
    final String nickname = data?['nickname']?.toString().trim() ?? '';
    if (ownershipKey != null) {
      final String? recoveryUsername = await _resolveAccountUsername(
        accountUsername ?? username,
      );
      if (recoveryUsername == null) return false;
      await _writeSecret(
        _ownershipKeyForUsername(recoveryUsername),
        ownershipKey,
      );
    }

    await _writeSecret(_tokenKey, token);
    await _writeSecret(_userIdKey, userId);
    _token = token;
    _userId = userId;

    if (username.isNotEmpty) {
      await setUsername(username);
      _rememberedUsername = username;
    }
    if (nickname.isNotEmpty) await setNickname(nickname);

    _lastErrorMessage = null;
    return true;
  }

  /// Validates a saved password-account session.
  Future<AuthenticationResult> resumeSession() async {
    if (!_secureStorageAvailable) {
      return AuthenticationResult.unavailable;
    }
    _lastErrorMessage = null;
    if (isAuthenticated) {
      await tryRefresh();
      if (!isAuthenticated) return AuthenticationResult.noSession;
      return _validateStoredSession();
    }
    return AuthenticationResult.noSession;
  }

  Future<AuthenticationResult> _validateStoredSession() async {
    try {
      final response = await ResonanseApiClient.get('/profile');
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode == 401) {
        _lastErrorMessage =
            'Сессия больше недействительна. Войдите или создайте аккаунт заново.';
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        await _clearSessionSecrets(prefs);
        return AuthenticationResult.noSession;
      }
      if (response.statusCode != 200) {
        return _responseResult(response.statusCode, data);
      }

      final String responseUserId = data?['userId']?.toString() ?? '';
      if (responseUserId.isEmpty || responseUserId != _userId) {
        _lastErrorMessage = 'Сервер вернул некорректный профиль';
        return AuthenticationResult.rejected;
      }
      final String username = data?['username']?.toString().trim() ?? '';
      final String nickname = data?['nickname']?.toString().trim() ?? '';
      if (username.isNotEmpty) {
        await setUsername(username);
        _rememberedUsername = username;
      }
      if (nickname.isNotEmpty) await setNickname(nickname);
      return AuthenticationResult.success;
    } catch (error) {
      debugPrint('[AuthService] Session validation failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return AuthenticationResult.unavailable;
    }
  }

  Future<AuthenticationResult> signUp(
    String rawUsername,
    String rawNickname,
    String password, {
    required bool policyAccepted,
    String? inviteCode,
  }) async {
    if (!policyAccepted) {
      _lastErrorMessage =
          'Примите политику конфиденциальности и условия использования';
      return AuthenticationResult.rejected;
    }
    final String username = normalizeUsername(rawUsername);
    final String nickname = rawNickname.trim();
    final String ownershipKey = _generateOwnershipKey();
    try {
      final response =
          await ResonanseApiClient.postJson('/auth/signup', <String, dynamic>{
            'username': username,
            'nickname': nickname,
            'password': password,
            'ownershipKey': ownershipKey,
            'policyAccepted': true,
            'acceptedPolicyVersion': currentPolicyVersion,
            if (inviteCode?.trim().isNotEmpty ?? false)
              'inviteCode': inviteCode!.trim(),
          }, skipAuth: true);
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode != 201) {
        return _responseResult(response.statusCode, data);
      }
      if (!await _acceptSession(
        data,
        ownershipKey: ownershipKey,
        accountUsername: username,
      )) {
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      return AuthenticationResult.success;
    } catch (error) {
      debugPrint('[AuthService] Sign-up failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return AuthenticationResult.unavailable;
    }
  }

  Future<AuthenticationResult> login(
    String rawUsername,
    String password,
  ) async {
    final String username = normalizeUsername(rawUsername);
    try {
      final String? localOwnershipKey = await recoveryKey(username: username);
      final response = await ResonanseApiClient.postJson(
        '/auth/login',
        <String, dynamic>{
          'username': username,
          'password': password,
          'ownershipKey': ?localOwnershipKey,
        },
        skipAuth: true,
      );
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode != 200) {
        return _responseResult(response.statusCode, data);
      }

      final bool ownershipAccepted = data?['ownershipKeyAccepted'] == true;
      if (!await _acceptSession(
        data,
        ownershipKey: ownershipAccepted ? localOwnershipKey : null,
        accountUsername: username,
      )) {
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      return AuthenticationResult.success;
    } catch (error) {
      debugPrint('[AuthService] Login failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return AuthenticationResult.unavailable;
    }
  }

  Future<AuthenticationResult> recover(
    String rawUsername,
    String rawRecoveryKey,
    String newPassword,
  ) async {
    final String username = normalizeUsername(rawUsername);
    final String ownershipKey = rawRecoveryKey.trim();
    if (!_isValidRecoveryKey(ownershipKey)) {
      _lastErrorMessage = 'Некорректный код восстановления';
      return AuthenticationResult.invalidRecovery;
    }
    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/recover',
        <String, dynamic>{
          'username': username,
          'ownershipKey': ownershipKey,
          'password': newPassword,
        },
        skipAuth: true,
      );
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode != 200) {
        return _responseResult(response.statusCode, data);
      }
      final String recoveryKey = data?['recoveryKey']?.toString() ?? '';
      if (!_isValidRecoveryKey(recoveryKey)) {
        _lastErrorMessage = 'Сервер не вернул новый код восстановления';
        return AuthenticationResult.rejected;
      }
      _pendingRecoveryKey = recoveryKey;
      if (!await _acceptSession(
        data,
        ownershipKey: recoveryKey,
        accountUsername: username,
      )) {
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      return AuthenticationResult.success;
    } on PlatformException {
      return AuthenticationResult.unavailable;
    } catch (error) {
      debugPrint('[AuthService] Recovery failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return AuthenticationResult.unavailable;
    }
  }

  Future<AuthenticationResult> setPassword(
    String password, {
    String? currentPassword,
  }) async {
    if (!isAuthenticated) return AuthenticationResult.noSession;
    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/password',
        <String, dynamic>{
          'password': password,
          'currentPassword': ?currentPassword,
        },
        method: 'PUT',
      );
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode != 200) {
        return _responseResult(response.statusCode, data);
      }
      if (!await _acceptSession(data)) {
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      return AuthenticationResult.success;
    } catch (error) {
      debugPrint('[AuthService] Password setup failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return AuthenticationResult.unavailable;
    }
  }

  Future<String?> rotateRecoveryKey(
    String currentPassword, {
    String? username,
  }) async {
    if (!isAuthenticated || currentPassword.isEmpty) {
      _lastErrorMessage = 'Введите текущий пароль';
      return null;
    }
    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/recovery-key',
        <String, dynamic>{'currentPassword': currentPassword},
        method: 'PUT',
      );
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode != 200) {
        _lastErrorMessage =
            _responseMessage(data) ?? 'Не удалось обновить код восстановления';
        return null;
      }

      final String recoveryKey = data?['recoveryKey']?.toString() ?? '';
      if (!_isValidRecoveryKey(recoveryKey)) {
        _lastErrorMessage = 'Сервер не вернул новый код восстановления';
        return null;
      }
      _pendingRecoveryKey = recoveryKey;
      final String? accountUsername = await _resolveAccountUsername(username);
      if (accountUsername == null) {
        _lastErrorMessage =
            'Новый код создан, но имя аккаунта локально недоступно';
        return recoveryKey;
      }
      try {
        await _writeSecret(
          _ownershipKeyForUsername(accountUsername),
          recoveryKey,
        );
      } on PlatformException {
        _lastErrorMessage =
            'Новый код создан, но защищённое хранилище недоступно. '
            'Скопируйте код сейчас.';
        return recoveryKey;
      }
      _lastErrorMessage = null;
      return recoveryKey;
    } catch (error) {
      debugPrint('[AuthService] Recovery key rotation failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return null;
    }
  }

  String _generateOwnershipKey() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  bool _isValidRecoveryKey(String key) =>
      RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(key);

  Future<String?> createWebSocketTicket() async {
    if (_token == null) return null;
    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/ws-ticket',
        <String, dynamic>{},
      );
      if (response.statusCode != 200) return null;
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      return data?['ticket'] as String?;
    } catch (error) {
      debugPrint('[AuthService] WebSocket ticket request failed: $error');
      return null;
    }
  }

  bool tokenNeedsRefresh(String token, {DateTime? now}) {
    try {
      final String padded = token.padRight(
        token.length + ((4 - token.length % 4) % 4),
        '=',
      );
      final String decoded = utf8.decode(base64Url.decode(padded));
      final List<String> parts = decoded.split('.');
      if (parts.length != 3) return true;
      final int? expiryMs = int.tryParse(parts[1]);
      if (expiryMs == null || expiryMs <= 0) return true;
      final DateTime current = now ?? DateTime.now();
      return DateTime.fromMillisecondsSinceEpoch(
            expiryMs,
          ).difference(current) <=
          _refreshWindow;
    } on FormatException {
      return true;
    }
  }

  Future<bool> tryRefresh({bool force = false}) {
    final String? token = _token;
    if (token == null) return Future<bool>.value(false);
    if (!force && !tokenNeedsRefresh(token)) {
      return Future<bool>.value(true);
    }

    final Future<bool>? activeRefresh = _refreshFuture;
    if (activeRefresh != null) return activeRefresh;

    late final Future<bool> operation;
    operation = _performRefresh().whenComplete(() {
      if (identical(_refreshFuture, operation)) _refreshFuture = null;
    });
    _refreshFuture = operation;
    return operation;
  }

  Future<bool> _performRefresh() async {
    if (_token == null) return false;
    try {
      final response = await ResonanseApiClient.postJson(
        '/auth/refresh',
        <String, dynamic>{},
      );
      if (response.statusCode == 401) {
        _lastErrorMessage = 'Сессия истекла. Войдите в аккаунт снова.';
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        await _clearSessionSecrets(prefs);
        return false;
      }
      if (response.statusCode != 200) return false;
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      final String newToken = data?['token']?.toString() ?? '';
      final String responseUserId = data?['userId']?.toString() ?? '';
      if (newToken.isEmpty ||
          (responseUserId.isNotEmpty && responseUserId != _userId)) {
        return false;
      }
      if (newToken != _token) {
        await _writeSecret(_tokenKey, newToken);
        _token = newToken;
      }
      return true;
    } catch (error) {
      debugPrint('[AuthService] Token refresh failed: $error');
      return false;
    }
  }

  /// Clears only session credentials unless [forgetAccount] is requested.
  Future<void> clear({bool forgetAccount = false}) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _pendingRecoveryKey = null;
    await _clearSessionSecrets(prefs);
    if (forgetAccount) {
      final String? username = await _resolveAccountUsername();
      if (username != null) {
        await _deleteSecret(_ownershipKeyForUsername(username));
      }
      await _deleteSecret(_ownershipKey);
      _rememberedUsername = null;
    }
  }

  Future<void> logout() async {
    try {
      if (_token != null) {
        await ResonanseApiClient.postJson('/auth/logout', <String, dynamic>{});
      }
    } catch (error) {
      debugPrint('[AuthService] Server logout failed: $error');
    } finally {
      _pendingRecoveryKey = null;
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await _clearSessionSecrets(prefs);
    }
  }

  Future<String?> recoveryKey({String? username}) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? accountUsername = await _resolveAccountUsername(username);
    if (accountUsername == null) return null;
    return _readAndMigrateSecret(
      prefs,
      _ownershipKeyForUsername(accountUsername),
    );
  }

  Future<bool> importRecoveryKey(String rawKey, {String? username}) async {
    final String key = rawKey.trim();
    if (!_isValidRecoveryKey(key)) return false;
    final String? accountUsername = await _resolveAccountUsername(username);
    if (accountUsername == null) return false;
    await _writeSecret(_ownershipKeyForUsername(accountUsername), key);
    return true;
  }

  Future<bool> deleteAccount(String password) async {
    if (_token == null || password.isEmpty) return false;
    try {
      final response = await ResonanseApiClient.postJson(
        '/account',
        <String, dynamic>{'password': password},
        method: 'DELETE',
      );
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode != 204) {
        _lastErrorMessage =
            _responseMessage(data) ?? 'Не удалось удалить аккаунт';
        return false;
      }
      await clear(forgetAccount: true);
      return true;
    } catch (error) {
      debugPrint('[AuthService] Account deletion failed: $error');
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return false;
    }
  }

  String? get authHeader => _token == null ? null : 'Bearer $_token';
}

enum AuthenticationResult {
  success,
  noSession,
  usernameTaken,
  invalidCredentials,
  invalidRecovery,
  rejected,
  unavailable,
}
