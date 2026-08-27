typedef QueueTrackProvider<T> = T? Function();
typedef QueueTrackPlayer<T> = Future<void> Function(T track);
typedef QueueTrackErrorHandler<T> =
    Future<bool> Function(T track, Object error, StackTrace stackTrace);

/// Attempts queue entries in their existing order until one starts.
///
/// A broken item never poisons the remaining queue. [onError] returns whether
/// this navigation still owns playback and may continue to the next item.
Future<bool> playNextAvailableQueueTrack<T>({
  required int maxAttempts,
  required bool Function() canContinue,
  required QueueTrackProvider<T> nextTrack,
  required QueueTrackPlayer<T> playTrack,
  required QueueTrackErrorHandler<T> onError,
}) async {
  for (var attempt = 0; attempt < maxAttempts; attempt += 1) {
    if (!canContinue()) return false;
    final T? track = nextTrack();
    if (track == null) return false;
    try {
      await playTrack(track);
      return true;
    } catch (error, stackTrace) {
      if (!await onError(track, error, stackTrace)) return false;
    }
  }
  return false;
}
