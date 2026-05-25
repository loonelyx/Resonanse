class AppVersion {
  AppVersion._();

  /// Должно совпадать с server PROTOCOL_VERSION.
  static const int protocolVersion = 1;

  /// Обновляй перед публикацией Telegram/Codemagic билда.
  static const String build = String.fromEnvironment(
    'APP_BUILD',
    defaultValue: '1.0.0+1',
  );
}
