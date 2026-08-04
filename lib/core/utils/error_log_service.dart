import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ErrorLogEntry {
  ErrorLogEntry({
    required this.timestamp,
    required this.source,
    required this.message,
    this.stackTrace,
  });

  final DateTime timestamp;
  final String source;
  final String message;
  final String? stackTrace;

  String serialize() {
    return <String>[
      timestamp.toIso8601String(),
      source.replaceAll('|', '/'),
      message.replaceAll('\n', ' ').replaceAll('|', '/'),
      (stackTrace ?? '').replaceAll('\n', '\\n').replaceAll('|', '/'),
    ].join('|');
  }

  static ErrorLogEntry? tryParse(String raw) {
    final List<String> parts = raw.split('|');
    if (parts.length < 3) return null;
    final DateTime? timestamp = DateTime.tryParse(parts[0]);
    if (timestamp == null) return null;
    return ErrorLogEntry(
      timestamp: timestamp,
      source: parts[1],
      message: parts[2],
      stackTrace: parts.length > 3 && parts[3].isNotEmpty
          ? parts[3].replaceAll('\\n', '\n')
          : null,
    );
  }
}

class ErrorLogService {
  ErrorLogService._();

  static const String _storageKey = 'error_log_entries';
  static const int _maxEntries = 80;
  static const int _maxExportCharacters = 96 * 1024;
  static Future<void> _writeQueue = Future<void>.value();

  @visibleForTesting
  static String redact(String value) {
    var redacted = value;
    redacted = redacted.replaceAll(
      RegExp(r'Bearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false),
      'Bearer [REDACTED]',
    );
    redacted = redacted.replaceAllMapped(
      RegExp(r'https?://[^\s)\]}>]+|wss?://[^\s)\]}>]+', caseSensitive: false),
      (Match match) {
        final Uri? uri = Uri.tryParse(match.group(0)!);
        if (uri == null) return '[REDACTED_URL]';
        final bool sensitivePath = uri.pathSegments.contains('media');
        return uri
            .replace(
              path: sensitivePath ? '/media/[REDACTED]' : uri.path,
              query: uri.hasQuery ? '[REDACTED]' : null,
              fragment: null,
            )
            .toString();
      },
    );
    redacted = redacted.replaceAll(
      RegExp(r'(?:[A-Za-z]:\\|/storage/|/data/|/sdcard/)[^\n\r\t,;]+'),
      '[REDACTED_PATH]',
    );
    return redacted;
  }

  static Future<void> record(
    String source,
    Object error, [
    StackTrace? stackTrace,
  ]) {
    final Future<void> write = _writeQueue.then(
      (_) => _recordNow(source, error, stackTrace),
    );
    _writeQueue = write.catchError((Object _) {});
    return write;
  }

  static Future<void> _recordNow(
    String source,
    Object error,
    StackTrace? stackTrace,
  ) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final List<String> entries =
          prefs.getStringList(_storageKey) ?? <String>[];
      entries.add(
        ErrorLogEntry(
          timestamp: DateTime.now(),
          source: source,
          message: redact(error.toString()),
          stackTrace: stackTrace == null ? null : redact(stackTrace.toString()),
        ).serialize(),
      );

      final List<String> trimmed = entries.length > _maxEntries
          ? entries.sublist(entries.length - _maxEntries)
          : entries;
      await prefs.setStringList(_storageKey, trimmed);
    } catch (loggingError) {
      debugPrint('[ErrorLogService] Failed to record error: $loggingError');
    }
  }

  static Future<List<ErrorLogEntry>> readEntries() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final List<String> rawEntries =
        prefs.getStringList(_storageKey) ?? <String>[];
    return rawEntries
        .map(ErrorLogEntry.tryParse)
        .whereType<ErrorLogEntry>()
        .toList(growable: false);
  }

  static Future<String> exportText() async {
    final List<ErrorLogEntry> entries = await readEntries();
    if (entries.isEmpty) return 'No errors recorded.';
    final List<String> blocks = entries
        .map((ErrorLogEntry entry) {
          final String source = redact(entry.source);
          final String message = redact(entry.message);
          final String? stackTrace = entry.stackTrace == null
              ? null
              : redact(entry.stackTrace!);
          return '[${entry.timestamp.toIso8601String()}] $source: $message'
              '${stackTrace == null ? '' : '\n$stackTrace'}';
        })
        .toList(growable: false);
    final StringBuffer report = StringBuffer();
    for (final String block in blocks.reversed) {
      final int separatorLength = report.isEmpty ? 0 : 2;
      if (report.length + separatorLength + block.length >
          _maxExportCharacters) {
        break;
      }
      final String existing = report.toString();
      report
        ..clear()
        ..write(block);
      if (existing.isNotEmpty) report.write('\n\n$existing');
    }
    return report.isEmpty
        ? 'Diagnostic report was truncated because entries were too large.'
        : report.toString();
  }

  static Future<void> clear() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
  }

  static void installGlobalHandlers() {
    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      unawaited(record('FlutterError', details.exception, details.stack));
    };

    PlatformDispatcher.instance.onError =
        (Object error, StackTrace stackTrace) {
          unawaited(record('PlatformDispatcher', error, stackTrace));
          return kReleaseMode;
        };
  }
}
