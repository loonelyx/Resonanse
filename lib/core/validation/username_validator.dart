/// Система валидации username с защитой от перебора коротких имен.
///
/// SECURITY NOTE: Telegram-inspired anti-enumeration pattern
/// ============================================================
/// Для username длиной 1-3 символа НЕ показываем ошибку "слишком короткое имя".
/// Вместо этого возвращаем "имя уже занято" (как будто проверили в БД).
///
/// Зачем это нужно:
/// - Скрывает правило минимальной длины от злоумышленников
/// - Затрудняет автоматический перебор коротких ценных имен (@a, @ab, @abc)
/// - Создает иллюзию, что короткие имена существуют и заняты
/// - Для длины ≥4 символов — обычная проверка с реальной БД
///
/// Пример:
/// - Ввод: "ab" → "Это имя пользователя уже занято" (фейковая ошибка)
/// - Ввод: "a_b" → "Это имя пользователя уже занято" (фейковая ошибка)
/// - Ввод: "abcd" → null (валидно, можно проверять в БД)
/// - Ввод: "ab__cd" → "Недопустимые символы подряд" (реальная ошибка)
library;

class UsernameValidator {
  // Константы валидации
  static const int minLength = 4; // НЕ 5, как в Telegram
  static const int maxLength = 32;
  static const int securityThreshold = 3; // Порог для фейковой ошибки

  // Регулярные выражения
  static final RegExp _validCharsRegex = RegExp(r'^[a-z0-9_]+$');
  static final RegExp _onlyDigitsRegex = RegExp(r'^\d+$');
  static final RegExp _doubleUnderscoreRegex = RegExp(r'__');
  static final RegExp _startsWithUnderscoreRegex = RegExp(r'^_');
  static final RegExp _endsWithUnderscoreRegex = RegExp(r'_$');

  /// Валидация username с защитой от перебора.
  ///
  /// Возвращает:
  /// - `null` если username валиден
  /// - Строку с ошибкой если невалиден
  ///
  /// [checkDatabase] — функция для проверки занятости username в БД.
  /// Вызывается только для валидных username длиной ≥ minLength.
  static Future<String?> validate(
    String username, {
    Future<bool> Function(String)? checkDatabase,
  }) async {
    final String normalized = username.trim().toLowerCase();

    // 1. Проверка пустого значения
    if (normalized.isEmpty) {
      return 'Имя пользователя не может быть пустым';
    }

    // 2. SECURITY: Фейковая ошибка для коротких имен (1-3 символа)
    // Скрываем правило минимальной длины от злоумышленников
    if (normalized.length <= securityThreshold) {
      return 'Это имя пользователя уже занято';
    }

    // 3. Проверка максимальной длины
    if (normalized.length > maxLength) {
      return 'Максимум $maxLength символов';
    }

    // 4. Проверка минимальной длины (для длины ≥4)
    if (normalized.length < minLength) {
      return 'Минимум $minLength символа';
    }

    // 5. Проверка допустимых символов (только a-z, 0-9, _)
    if (!_validCharsRegex.hasMatch(normalized)) {
      return 'Только латиница, цифры и _';
    }

    // 6. Запрет начинаться с подчеркивания
    if (_startsWithUnderscoreRegex.hasMatch(normalized)) {
      return 'Не может начинаться с _';
    }

    // 7. Запрет заканчиваться на подчеркивание
    if (_endsWithUnderscoreRegex.hasMatch(normalized)) {
      return 'Не может заканчиваться на _';
    }

    // 8. Запрет двух подчеркиваний подряд
    if (_doubleUnderscoreRegex.hasMatch(normalized)) {
      return 'Недопустимые символы подряд';
    }

    // 9. Запрет username из одних цифр
    if (_onlyDigitsRegex.hasMatch(normalized)) {
      return 'Не может состоять только из цифр';
    }

    // 10. Проверка в базе данных (если функция предоставлена)
    if (checkDatabase != null) {
      final bool isTaken = await checkDatabase(normalized);
      if (isTaken) {
        return 'Это имя пользователя уже занято';
      }
    }

    // Все проверки пройдены
    return null;
  }

  /// Быстрая синхронная валидация без проверки БД.
  /// Используется для real-time валидации при вводе.
  static String? validateSync(String username) {
    final String normalized = username.trim().toLowerCase();

    if (normalized.isEmpty) {
      return 'Имя пользователя не может быть пустым';
    }

    // SECURITY: Фейковая ошибка для коротких имен
    if (normalized.length <= securityThreshold) {
      return 'Это имя пользователя уже занято';
    }

    if (normalized.length > maxLength) {
      return 'Максимум $maxLength символов';
    }

    if (normalized.length < minLength) {
      return 'Минимум $minLength символа';
    }

    if (!_validCharsRegex.hasMatch(normalized)) {
      return 'Только латиница, цифры и _';
    }

    if (_startsWithUnderscoreRegex.hasMatch(normalized)) {
      return 'Не может начинаться с _';
    }

    if (_endsWithUnderscoreRegex.hasMatch(normalized)) {
      return 'Не может заканчиваться на _';
    }

    if (_doubleUnderscoreRegex.hasMatch(normalized)) {
      return 'Недопустимые символы подряд';
    }

    if (_onlyDigitsRegex.hasMatch(normalized)) {
      return 'Не может состоять только из цифр';
    }

    return null;
  }

  /// Нормализация username: trim + lowercase
  static String normalize(String username) {
    return username.trim().toLowerCase();
  }

  /// Проверка, является ли username валидным (без БД)
  static bool isValid(String username) {
    return validateSync(username) == null;
  }
}
