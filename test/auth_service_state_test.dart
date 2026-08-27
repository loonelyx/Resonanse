import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

import 'package:resonanse/core/utils/auth_service.dart';
import 'package:resonanse/core/utils/local_auth_store.dart';
import 'package:resonanse/core/utils/resonanse_api_client.dart';
import 'package:resonanse/core/utils/user_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    'com.resonanse.app/secure_storage',
  );
  final Map<String, String> secureValues = <String, String>{};

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    secureValues.clear();
    ResonanseApiClient.debugPostJsonHandler = null;
    AuthService.instance.updateServerConnection(false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          switch (call.method) {
            case 'read':
              return secureValues[call.arguments['key'] as String];
            case 'write':
              secureValues[call.arguments['key'] as String] =
                  call.arguments['value'] as String;
              return true;
            case 'delete':
              secureValues.remove(call.arguments['key'] as String);
              return true;
            default:
              return null;
          }
        });
    await AuthService.instance.clear(forgetAccount: true);
    await clearUserData();
  });

  tearDown(() {
    ResonanseApiClient.debugPostJsonHandler = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('clears a restored half-authenticated state', () async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('auth_user_id', 'user_123');
    await AuthService.instance.load();

    expect(AuthService.instance.isAuthenticated, isFalse);
    expect(AuthService.instance.token, isNull);
    expect(AuthService.instance.userId, isNull);
    expect(secureValues.containsKey('auth_user_id'), isFalse);
  });

  test('removes the legacy plaintext user id duplicate on load', () async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString('userId', 'legacy-plaintext-user');
    secureValues['auth_token'] = 'secure-token';
    secureValues['auth_user_id'] = 'secure-user';

    await AuthService.instance.load();

    expect(AuthService.instance.userId, 'secure-user');
    expect(prefs.getString('userId'), isNull);
    expect(secureValues['auth_user_id'], 'secure-user');
  });

  test(
    'never restores secrets from plaintext when secure storage fails',
    () async {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString('auth_token', 'plaintext-token');
      await prefs.setString('auth_user_id', 'plaintext-user');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            throw PlatformException(code: 'keystore_unavailable');
          });

      await AuthService.instance.load();

      expect(AuthService.instance.isAuthenticated, isFalse);
      expect(AuthService.instance.isSecureStorageAvailable, isFalse);
      expect(prefs.getString('auth_token'), 'plaintext-token');
      expect(prefs.getString('auth_user_id'), 'plaintext-user');
      expect(
        AuthService.instance.lastErrorMessage,
        contains('Защищённое хранилище'),
      );
    },
  );

  test('never writes a recovery key to plaintext fallback', () async {
    await setUsername('account_a');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          throw PlatformException(code: 'keystore_unavailable');
        });

    await expectLater(
      AuthService.instance.importRecoveryKey('a' * 43),
      throwsA(isA<PlatformException>()),
    );

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('auth_ownership_key/account_a'), isNull);
  });

  test('refresh scheduling follows the signed token expiry field', () {
    String tokenExpiringAt(DateTime expiry) {
      return base64UrlEncode(
        utf8.encode('user_123.${expiry.millisecondsSinceEpoch}.signature'),
      ).replaceAll('=', '');
    }

    final DateTime now = DateTime.utc(2026, 8, 2);
    expect(
      AuthService.instance.tokenNeedsRefresh(
        tokenExpiringAt(now.add(const Duration(days: 8))),
        now: now,
      ),
      isFalse,
    );
    expect(
      AuthService.instance.tokenNeedsRefresh(
        tokenExpiringAt(now.add(const Duration(days: 6))),
        now: now,
      ),
      isTrue,
    );
    expect(
      AuthService.instance.tokenNeedsRefresh('malformed-token', now: now),
      isTrue,
    );
  });

  test('sends a trimmed optional invite during signup', () async {
    ResonanseApiClient.debugPostJsonHandler =
        (
          String path,
          Map<String, dynamic> body, {
          Map<String, String>? headers,
          required bool skipAuth,
          required String method,
        }) async {
          expect(path, '/auth/signup');
          expect(body['username'], 'invited_user');
          expect(body['inviteCode'], 'one-time-invite-code');
          expect(body['policyAccepted'], isTrue);
          expect(
            body['acceptedPolicyVersion'],
            AuthService.currentPolicyVersion,
          );
          expect(skipAuth, isTrue);
          return http.Response(
            jsonEncode(<String, dynamic>{
              'token': 'signup-token',
              'userId': 'signup-user',
              'username': 'invited_user',
              'nickname': 'Invited',
            }),
            201,
          );
        };

    AuthService.instance.updateServerConnection(true);
    final AuthenticationResult result = await AuthService.instance.signUp(
      'Invited_User',
      'Invited',
      'correct horse battery staple',
      policyAccepted: true,
      inviteCode: '  one-time-invite-code  ',
    );
    await AuthService.instance.synchronizePendingAccount();

    expect(result, AuthenticationResult.success);
    expect(AuthService.instance.userId, 'signup-user');
    expect(
      ResonanseApiClient.baseHeaders()['Authorization'],
      'Bearer signup-token',
    );
    expect(
      ResonanseApiClient.webSocketHandshakeHeaders(),
      isNot(contains('Authorization')),
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('userId'), isNull);
    expect(secureValues['auth_user_id'], 'signup-user');
  });

  test('offline signup creates an authenticated local-only session', () async {
    int serverRequests = 0;
    ResonanseApiClient.debugPostJsonHandler =
        (
          String path,
          Map<String, dynamic> body, {
          Map<String, String>? headers,
          required bool skipAuth,
          required String method,
        }) async {
          serverRequests += 1;
          return http.Response('{}', 503);
        };

    final AuthenticationResult result = await AuthService.instance.signUp(
      'Offline_User',
      'Без сервера',
      'password8',
      policyAccepted: true,
    );

    expect(result, AuthenticationResult.success);
    expect(AuthService.instance.isAuthenticated, isTrue);
    expect(AuthService.instance.hasRemoteSession, isFalse);
    expect(AuthService.instance.userId, isNull);
    expect(AuthService.instance.accountId, startsWith('local_'));
    expect(AuthService.instance.authHeader, isNull);
    expect(ResonanseApiClient.baseHeaders(), isNot(contains('Authorization')));
    expect(serverRequests, 0);
    expect(await getUsername(), 'offline_user');
    expect(await getNickname(), 'Без сервера');
  });

  test('saved local account logs in offline after logout', () async {
    expect(
      await AuthService.instance.signUp(
        'saved_user',
        'Сохранённый',
        'password8',
        policyAccepted: true,
      ),
      AuthenticationResult.success,
    );
    final String? localId = AuthService.instance.accountId;

    await AuthService.instance.logout();
    await AuthService.instance.load();
    expect(AuthService.instance.isAuthenticated, isFalse);
    expect(AuthService.instance.accountId, localId);

    expect(
      await AuthService.instance.login('SAVED_USER', 'password8'),
      AuthenticationResult.success,
    );
    expect(AuthService.instance.isAuthenticated, isTrue);
    expect(AuthService.instance.accountId, localId);
    expect(AuthService.instance.userId, isNull);
  });

  test('load restores the active local session after an app restart', () async {
    await AuthService.instance.signUp(
      'restart_user',
      'Restart',
      'password8',
      policyAccepted: true,
    );
    final String? localId = AuthService.instance.accountId;

    await AuthService.instance.load();

    expect(
      await AuthService.instance.resumeSession(),
      AuthenticationResult.success,
    );
    expect(AuthService.instance.accountId, localId);
    expect(AuthService.instance.isAuthenticated, isTrue);
    expect(AuthService.instance.hasRemoteSession, isFalse);
  });

  test('offline local login rejects an incorrect password', () async {
    await AuthService.instance.signUp(
      'password_user',
      'Password',
      'password8',
      policyAccepted: true,
    );
    await AuthService.instance.logout();

    expect(
      await AuthService.instance.login('password_user', 'incorrect8'),
      AuthenticationResult.invalidCredentials,
    );
    expect(AuthService.instance.isAuthenticated, isFalse);
  });

  test('normalized username cannot create a second local account', () async {
    await AuthService.instance.signUp(
      'Case_User',
      'Original',
      'password8',
      policyAccepted: true,
    );
    final String? originalId = AuthService.instance.accountId;

    expect(
      await AuthService.instance.signUp(
        '@CASE_USER',
        'Replacement',
        'different8',
        policyAccepted: true,
      ),
      AuthenticationResult.usernameTaken,
    );
    expect(AuthService.instance.accountId, originalId);
    expect(await getNickname(), 'Original');
    expect((await LocalAuthStore.all()), hasLength(1));
  });

  test('pending account synchronizes after the server reconnects', () async {
    await AuthService.instance.signUp(
      'pending_user',
      'Pending',
      'password8',
      policyAccepted: true,
    );
    final String? localId = AuthService.instance.accountId;
    int signupRequests = 0;
    ResonanseApiClient.debugPostJsonHandler =
        (
          String path,
          Map<String, dynamic> body, {
          Map<String, String>? headers,
          required bool skipAuth,
          required String method,
        }) async {
          expect(path, '/auth/signup');
          expect(body['username'], 'pending_user');
          expect(body['password'], 'password8');
          signupRequests += 1;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'token': 'remote-token',
              'userId': 'remote-user-id',
              'username': 'pending_user',
              'nickname': 'Pending',
            }),
            201,
          );
        };

    AuthService.instance.updateServerConnection(true);
    await AuthService.instance.synchronizePendingAccount();

    expect(signupRequests, 1);
    expect(AuthService.instance.accountId, localId);
    expect(AuthService.instance.userId, 'remote-user-id');
    expect(AuthService.instance.hasRemoteSession, isTrue);
    expect(AuthService.instance.syncState, LocalAccountSyncState.synced);
    expect(AuthService.instance.authHeader, 'Bearer remote-token');
  });

  test('server username conflict preserves the local account', () async {
    await AuthService.instance.signUp(
      'conflict_user',
      'Local nickname',
      'password8',
      policyAccepted: true,
    );
    final String? localId = AuthService.instance.accountId;
    ResonanseApiClient.debugPostJsonHandler =
        (
          String path,
          Map<String, dynamic> body, {
          Map<String, String>? headers,
          required bool skipAuth,
          required String method,
        }) async {
          if (path == '/auth/signup') {
            return http.Response(
              jsonEncode(<String, dynamic>{
                'code': 'username_taken',
                'error': 'taken',
              }),
              409,
            );
          }
          expect(path, '/auth/login');
          return http.Response(
            jsonEncode(<String, dynamic>{
              'code': 'invalid_credentials',
              'error': 'invalid',
            }),
            401,
          );
        };

    AuthService.instance.updateServerConnection(true);
    await AuthService.instance.synchronizePendingAccount();

    expect(AuthService.instance.isAuthenticated, isTrue);
    expect(AuthService.instance.accountId, localId);
    expect(AuthService.instance.userId, isNull);
    expect(AuthService.instance.syncState, LocalAccountSyncState.conflict);
    expect(await getUsername(), 'conflict_user');
    expect(await getNickname(), 'Local nickname');
  });

  test('profile changes are stored locally while offline', () async {
    await AuthService.instance.signUp(
      'profile_local',
      'Before',
      'password8',
      policyAccepted: true,
    );

    expect(
      await AuthService.instance.updateProfile('Profile_Renamed', 'After'),
      ProfileSaveResult.success,
    );
    expect(await getUsername(), 'profile_renamed');
    expect(await getNickname(), 'After');
    expect(AuthService.instance.isAuthenticated, isTrue);
    expect(AuthService.instance.hasRemoteSession, isFalse);
  });

  test('password length eight is accepted and seven is rejected', () async {
    expect(
      await AuthService.instance.signUp(
        'short_password',
        'Short',
        '1234567',
        policyAccepted: true,
      ),
      AuthenticationResult.rejected,
    );
    expect(await LocalAuthStore.all(), isEmpty);

    expect(
      await AuthService.instance.signUp(
        'valid_password',
        'Valid',
        '12345678',
        policyAccepted: true,
      ),
      AuthenticationResult.success,
    );
  });

  test('validates and stores an imported recovery key securely', () async {
    expect(await AuthService.instance.importRecoveryKey('short'), isFalse);
    final String key = 'a' * 43;
    await setUsername('account_a');
    expect(await AuthService.instance.importRecoveryKey(key), isTrue);
    expect(await AuthService.instance.recoveryKey(), key);
    expect(secureValues['auth_ownership_key/account_a'], key);
  });

  test(
    'recovery replaces the submitted key with the rotated server key',
    () async {
      const String username = 'recover_user';
      final String oldKey = 'o' * 43;
      final String newKey = 'n' * 43;
      await setUsername(username);
      expect(
        await AuthService.instance.importRecoveryKey(
          oldKey,
          username: username,
        ),
        isTrue,
      );

      ResonanseApiClient.debugPostJsonHandler =
          (
            String path,
            Map<String, dynamic> body, {
            Map<String, String>? headers,
            required bool skipAuth,
            required String method,
          }) async {
            expect(path, '/auth/recover');
            expect(body['ownershipKey'], oldKey);
            expect(skipAuth, isTrue);
            return http.Response(
              jsonEncode(<String, dynamic>{
                'token': 'rotated-token',
                'userId': 'user-recovered',
                'username': username,
                'nickname': 'Recovered',
                'recoveryKey': newKey,
              }),
              200,
            );
          };

      expect(
        await AuthService.instance.recover(
          username,
          oldKey,
          'new secure password',
        ),
        AuthenticationResult.success,
      );
      expect(await AuthService.instance.recoveryKey(), newKey);
      expect(secureValues['auth_ownership_key/$username'], newKey);
      expect(AuthService.instance.takePendingRecoveryKey(), newKey);
      expect(AuthService.instance.takePendingRecoveryKey(), isNull);
    },
  );

  test('keeps recovery keys isolated when accounts are switched', () async {
    final String accountAKey = 'a' * 43;
    final String accountBKey = 'b' * 43;

    expect(
      await AuthService.instance.importRecoveryKey(
        accountAKey,
        username: 'Account_A',
      ),
      isTrue,
    );
    expect(
      await AuthService.instance.recoveryKey(username: 'account_b'),
      isNull,
    );

    expect(
      await AuthService.instance.importRecoveryKey(
        accountBKey,
        username: 'account_b',
      ),
      isTrue,
    );

    expect(
      await AuthService.instance.recoveryKey(username: 'account_a'),
      accountAKey,
    );
    expect(
      await AuthService.instance.recoveryKey(username: 'account_b'),
      accountBKey,
    );
  });

  test(
    'logout keeps username and recovery key for an explicit login',
    () async {
      await setUsername('remembered_user');
      await setNickname('Legacy');
      expect(
        await AuthService.instance.importRecoveryKey(
          'a' * 43,
          username: 'remembered_user',
        ),
        isTrue,
      );

      await AuthService.instance.logout();
      await AuthService.instance.load();

      expect(
        await AuthService.instance.resumeSession(),
        AuthenticationResult.noSession,
      );
      expect(AuthService.instance.isAuthenticated, isFalse);
      expect(AuthService.instance.rememberedUsername, 'remembered_user');
      expect(await AuthService.instance.recoveryKey(), 'a' * 43);
    },
  );
}
