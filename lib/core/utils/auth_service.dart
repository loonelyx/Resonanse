import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'resonanse_api_client.dart';

/// Сервис аутентификации.
/// Хранит токен в SharedPreferences и управляет его жизненным циклом.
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
    _token = prefs.getString('auth_token');
    _userId = prefs.getString('auth_user_id');
  }

  /// Зарегистрировать или авторизовать userId на сервере.
  /// Возвращает true при успехе.
  Future<bool> authenticate(String userId) async {
    try {
      await ResonanseApiClient.ensureResolved();

      final response = await ResonanseApiClient.postJson(
        '/auth/register',
        <String, dynamic>{'userId': userId},
        skipAuth: true, // Не добавляем Authorization заголовок при регистрации
      );

      if (response.statusCode != 200) {
        debugPrint('[AuthService] Registration failed: ${response.statusCode}');
        return false;
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      _token = data['token'] as String?;
      _userId = data['userId'] as String?;

      if (_token == null || _userId == null) {
        debugPrint('[AuthService] Invalid registration response');
        return false;
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('auth_token', _token!);
      await prefs.setString('auth_user_id', _userId!);

      debugPrint('[AuthService] Authenticated as $_userId');
      return true;
    } catch (e) {
      debugPrint('[AuthService] Authentication error: $e');
      return false;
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
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('auth_token', _token!);
          debugPrint('[AuthService] Token refreshed');
        }
      }
    } catch (e) {
      debugPrint('[AuthService] Token refresh failed: $e');
    }
  }

  /// Сбросить токен (logout).
  Future<void> clear() async {
    _token = null;
    _userId = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    await prefs.remove('auth_user_id');
  }

  /// Получить заголовок Authorization.
  String? get authHeader {
    if (_token == null) return null;
    return 'Bearer $_token';
  }
}