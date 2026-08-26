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

/// Starts playback without waiting for the whole track, but keeps the caller
/// pending until the engine advances the playback position.
///
/// `AudioPlayer.playing` is optimistic and becomes true before Android accepts
/// the native play request. Position movement is the first portable signal that
/// the loaded source has actually started. The playback future remains watched
/// after confirmation so later native errors are still reported.
Future<void> startPlaybackWithConfirmation(
  Future<void> Function() startPlayback, {
  required Stream<Duration> positionStream,
  required Stream<Object> errorStream,
  required Duration initialPosition,
  required bool Function() isStillExpected,
  required PlaybackErrorHandler onError,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final Completer<void> started = Completer<void>();
  var failureReported = false;

  void notifyError(Object error, StackTrace stackTrace) {
    if (failureReported) return;
    failureReported = true;
    onError(error, stackTrace);
  }

  void reportError(Object error, StackTrace stackTrace) {
    notifyError(error, stackTrace);
    if (!started.isCompleted) started.completeError(error, stackTrace);
  }

  final StreamSubscription<Duration> positionSubscription = positionStream
      .listen((Duration position) {
        if (!started.isCompleted &&
            (!isStillExpected() || position > initialPosition)) {
          started.complete();
        }
      }, onError: reportError);
  final StreamSubscription<Object> errorSubscription = errorStream.listen(
    (Object error) => reportError(error, StackTrace.current),
    onError: reportError,
  );
  final Timer expectationTimer = Timer.periodic(
    const Duration(milliseconds: 50),
    (_) {
      if (!started.isCompleted && !isStillExpected()) started.complete();
    },
  );

  try {
    late final Future<void> playbackFuture;
    try {
      playbackFuture = startPlayback();
    } catch (error, stackTrace) {
      notifyError(error, stackTrace);
      rethrow;
    }
    unawaited(
      playbackFuture.then<void>(
        (_) {
          // `just_audio` also completes immediately when its optimistic
          // `playing` flag was already true during a source replacement. Only
          // an explicitly cancelled intent may therefore complete without a
          // position tick.
          if (!started.isCompleted && !isStillExpected()) started.complete();
        },
        onError: (Object error, StackTrace stackTrace) {
          reportError(error, stackTrace);
        },
      ),
    );
    await started.future.timeout(
      timeout,
      onTimeout: () {
        if (!isStillExpected()) return;
        final StateError error = StateError(
          'Audio engine did not start playback',
        );
        notifyError(error, StackTrace.current);
        throw error;
      },
    );
  } finally {
    expectationTimer.cancel();
    await positionSubscription.cancel();
    await errorSubscription.cancel();
  }
}
