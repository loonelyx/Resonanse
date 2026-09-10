import 'package:flutter/foundation.dart';

/// Debug-only diagnostic output for hot paths.
///
/// `debugPrint` in profile and release builds still formats the message and
/// writes it (throttled) to the platform log; on the playback and library scan
/// paths that ran for every error and every loaded track. The closure is only
/// invoked inside an `assert`, so release builds neither build the string nor
/// touch the log. Errors that matter after release go through
/// `ErrorLogService.record`, not through here.
void debugLog(String Function() message) {
  assert(() {
    debugPrint(message());
    return true;
  }());
}
