import 'dart:async';

typedef PlaybackErrorHandler =
    void Function(Object error, StackTrace stackTrace);

/// Starts a playback future without waiting for the track to finish.
///
/// `just_audio` completes `AudioPlayer.play()` when playback stops or reaches
/// the end, not when sound starts. Awaiting that future in a serialized event
/// queue would therefore block later pause/seek commands.
void detachPlaybackFuture(
  Future<void> playbackFuture, {
  required PlaybackErrorHandler onError,
}) {
  unawaited(
    playbackFuture.catchError((Object error, StackTrace stackTrace) {
      onError(error, stackTrace);
    }),
  );
}
