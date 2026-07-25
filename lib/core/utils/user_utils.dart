import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'resonanse_api_client.dart';

String? _cachedUserId;
String? _cachedNickname;
String? _cachedUsername;

Future<String> getUserId() async {
  if (_cachedUserId != null) {
    return _cachedUserId!;
  }
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  String? userId = prefs.getString('userId');
  if (userId == null || userId.isEmpty) {
    userId = 'user_${DateTime.now().millisecondsSinceEpoch}';
    await prefs.setString('userId', userId);
  }
  _cachedUserId = userId;
  return userId;
}

Future<String?> getNickname() async {
  if (_cachedNickname != null) {
    return _cachedNickname;
  }
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  _cachedNickname = prefs.getString('nickname');
  return _cachedNickname;
}

Future<void> setNickname(String nickname) async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  await prefs.setString('nickname', nickname);
  _cachedNickname = nickname;
}

Future<String?> getUsername() async {
  if (_cachedUsername != null) {
    return _cachedUsername;
  }
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  _cachedUsername = prefs.getString('username');
  return _cachedUsername;
}

Future<void> setUsername(String username) async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  await prefs.setString('username', username);
  _cachedUsername = username;
}

enum ProfileSaveResult { success, usernameTaken, rejected, unavailable }

Future<ProfileSaveResult> saveServerProfile(
  String username,
  String nickname,
) async {
  try {
    final response = await ResonanseApiClient.postJson(
      '/profile',
      <String, dynamic>{'username': username, 'nickname': nickname},
      method: 'PUT',
    );
    if (response.statusCode == 409) return ProfileSaveResult.usernameTaken;
    if (response.statusCode >= 400 && response.statusCode < 500) {
      return ProfileSaveResult.rejected;
    }
    if (response.statusCode != 200) return ProfileSaveResult.unavailable;
    final Map<String, dynamic> profile =
        jsonDecode(response.body) as Map<String, dynamic>;
    await setUsername(profile['username']?.toString() ?? username);
    await setNickname(profile['nickname']?.toString() ?? nickname);
    return ProfileSaveResult.success;
  } catch (_) {
    return ProfileSaveResult.unavailable;
  }
}

Future<void> clearUsername() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  await prefs.remove('username');
  _cachedUsername = null;
}

String normalizeUsername(String input) {
  String normalized = input.trim();
  if (normalized.startsWith('@')) {
    normalized = normalized.substring(1);
  }

  // Транслитерация кириллицы в латиницу
  const Map<String, String> translitMap = <String, String>{
    'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e',
    'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
    'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
    'ф': 'f', 'х': 'h', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'sch',
    'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
    'А': 'A', 'Б': 'B', 'В': 'V', 'Г': 'G', 'Д': 'D', 'Е': 'E', 'Ё': 'E',
    'Ж': 'Zh', 'З': 'Z', 'И': 'I', 'Й': 'Y', 'К': 'K', 'Л': 'L', 'М': 'M',
    'Н': 'N', 'О': 'O', 'П': 'P', 'Р': 'R', 'С': 'S', 'Т': 'T', 'У': 'U',
    'Ф': 'F', 'Х': 'H', 'Ц': 'Ts', 'Ч': 'Ch', 'Ш': 'Sh', 'Щ': 'Sch',
    'Ъ': '', 'Ы': 'Y', 'Ь': '', 'Э': 'E', 'Ю': 'Yu', 'Я': 'Ya',
  };

  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < normalized.length; i++) {
    final String char = normalized[i];
    if (translitMap.containsKey(char)) {
      buffer.write(translitMap[char]);
    } else {
      buffer.write(char);
    }
  }
  normalized = buffer.toString();

  normalized = normalized.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '');
  normalized = normalized.toLowerCase();
  return normalized;
}

bool isValidUsername(String username) {
  // Используем новую систему валидации
  final String normalized = normalizeUsername(username);

  // Минимум 4 символа, максимум 32
  if (normalized.length < 4 || normalized.length > 32) {
    return false;
  }

  // Только a-z, 0-9, _
  final RegExp validChars = RegExp(r'^[a-z0-9_]+$');
  if (!validChars.hasMatch(normalized)) {
    return false;
  }

  // Не начинается и не заканчивается на _
  if (normalized.startsWith('_') || normalized.endsWith('_')) {
    return false;
  }

  // Нет двух _ подряд
  if (normalized.contains('__')) {
    return false;
  }

  // Не только цифры
  final RegExp onlyDigits = RegExp(r'^\d+$');
  if (onlyDigits.hasMatch(normalized)) {
    return false;
  }

  return true;
}

String formatUsername(String username) {
  return '@$username';
}

Future<DateTime> getRegistrationDate() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final int? timestamp = prefs.getInt('registrationDate');
  if (timestamp != null) {
    return DateTime.fromMillisecondsSinceEpoch(timestamp);
  }
  final DateTime now = DateTime.now();
  await prefs.setInt('registrationDate', now.millisecondsSinceEpoch);
  return now;
}

Future<void> clearUserData({bool preserveIdentity = false}) async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  if (!preserveIdentity) {
    await prefs.remove('userId');
  }
  await prefs.remove('nickname');
  await prefs.remove('username');
  if (!preserveIdentity) _cachedUserId = null;
  _cachedNickname = null;
  _cachedUsername = null;
}
