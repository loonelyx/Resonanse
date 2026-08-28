import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_storage.dart';

enum LocalAccountSyncState { pending, synced, conflict }

class LocalAuthAccount {
  const LocalAuthAccount({
    required this.localId,
    required this.username,
    required this.nickname,
    required this.passwordSalt,
    required this.passwordVerifier,
    required this.passwordIterations,
    required this.createdAt,
    required this.syncState,
    required this.profileDirty,
    required this.acceptedPolicyVersion,
    this.remoteUserId,
    this.remoteUsername,
    this.syncError,
  });

  final String localId;
  final String username;
  final String nickname;
  final String passwordSalt;
  final String passwordVerifier;
  final int passwordIterations;
  final String createdAt;
  final LocalAccountSyncState syncState;
  final bool profileDirty;
  final String acceptedPolicyVersion;
  final String? remoteUserId;
  final String? remoteUsername;
  final String? syncError;

  bool get hasPasswordVerifier =>
      passwordSalt.isNotEmpty &&
      passwordVerifier.isNotEmpty &&
      passwordIterations > 0;

  LocalAuthAccount copyWith({
    String? username,
    String? nickname,
    String? passwordSalt,
    String? passwordVerifier,
    int? passwordIterations,
    LocalAccountSyncState? syncState,
    bool? profileDirty,
    String? acceptedPolicyVersion,
    Object? remoteUserId = _unchanged,
    Object? remoteUsername = _unchanged,
    Object? syncError = _unchanged,
  }) => LocalAuthAccount(
    localId: localId,
    username: username ?? this.username,
    nickname: nickname ?? this.nickname,
    passwordSalt: passwordSalt ?? this.passwordSalt,
    passwordVerifier: passwordVerifier ?? this.passwordVerifier,
    passwordIterations: passwordIterations ?? this.passwordIterations,
    createdAt: createdAt,
    syncState: syncState ?? this.syncState,
    profileDirty: profileDirty ?? this.profileDirty,
    acceptedPolicyVersion: acceptedPolicyVersion ?? this.acceptedPolicyVersion,
    remoteUserId: identical(remoteUserId, _unchanged)
        ? this.remoteUserId
        : remoteUserId as String?,
    remoteUsername: identical(remoteUsername, _unchanged)
        ? this.remoteUsername
        : remoteUsername as String?,
    syncError: identical(syncError, _unchanged)
        ? this.syncError
        : syncError as String?,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'localId': localId,
    'username': username,
    'nickname': nickname,
    'passwordSalt': passwordSalt,
    'passwordVerifier': passwordVerifier,
    'passwordIterations': passwordIterations,
    'createdAt': createdAt,
    'syncState': syncState.name,
    'profileDirty': profileDirty,
    'acceptedPolicyVersion': acceptedPolicyVersion,
    'remoteUserId': remoteUserId,
    'remoteUsername': remoteUsername,
    'syncError': syncError,
  };

  static LocalAuthAccount? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final String localId = value['localId']?.toString().trim() ?? '';
    final String username = value['username']?.toString().trim() ?? '';
    if (localId.isEmpty || username.isEmpty) return null;
    return LocalAuthAccount(
      localId: localId,
      username: username,
      nickname: value['nickname']?.toString() ?? '',
      passwordSalt: value['passwordSalt']?.toString() ?? '',
      passwordVerifier: value['passwordVerifier']?.toString() ?? '',
      passwordIterations: (value['passwordIterations'] as num?)?.round() ?? 0,
      createdAt:
          value['createdAt']?.toString() ?? DateTime.now().toIso8601String(),
      syncState: LocalAccountSyncState.values.firstWhere(
        (LocalAccountSyncState state) =>
            state.name == value['syncState']?.toString(),
        orElse: () => LocalAccountSyncState.pending,
      ),
      profileDirty: value['profileDirty'] == true,
      acceptedPolicyVersion: value['acceptedPolicyVersion']?.toString() ?? '',
      remoteUserId: _optionalString(value['remoteUserId']),
      remoteUsername: _optionalString(value['remoteUsername']),
      syncError: _optionalString(value['syncError']),
    );
  }
}

const Object _unchanged = Object();

