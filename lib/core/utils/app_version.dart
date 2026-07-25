class AppVersion {
  AppVersion._();

  /// Должно совпадать с server PROTOCOL_VERSION.
  static const int protocolVersion = 1;

  /// Обновляй перед публикацией Telegram/Codemagic билда.
  static const String build = String.fromEnvironment(
    'APP_BUILD',
    defaultValue: '1.0.0+1',
  );

  static int buildNumberOf(String version) {
    final Match? buildMatch = RegExp(r'\+(\d+)$').firstMatch(version.trim());
    if (buildMatch != null) return int.tryParse(buildMatch.group(1)!) ?? 0;

    final List<int> parts = version
        .split(RegExp(r'[^0-9]+'))
        .where((String part) => part.isNotEmpty)
        .map((String part) => int.tryParse(part) ?? 0)
        .toList(growable: false);
    var value = 0;
    for (final int part in parts.take(4)) {
      value = value * 1000 + part.clamp(0, 999);
    }
    return value;
  }
}
