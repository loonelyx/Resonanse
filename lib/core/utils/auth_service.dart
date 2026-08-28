import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_auth_store.dart';
import 'resonanse_api_client.dart';
import 'secure_storage.dart';
import 'user_utils.dart';

/// Local-first password authentication with optional server synchronization.
/// Password material needed for a deferred server login is encrypted by the
/// Android Keystore-backed [SecureStorage], never stored in preferences.
class AuthService extends ChangeNotifier {
  AuthService._();

  static final AuthService instance = AuthService._();

  static const String _tokenKey = 'auth_token';
  static const String _userIdKey = 'auth_user_id';
  // Legacy unscoped key. New recovery credentials are stored per account.
  static const String _ownershipKey = 'auth_ownership_key';
  static const String currentPolicyVersion = '2026-08-03';

  String? _token;
  String? _userId;
  LocalAuthAccount? _localAccount;
  String? _rememberedUsername;
  String? _lastErrorMessage;
  String? _pendingRecoveryKey;
  bool _secureStorageAvailable = true;
  bool _serverConnected = false;
  bool _sessionActive = false;
  Future<bool>? _refreshFuture;
  Future<void>? _syncFuture;

  static const Duration _refreshWindow = Duration(days: 7);

  String? get token => _token;

  /// Server identity used by rooms and authenticated HTTP endpoints.
  String? get userId => _userId;

  /// Stable local namespace used by the library and offline cache.
  String? get accountId => _localAccount?.localId ?? _userId;
  String? get rememberedUsername => _rememberedUsername;
  String? get lastErrorMessage => _lastErrorMessage;
  bool get isAuthenticated =>
      _sessionActive && (_localAccount != null || hasRemoteSession);
  bool get hasRemoteSession => _token != null && _userId != null;
  bool get hasSavedSession => isAuthenticated;
  bool get isSecureStorageAvailable => _secureStorageAvailable;
  bool get isServerConnected => _serverConnected;
  LocalAccountSyncState? get syncState => _localAccount?.syncState;

  /// Human-readable reason the last server sync for this account failed, or
  /// null when the account is in sync. Surfaced in the profile UI: a failed
  /// server-side registration or password change is otherwise invisible.
  String? get syncError => _localAccount?.syncError;

  /// True when the account exists locally but the server does not know it yet,
  /// or knows it under different credentials.
  bool get hasUnsyncedAccount =>
      _localAccount != null &&
      _localAccount!.syncState != LocalAccountSyncState.synced;

  bool get hasLocalAccount => _localAccount != null;

  void updateServerConnection(bool connected) {
    _serverConnected = connected;
    if (connected && _sessionActive) unawaited(_flushPendingSync());
  }

  Future<void> synchronizePendingAccount() => _flushPendingSync();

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
    final LocalAuthAccount? activeAccount = await LocalAuthStore.active();
    _localAccount = activeAccount;
    _sessionActive = activeAccount != null;
    if (_localAccount == null && _rememberedUsername != null) {
      _localAccount = await LocalAuthStore.findByUsername(_rememberedUsername!);
    }
    try {
      _token = await _readAndMigrateSecret(prefs, _tokenKey);
      _userId = await _readAndMigrateSecret(prefs, _userIdKey);
      await _migrateLegacyOwnershipKey(prefs);
      _secureStorageAvailable = true;
    } on PlatformException catch (error) {
      _token = null;
      _userId = null;
      _markSecureStorageUnavailable(error);
    }

    // An interrupted migration can leave only one half of the session.
    if ((_token == null) != (_userId == null)) {
      await _clearSessionSecrets(prefs);
    }

    LocalAuthAccount? account = _localAccount;
    if (account == null && hasRemoteSession) {
      final String username = normalizeUsername(
        _rememberedUsername ?? await getUsername() ?? '',
      );
      if (username.isNotEmpty) {
        account =
            await LocalAuthStore.findByUsername(username) ??
            await LocalAuthStore.createLegacyRemoteAccount(
              localId: _userId!,
              username: username,
              nickname: await getNickname() ?? '',
              remoteUserId: _userId!,
              acceptedPolicyVersion: currentPolicyVersion,
            );
        await LocalAuthStore.setActive(account.localId);
        _localAccount = account;
        _sessionActive = true;
      }
    }