String? _optionalString(Object? value) {
  final String text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

class LocalAuthStore {
  LocalAuthStore._();

  static const String _accountsKey = 'auth_local_accounts_v1';
  static const String _activeAccountKey = 'auth_active_local_account_v1';
  static const int _passwordIterations = 48000;
  static Future<void> _mutationQueue = Future<void>.value();

  static String _passwordKey(String localId) => 'auth_local_password/$localId';
  static String _inviteKey(String localId) => 'auth_local_invite/$localId';

  static Future<List<LocalAuthAccount>> all() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(_accountsKey) ?? '';
    if (raw.isEmpty) return <LocalAuthAccount>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) return <LocalAuthAccount>[];
      return decoded
          .map(LocalAuthAccount.fromJson)
          .whereType<LocalAuthAccount>()
          .toList(growable: false);
    } on FormatException {
      return <LocalAuthAccount>[];
    }
  }

  static Future<LocalAuthAccount?> active() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String activeId = prefs.getString(_activeAccountKey) ?? '';
    if (activeId.isEmpty) return null;
    return findById(activeId);
  }

  static Future<LocalAuthAccount?> findById(String localId) async {
    final String cleaned = localId.trim();
    if (cleaned.isEmpty) return null;
    for (final LocalAuthAccount account in await all()) {
      if (account.localId == cleaned) return account;
    }
    return null;
  }

  static Future<LocalAuthAccount?> findByUsername(String username) async {
    final String cleaned = username.trim().toLowerCase();
    if (cleaned.isEmpty) return null;
    for (final LocalAuthAccount account in await all()) {
      if (account.username.toLowerCase() == cleaned) return account;
    }
    return null;
  }

  static Future<LocalAuthAccount> create({
    required String localId,
    required String username,
    required String nickname,
    required String password,
    required String acceptedPolicyVersion,
    LocalAccountSyncState syncState = LocalAccountSyncState.pending,
    String? remoteUserId,
    String? remoteUsername,
  }) => _mutate(() async {
    if (await findByUsername(username) != null) {
      throw StateError('local_username_taken');
    }
    final String salt = _randomSalt();
    final String verifier = await _passwordVerifier(
      password,
      salt,
      _passwordIterations,
    );
    final LocalAuthAccount account = LocalAuthAccount(
      localId: localId,
      username: username,
      nickname: nickname,
      passwordSalt: salt,
      passwordVerifier: verifier,
      passwordIterations: _passwordIterations,
      createdAt: DateTime.now().toUtc().toIso8601String(),
      syncState: syncState,
      profileDirty: false,
      acceptedPolicyVersion: acceptedPolicyVersion,
      remoteUserId: remoteUserId,
      remoteUsername: remoteUsername,
    );
    await SecureStorage.write(_passwordKey(localId), password);
    await _saveUnlocked(account);
    return account;
  });

  static Future<LocalAuthAccount> createLegacyRemoteAccount({
    required String localId,
    required String username,
    required String nickname,
    required String remoteUserId,
    required String acceptedPolicyVersion,
  }) => _mutate(() async {
    final LocalAuthAccount account = LocalAuthAccount(
      localId: localId,
      username: username,
      nickname: nickname,
      passwordSalt: '',
      passwordVerifier: '',
      passwordIterations: 0,
      createdAt: DateTime.now().toUtc().toIso8601String(),
      syncState: LocalAccountSyncState.synced,
      profileDirty: false,
      acceptedPolicyVersion: acceptedPolicyVersion,
      remoteUserId: remoteUserId,
      remoteUsername: username,
    );
    await _saveUnlocked(account);
    return account;
  });

  static Future<void> save(LocalAuthAccount account) =>
      _mutate(() => _saveUnlocked(account));

  static Future<void> _saveUnlocked(LocalAuthAccount account) async {
    final List<LocalAuthAccount> accounts = (await all()).toList();
    final LocalAuthAccount? collision = accounts
        .cast<LocalAuthAccount?>()
        .firstWhere(
          (LocalAuthAccount? candidate) =>
              candidate != null &&
              candidate.localId != account.localId &&
              candidate.username.toLowerCase() ==
                  account.username.toLowerCase(),
          orElse: () => null,
        );
    if (collision != null) throw StateError('local_username_taken');
    final int index = accounts.indexWhere(
      (LocalAuthAccount candidate) => candidate.localId == account.localId,
    );
    if (index < 0) {
      accounts.add(account);
    } else {
      accounts[index] = account;
    }
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _accountsKey,
      jsonEncode(
        accounts.map((LocalAuthAccount value) => value.toJson()).toList(),
      ),
    );
  }

  static Future<void> setActive(String? localId) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String cleaned = localId?.trim() ?? '';
    if (cleaned.isEmpty) {
      await prefs.remove(_activeAccountKey);
    } else {
      await prefs.setString(_activeAccountKey, cleaned);
    }
  }

  static Future<bool> verifyPassword(
    LocalAuthAccount account,
    String password,
  ) async {
    if (!account.hasPasswordVerifier) return false;
    final String actual = await _passwordVerifier(
      password,
      account.passwordSalt,
      account.passwordIterations,
    );
    return _constantTimeEquals(actual, account.passwordVerifier);
  }

  static Future<LocalAuthAccount> updatePassword(
    LocalAuthAccount account,
    String password,
  ) => _mutate(() async {
    final String salt = _randomSalt();
    final String verifier = await _passwordVerifier(
      password,
      salt,
      _passwordIterations,
    );
    await SecureStorage.write(_passwordKey(account.localId), password);
    final LocalAuthAccount updated = account.copyWith(
      passwordSalt: salt,
      passwordVerifier: verifier,
      passwordIterations: _passwordIterations,
    );
    await _saveUnlocked(updated);
    return updated;
  });

  static Future<String?> readPassword(String localId) =>
      SecureStorage.read(_passwordKey(localId));

  /// Re-derives the previous verifier after a failed remote password change.
  /// Deliberately separate from [updatePassword]: this path must restore the
  /// exact prior material, including the stored plaintext, so the local and
  /// server passwords cannot drift apart.
  static Future<LocalAuthAccount> restorePassword(
    LocalAuthAccount account,
    String password,
  ) => _mutate(() async {
    final String salt = _randomSalt();
    final String verifier = await _passwordVerifier(
      password,
      salt,
      _passwordIterations,
    );
    await SecureStorage.write(_passwordKey(account.localId), password);
    final LocalAuthAccount restored = account.copyWith(
      passwordSalt: salt,
      passwordVerifier: verifier,
      passwordIterations: _passwordIterations,
    );
    await _saveUnlocked(restored);
    return restored;
  });

  static Future<void> writePassword(String localId, String password) =>
      SecureStorage.write(_passwordKey(localId), password);

  static Future<void> writeInviteCode(
    String localId,
    String? inviteCode,
  ) async {
    final String cleaned = inviteCode?.trim() ?? '';
    if (cleaned.isEmpty) {
      await _safeDeleteSecret(_inviteKey(localId));
    } else {
      await SecureStorage.write(_inviteKey(localId), cleaned);
    }
  }

  static Future<String?> readInviteCode(String localId) =>
      SecureStorage.read(_inviteKey(localId));

  static Future<void> clearInviteCode(String localId) =>
      _safeDeleteSecret(_inviteKey(localId));

  static Future<void> delete(String localId) => _mutate(() async {
    final List<LocalAuthAccount> accounts = (await all())
        .where((LocalAuthAccount account) => account.localId != localId)
        .toList();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _accountsKey,
      jsonEncode(
        accounts.map((LocalAuthAccount value) => value.toJson()).toList(),
      ),
    );
    if (prefs.getString(_activeAccountKey) == localId) {
      await prefs.remove(_activeAccountKey);
    }
    await _safeDeleteSecret(_passwordKey(localId));
    await _safeDeleteSecret(_inviteKey(localId));
  });

  static Future<T> _mutate<T>(Future<T> Function() operation) async {
    final Future<void> previous = _mutationQueue;
    final Completer<void> done = Completer<void>();
    _mutationQueue = done.future;
    await previous;
    try {
      return await operation();
    } finally {
      done.complete();
    }
  }

  static Future<void> _safeDeleteSecret(String key) async {
    try {
      await SecureStorage.delete(key);
    } catch (_) {
      // Account metadata remains removable even if a platform keystore entry
      // is already unavailable or was cleared by the OS.
    }
  }

  static String _randomSalt() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }
}

