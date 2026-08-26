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

  test('confirmed playback returns after position begins moving', () async {
    final StreamController<Duration> positions =
        StreamController<Duration>.broadcast();
    final StreamController<Object> errors =
        StreamController<Object>.broadcast();
    final Completer<void> playback = Completer<void>();
    addTearDown(positions.close);
    addTearDown(errors.close);

    final Future<void> started = startPlaybackWithConfirmation(
      () => playback.future,
      positionStream: positions.stream,
      errorStream: errors.stream,
      initialPosition: const Duration(seconds: 4),
      isStillExpected: () => true,
      onError: (Object error, StackTrace stackTrace) {},
    );
    var startupCompleted = false;
    unawaited(started.then((_) => startupCompleted = true));
    positions.add(const Duration(seconds: 4));
    await Future<void>.delayed(Duration.zero);
    expect(startupCompleted, isFalse);

    positions.add(const Duration(milliseconds: 4100));
    await started;
    expect(startupCompleted, isTrue);
    expect(playback.isCompleted, isFalse);
  });

  test(
    'an immediate play future still waits for real position movement',
    () async {
      final StreamController<Duration> positions =
          StreamController<Duration>.broadcast();
      final StreamController<Object> errors =
          StreamController<Object>.broadcast();
      addTearDown(positions.close);
      addTearDown(errors.close);

      var startupCompleted = false;
      final Future<void> started = startPlaybackWithConfirmation(
        () => Future<void>.value(),
        positionStream: positions.stream,
        errorStream: errors.stream,
        initialPosition: Duration.zero,
        isStillExpected: () => true,
        onError: (Object error, StackTrace stackTrace) {},
      )..then((_) => startupCompleted = true);

      await Future<void>.delayed(Duration.zero);
      expect(startupCompleted, isFalse);
      positions.add(const Duration(milliseconds: 20));
      await started;
      expect(startupCompleted, isTrue);
    },
  );

  test('confirmed playback reports an engine error before progress', () async {
    final StreamController<Duration> positions =
        StreamController<Duration>.broadcast();
    final StreamController<Object> errors =
        StreamController<Object>.broadcast();
    final Completer<void> playback = Completer<void>();
    final Completer<Object> reported = Completer<Object>();
    addTearDown(positions.close);
    addTearDown(errors.close);

    final Future<void> started = startPlaybackWithConfirmation(
      () => playback.future,
      positionStream: positions.stream,
      errorStream: errors.stream,
      initialPosition: Duration.zero,
      isStillExpected: () => true,
      onError: (Object error, StackTrace stackTrace) {
        if (!reported.isCompleted) reported.complete(error);
      },
    );
    final StateError failure = StateError('decoder failed');
    errors.add(failure);

    await expectLater(started, throwsA(same(failure)));
    expect(await reported.future, same(failure));
  });

  test('confirmed playback keeps watching for late future errors', () async {
    final StreamController<Duration> positions =
        StreamController<Duration>.broadcast();
    final StreamController<Object> errors =
        StreamController<Object>.broadcast();
    final Completer<void> playback = Completer<void>();
    final Completer<Object> reported = Completer<Object>();
    addTearDown(positions.close);
    addTearDown(errors.close);

    await Future.wait<void>(<Future<void>>[
      startPlaybackWithConfirmation(
        () => playback.future,
        positionStream: positions.stream,
        errorStream: errors.stream,
        initialPosition: Duration.zero,
        isStillExpected: () => true,
        onError: (Object error, StackTrace stackTrace) {
          if (!reported.isCompleted) reported.complete(error);
        },
      ),
      Future<void>(() => positions.add(const Duration(milliseconds: 50))),
    ]);

    playback.completeError(StateError('late renderer failure'));
    expect(await reported.future, isA<StateError>());
  });

  test('cancelled startup completes without a timeout error', () async {
    final StreamController<Duration> positions =
        StreamController<Duration>.broadcast();
    final StreamController<Object> errors =
        StreamController<Object>.broadcast();
    final Completer<void> playback = Completer<void>();
    var stillExpected = true;
    Object? reportedError;
    addTearDown(positions.close);
    addTearDown(errors.close);

    final Future<void> started = startPlaybackWithConfirmation(
      () => playback.future,
      positionStream: positions.stream,
      errorStream: errors.stream,
      initialPosition: Duration.zero,
      isStillExpected: () => stillExpected,
      onError: (Object error, StackTrace stackTrace) {
        reportedError = error;
      },
      timeout: const Duration(milliseconds: 200),
    );

    stillExpected = false;
    await started;
    expect(reportedError, isNull);
  });
}
