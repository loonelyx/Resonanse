import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/playback_future.dart';

void main() {
  test('detached playback does not wait for track completion', () async {
    final Completer<void> playback = Completer<void>();
    Object? reportedError;

    detachPlaybackFuture(
      playback.future,
      onError: (Object error, StackTrace stackTrace) {
        reportedError = error;
      },
    );

    expect(playback.isCompleted, isFalse);
    expect(reportedError, isNull);

    playback.complete();
    await playback.future;
  });

  test('detached playback reports asynchronous errors', () async {
    final Completer<void> playback = Completer<void>();
    final Completer<Object> reportedError = Completer<Object>();

    detachPlaybackFuture(
      playback.future,
      onError: (Object error, StackTrace stackTrace) {
        reportedError.complete(error);
      },
    );

    playback.completeError(StateError('audio failed'));

    expect(await reportedError.future, isA<StateError>());
  });
}