Future<String> _passwordVerifier(
  String password,
  String salt,
  int iterations,
) => compute(_derivePasswordVerifier, <String, Object>{
  'password': password,
  'salt': salt,
  'iterations': iterations,
});

String _derivePasswordVerifier(Map<String, Object> input) {
  final List<int> password = utf8.encode(input['password']! as String);
  final List<int> salt = base64Url.decode(
    (input['salt']! as String).padRight(
      (input['salt']! as String).length +
          ((4 - (input['salt']! as String).length % 4) % 4),
      '=',
    ),
  );
  final int iterations = input['iterations']! as int;
  final Hmac hmac = Hmac(sha256, password);
  List<int> current = hmac.convert(<int>[...salt, 0, 0, 0, 1]).bytes;
  final List<int> result = List<int>.from(current);
  for (int round = 1; round < iterations; round += 1) {
    current = hmac.convert(current).bytes;
    for (int index = 0; index < result.length; index += 1) {
      result[index] ^= current[index];
    }
  }
  return base64UrlEncode(result).replaceAll('=', '');
}

bool _constantTimeEquals(String left, String right) {
  final List<int> a = utf8.encode(left);
  final List<int> b = utf8.encode(right);
  int difference = a.length ^ b.length;
  final int length = max(a.length, b.length);
  for (int index = 0; index < length; index += 1) {
    final int av = index < a.length ? a[index] : 0;
    final int bv = index < b.length ? b[index] : 0;
    difference |= av ^ bv;
  }
  return difference == 0;
}