    account = _localAccount;
    if (account != null) {
      if (hasRemoteSession &&
          (account.remoteUserId == null || account.remoteUserId != _userId)) {
        await _clearSessionSecrets(prefs);
      } else if (hasRemoteSession) {
        _sessionActive = true;
        await LocalAuthStore.setActive(account.localId);
      }
      await _applyLocalProfile(account);
    }
    if (_sessionActive && _serverConnected) unawaited(_flushPendingSync());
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
    LocalAuthAccount? localAccount,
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

    LocalAuthAccount? account = localAccount ?? _localAccount;
    if (account != null) {
      account = await LocalAuthStore.findById(account.localId) ?? account;
      final String localUsername = account.username;
      account = account.copyWith(
        remoteUserId: userId,
        remoteUsername: username.isEmpty ? localUsername : username,
        syncState: LocalAccountSyncState.synced,
        syncError: null,
      );
      await LocalAuthStore.save(account);
      await LocalAuthStore.setActive(account.localId);
      _localAccount = account;
      _sessionActive = true;
      await _applyLocalProfile(account);
    } else {
      if (username.isNotEmpty) {
        await setUsername(username);
        _rememberedUsername = username;
      }
      if (nickname.isNotEmpty) await setNickname(nickname);
    }

    _lastErrorMessage = null;
    notifyListeners();
    return true;
  }

  Future<void> _applyLocalProfile(LocalAuthAccount account) async {
    await setUsername(account.username);
    await setNickname(account.nickname);
    _rememberedUsername = account.username;
  }

  /// Restores the local session immediately and validates/synchronizes its
  /// optional server binding without making local access depend on the network.
  Future<AuthenticationResult> resumeSession() async {
    _lastErrorMessage = null;
    if (_localAccount != null && _sessionActive) {
      await _applyLocalProfile(_localAccount!);
      if (_serverConnected) unawaited(_flushPendingSync());
      return AuthenticationResult.success;
    }
    if (hasRemoteSession) {
      await tryRefresh();
      if (!hasRemoteSession) return AuthenticationResult.noSession;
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
        return _localAccount != null
            ? AuthenticationResult.success
            : AuthenticationResult.noSession;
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

  Future<void> _activateLocalAccount(LocalAuthAccount account) async {
    if (hasRemoteSession && account.remoteUserId != _userId) {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await _clearSessionSecrets(prefs);
    }
    _localAccount = account;
    _sessionActive = true;
    await LocalAuthStore.setActive(account.localId);
    await _applyLocalProfile(account);
    _lastErrorMessage = null;
    notifyListeners();
  }

  String _generateLocalAccountId() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return 'local_${base64UrlEncode(bytes).replaceAll('=', '')}';
  }

  Future<void> _flushPendingSync() {
    final Future<void>? active = _syncFuture;
    if (active != null) return active;
    late final Future<void> operation;
    operation = _performPendingSync().whenComplete(() {
      if (identical(_syncFuture, operation)) _syncFuture = null;
    });
    _syncFuture = operation;
    return operation;
  }

  Future<void> _performPendingSync() async {
    if (!_serverConnected || !_sessionActive) return;
    LocalAuthAccount? account = _localAccount;
    if (account == null) return;

    if (hasRemoteSession && account.remoteUserId == _userId) {
      if (account.profileDirty &&
          account.syncState != LocalAccountSyncState.conflict) {
        await _syncProfile(account);
      }
      return;
    }

    final String? password = await LocalAuthStore.readPassword(account.localId);
    if (password == null || password.isEmpty) return;

    if (account.syncState == LocalAccountSyncState.conflict) return;

    if (account.remoteUserId != null) {
      final bool loggedIn = await _tryRemoteLogin(account, password);
      account = _localAccount;
      if (loggedIn && account?.profileDirty == true) {
        await _syncProfile(account!);
      }
      return;
    }

    String? ownershipKey = await recoveryKey(username: account.username);
    if (ownershipKey == null) {
      ownershipKey = _generateOwnershipKey();
      await _writeSecret(
        _ownershipKeyForUsername(account.username),
        ownershipKey,
      );
    }
    final String? inviteCode = await LocalAuthStore.readInviteCode(
      account.localId,
    );
    try {
      final response =
          await ResonanseApiClient.postJson('/auth/signup', <String, dynamic>{
            'username': account.username,
            'nickname': account.nickname,
            'password': password,
            'ownershipKey': ownershipKey,
            'policyAccepted': true,
            'acceptedPolicyVersion': account.acceptedPolicyVersion.isEmpty
                ? currentPolicyVersion
                : account.acceptedPolicyVersion,
            if (inviteCode?.isNotEmpty ?? false) 'inviteCode': inviteCode,
          }, skipAuth: true);
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode == 201) {
        if (await _acceptSession(
          data,
          ownershipKey: ownershipKey,
          accountUsername: account.username,
          localAccount: account,
        )) {
          await LocalAuthStore.clearInviteCode(account.localId);
          final LocalAuthAccount? latest = _localAccount;
          if (latest?.profileDirty == true) await _syncProfile(latest!);
        }
        return;
      }
      if (data?['code']?.toString() == 'username_taken') {
        if (await _tryRemoteLogin(account, password)) return;
        final LocalAuthAccount conflicted = account.copyWith(
          syncState: LocalAccountSyncState.conflict,
          syncError: 'Имя пользователя занято другим серверным аккаунтом',
        );
        await LocalAuthStore.save(conflicted);
        _localAccount = conflicted;
        notifyListeners();
        return;
      }
      if (response.statusCode >= 400 && response.statusCode < 500) {
        final LocalAuthAccount pending = account.copyWith(
          syncState: LocalAccountSyncState.pending,
          syncError: _responseMessage(data),
        );
        await LocalAuthStore.save(pending);
        _localAccount = pending;
        notifyListeners();
      }
    } catch (error) {
      debugPrint('[AuthService] Deferred account sync failed: $error');
    }
  }

  Future<bool> _tryRemoteLogin(
    LocalAuthAccount account,
    String password,
  ) async {
    try {
      final String remoteUsername =
          account.remoteUsername?.trim().isNotEmpty == true
          ? account.remoteUsername!
          : account.username;
      final String? localOwnershipKey = await recoveryKey(
        username: remoteUsername,
      );
      final response =
          await ResonanseApiClient.postJson('/auth/login', <String, dynamic>{
            'username': remoteUsername,
            'password': password,
            'ownershipKey': ?localOwnershipKey,
          }, skipAuth: true);
      if (response.statusCode != 200) return false;
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      return _acceptSession(
        data,
        ownershipKey: data?['ownershipKeyAccepted'] == true
            ? localOwnershipKey
            : null,
        accountUsername: remoteUsername,
        localAccount: account,
      );
    } catch (error) {
      debugPrint('[AuthService] Deferred account login failed: $error');
      return false;
    }
  }

  Future<bool> _syncProfile(LocalAuthAccount account) async {
    if (!hasRemoteSession) return false;
    try {
      final response = await ResonanseApiClient.postJson(
        '/profile',
        <String, dynamic>{
          'username': account.username,
          'nickname': account.nickname,
        },
        method: 'PUT',
      );
      final Map<String, dynamic>? data = _decodeResponse(response.body);
      if (response.statusCode == 200) {
        final String remoteUsername =
            data?['username']?.toString().trim() ?? account.username;
        final LocalAuthAccount latest =
            await LocalAuthStore.findById(account.localId) ?? account;
        final bool snapshotStillCurrent =
            latest.username == account.username &&
            latest.nickname == account.nickname;
        final LocalAuthAccount synced = latest.copyWith(
          profileDirty: !snapshotStillCurrent,
          remoteUsername: remoteUsername,
          syncError: null,
        );
        await LocalAuthStore.save(synced);
        _localAccount = synced;
        notifyListeners();
        return true;
      }
      if (response.statusCode == 409) {
        final LocalAuthAccount conflicted = account.copyWith(
          profileDirty: true,
          syncState: LocalAccountSyncState.conflict,
          syncError: 'Новое имя пользователя занято на сервере',
        );
        await LocalAuthStore.save(conflicted);
        _localAccount = conflicted;
        notifyListeners();
      }
    } catch (error) {
      debugPrint('[AuthService] Deferred profile sync failed: $error');
    }
    return false;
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
    if (!_validateAccountPassword(password)) {
      return AuthenticationResult.rejected;
    }
    final String username = normalizeUsername(rawUsername);
    final String nickname = rawNickname.trim();
    if (!isValidUsername(username) ||
        nickname.isEmpty ||
        nickname.length > 30) {
      _lastErrorMessage = 'Проверьте имя пользователя и никнейм';
      return AuthenticationResult.rejected;
    }
    final LocalAuthAccount? existing = await LocalAuthStore.findByUsername(
      username,
    );
    if (existing != null) {
      _lastErrorMessage = 'Это имя пользователя уже занято на устройстве';
      return AuthenticationResult.usernameTaken;
    }

    try {
      final LocalAuthAccount account = await LocalAuthStore.create(
        localId: _generateLocalAccountId(),
        username: username,
        nickname: nickname,
        password: password,
        acceptedPolicyVersion: currentPolicyVersion,
      );
      await LocalAuthStore.writeInviteCode(account.localId, inviteCode);
      await _activateLocalAccount(account);
      if (_serverConnected) unawaited(_flushPendingSync());
      return AuthenticationResult.success;
    } on PlatformException catch (error) {
      _markSecureStorageUnavailable(error);
      return AuthenticationResult.unavailable;
    } on StateError catch (error) {
      if (error.message == 'local_username_taken') {
        _lastErrorMessage = 'Это имя пользователя уже занято на устройстве';
        return AuthenticationResult.usernameTaken;
      }
      rethrow;
    }
  }

  Future<AuthenticationResult> login(
    String rawUsername,
    String password,
  ) async {
    final String username = normalizeUsername(rawUsername);
    if (!isValidUsername(username) || password.isEmpty) {
      _lastErrorMessage = 'Проверьте имя пользователя и пароль';
      return AuthenticationResult.invalidCredentials;
    }
    final LocalAuthAccount? account = await LocalAuthStore.findByUsername(
      username,
    );
    if (account?.hasPasswordVerifier == true) {
      if (!await LocalAuthStore.verifyPassword(account!, password)) {
        if (!_serverConnected || account.remoteUserId == null) {
          _lastErrorMessage = 'Неверное имя пользователя или пароль';
          return AuthenticationResult.invalidCredentials;
        }
      } else {
        try {
          await LocalAuthStore.writePassword(account.localId, password);
          await _activateLocalAccount(account);
          if (_serverConnected) unawaited(_flushPendingSync());
          return AuthenticationResult.success;
        } on PlatformException catch (error) {
          _markSecureStorageUnavailable(error);
          return AuthenticationResult.unavailable;
        }
      }
    } else if (account != null && !_serverConnected) {
      _lastErrorMessage = 'Для первого входа в этот аккаунт нужен сервер';
      return AuthenticationResult.unavailable;
    } else if (!_serverConnected) {
      _lastErrorMessage = 'Этот аккаунт ещё не сохранён на устройстве';
      return AuthenticationResult.unavailable;
    }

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

      final String remoteUserId = data?['userId']?.toString() ?? '';
      final String remoteNickname = data?['nickname']?.toString().trim() ?? '';
      if (remoteUserId.isEmpty) {
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      LocalAuthAccount imported;
      if (account == null) {
        imported = await LocalAuthStore.create(
          localId: remoteUserId,
          username: username,
          nickname: remoteNickname,
          password: password,
          acceptedPolicyVersion: currentPolicyVersion,
          syncState: LocalAccountSyncState.synced,
          remoteUserId: remoteUserId,
          remoteUsername: username,
        );
      } else {
        imported = await LocalAuthStore.updatePassword(account, password);
        imported = imported.copyWith(
          nickname: remoteNickname.isEmpty ? account.nickname : remoteNickname,
          remoteUserId: remoteUserId,
          remoteUsername: username,
          syncState: LocalAccountSyncState.synced,
          syncError: null,
        );
        await LocalAuthStore.save(imported);
      }

      final bool ownershipAccepted = data?['ownershipKeyAccepted'] == true;
      if (!await _acceptSession(
        data,
        ownershipKey: ownershipAccepted ? localOwnershipKey : null,
        accountUsername: username,
        localAccount: imported,
      )) {
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      return AuthenticationResult.success;
    } on PlatformException catch (error) {
      _markSecureStorageUnavailable(error);
      return AuthenticationResult.unavailable;
    } catch (error) {
      debugPrint('[AuthService] Login failed: $error');
      if (account != null) {
        _lastErrorMessage = 'Неверное имя пользователя или пароль';
        return AuthenticationResult.invalidCredentials;
      }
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
    if (!isValidUsername(username)) {
      _lastErrorMessage = 'Некорректное имя пользователя';
      return AuthenticationResult.rejected;
    }
    if (!_validateAccountPassword(newPassword)) {
      return AuthenticationResult.rejected;
    }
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
      LocalAuthAccount? account = await LocalAuthStore.findByUsername(username);
      if (account == null) {
        final String remoteUserId = data?['userId']?.toString() ?? '';
        if (remoteUserId.isEmpty) {
          _lastErrorMessage = 'Сервер вернул некорректную сессию';
          return AuthenticationResult.rejected;
        }
        account = await LocalAuthStore.create(
          localId: remoteUserId,
          username: username,
          nickname: data?['nickname']?.toString().trim() ?? '',
          password: newPassword,
          acceptedPolicyVersion: currentPolicyVersion,
          syncState: LocalAccountSyncState.synced,
          remoteUserId: remoteUserId,
          remoteUsername: username,
        );
      } else {
        account = await LocalAuthStore.updatePassword(account, newPassword);
      }
      if (!await _acceptSession(
        data,
        ownershipKey: recoveryKey,
        accountUsername: username,
        localAccount: account,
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
    if (!_validateAccountPassword(password)) {
      return AuthenticationResult.rejected;
    }
    final LocalAuthAccount? localAccount = _localAccount;
    if (!isAuthenticated || localAccount == null) {
      return AuthenticationResult.noSession;
    }
    if (currentPassword != null &&
        !await LocalAuthStore.verifyPassword(localAccount, currentPassword)) {
      _lastErrorMessage = 'Неверный текущий пароль';
      return AuthenticationResult.invalidCredentials;
    }
    // Captured before the local mutation so a failed server update can be
    // rolled back instead of leaving the two passwords permanently apart.
    final String? previousPassword =
        currentPassword ??
        await LocalAuthStore.readPassword(localAccount.localId);
    final LocalAuthAccount updated = await LocalAuthStore.updatePassword(
      localAccount,
      password,
    );
    _localAccount = updated;
    if (!hasRemoteSession || !_serverConnected) {
      _lastErrorMessage = null;
      return AuthenticationResult.success;
    }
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
        // The local password must not silently diverge from the server's: roll
        // back to the previous verifier so the next login still works against
        // both, and surface the failure instead of reporting success.
        await _rollbackLocalPassword(localAccount, previousPassword);
        return _responseResult(response.statusCode, data);
      }
      if (!await _acceptSession(data)) {
        await _rollbackLocalPassword(localAccount, previousPassword);
        _lastErrorMessage = 'Сервер вернул некорректную сессию';
        return AuthenticationResult.rejected;
      }
      return AuthenticationResult.success;
    } catch (error) {
      debugPrint('[AuthService] Password setup failed: $error');
      await _rollbackLocalPassword(localAccount, previousPassword);
      _lastErrorMessage = 'Не удалось подключиться к серверу';
      return AuthenticationResult.unavailable;
    }
  }

  /// Restores the pre-change local password material after a failed server
  /// update. When the old plaintext is unavailable the account is marked
  /// `conflict` instead: the two sides genuinely disagree and the user must be
  /// told, which is better than a silent permanent divergence.
  Future<void> _rollbackLocalPassword(
    LocalAuthAccount previousAccount,
    String? previousPassword,
  ) async {
    try {
      if (previousPassword != null && previousPassword.isNotEmpty) {
        _localAccount = await LocalAuthStore.restorePassword(
          previousAccount,
          previousPassword,
        );
        return;
      }
      final LocalAuthAccount conflicted = previousAccount.copyWith(
        syncState: LocalAccountSyncState.conflict,
        syncError: 'Пароль не сохранён на сервере',
      );
      await LocalAuthStore.save(conflicted);
      _localAccount = conflicted;
    } catch (error) {
      debugPrint('[AuthService] Password rollback failed: $error');
    }
  }

  /// Updates the local profile immediately. A connected server receives the
  /// same snapshot in the background; local edits remain intact on conflict.
  Future<ProfileSaveResult> updateProfile(
    String rawUsername,
    String rawNickname,
  ) async {
    final LocalAuthAccount? account = _localAccount;
    if (account == null) return ProfileSaveResult.unavailable;
    final String username = normalizeUsername(rawUsername);
    final String nickname = rawNickname.trim();
    if (!isValidUsername(username) || nickname.length > 30) {
      _lastErrorMessage = 'Проверьте имя пользователя и никнейм';
      return ProfileSaveResult.rejected;
    }
    final LocalAuthAccount? collision = await LocalAuthStore.findByUsername(
      username,
    );
    if (collision != null && collision.localId != account.localId) {
      _lastErrorMessage = 'Это имя пользователя уже занято на устройстве';
      return ProfileSaveResult.usernameTaken;
    }
    final LocalAuthAccount updated = account.copyWith(
      username: username,
      nickname: nickname,
      profileDirty: true,
      syncState: LocalAccountSyncState.pending,
      syncError: null,
    );
    if (username != account.username) {
      final String? existingRecoveryKey = await recoveryKey(
        username: account.username,
      );
      if (existingRecoveryKey != null) {
        await _writeSecret(
          _ownershipKeyForUsername(username),
          existingRecoveryKey,
        );
        await _deleteSecret(_ownershipKeyForUsername(account.username));
      }
    }
    await LocalAuthStore.save(updated);
    _localAccount = updated;
    await _applyLocalProfile(updated);
    notifyListeners();
    if (_serverConnected && hasRemoteSession) {
      await _flushPendingSync();
    }
    return ProfileSaveResult.success;
  }

  Future<String?> rotateRecoveryKey(
    String currentPassword, {
    String? username,
  }) async {
    if (currentPassword.isEmpty) {
      _lastErrorMessage = 'Введите текущий пароль';
      return null;
    }
    final LocalAuthAccount? localAccount = _localAccount;
    if (!hasRemoteSession) {
      if (localAccount == null ||
          !await LocalAuthStore.verifyPassword(localAccount, currentPassword)) {
        _lastErrorMessage = 'Неверный текущий пароль';
        return null;
      }
      final String recoveryKey = _generateOwnershipKey();
      await _writeSecret(
        _ownershipKeyForUsername(localAccount.username),
        recoveryKey,
      );
      _pendingRecoveryKey = recoveryKey;
      _lastErrorMessage = null;
      return recoveryKey;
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

  bool _validateAccountPassword(String password) {
    if (password.length < 8) {
      _lastErrorMessage = 'Пароль должен содержать минимум 8 символов';
      return false;
    }
    if (password.length > 128) {
      _lastErrorMessage = 'Пароль слишком длинный (максимум 128 символов)';
      return false;
    }
    return true;
  }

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
        if (_localAccount != null) {
          _sessionActive = true;
          if (_serverConnected) unawaited(_flushPendingSync());
          return false;
        }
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
    _sessionActive = false;
    await LocalAuthStore.setActive(null);
    if (forgetAccount) {
      final LocalAuthAccount? account = _localAccount;
      if (account != null) {
        await LocalAuthStore.delete(account.localId);
      }
      final String? username = await _resolveAccountUsername();
      if (username != null) {
        await _deleteSecret(_ownershipKeyForUsername(username));
      }
      await _deleteSecret(_ownershipKey);
      _rememberedUsername = null;
      _localAccount = null;
      await clearUserData();
    }
    notifyListeners();
  }

  Future<void> logout() async {
    try {
      if (_token != null && _serverConnected) {
        await ResonanseApiClient.postJson('/auth/logout', <String, dynamic>{});
      }
    } catch (error) {
      debugPrint('[AuthService] Server logout failed: $error');
    } finally {
      _pendingRecoveryKey = null;
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await _clearSessionSecrets(prefs);
      _sessionActive = false;
      await LocalAuthStore.setActive(null);
      if (_localAccount != null) await _applyLocalProfile(_localAccount!);
      notifyListeners();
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
    final LocalAuthAccount? account = _localAccount;
    if (account == null || password.isEmpty) return false;
    if (!await LocalAuthStore.verifyPassword(account, password)) {
      _lastErrorMessage = 'Неверный пароль от аккаунта';
      return false;
    }
    if (!hasRemoteSession || !_serverConnected) {
      await clear(forgetAccount: true);
      return true;
    }
    try {
      final response =
          await ResonanseApiClient.postJson('/account', <String, dynamic>{
            'password': password,
            if (await recoveryKey() case final String key) 'ownershipKey': key,
          }, method: 'DELETE');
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

  String? get authHeader =>
      hasRemoteSession && _sessionActive ? 'Bearer $_token' : null;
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
