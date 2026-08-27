import 'dart:io';

import '../../features/library/models/track.dart';

/// Selects the durable app-private file before resolving a fresh remote URL.
///
/// A stale database marker is reported to the caller so it can be repaired,
/// then normal online resolution may continue without breaking the queue.
Future<bool> playCachedRememberedTrack({
  required Track track,
  required Future<void> Function(String filePath) playLocalFile,
  Future<void> Function()? onMissingCache,
}) async {
  if (!track.isDownloaded || track.filePath.trim().isEmpty) return false;
  if (!await File(track.filePath).exists()) {
    await onMissingCache?.call();
    return false;
  }
  await playLocalFile(track.filePath);
  return true;
}
