import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/latest_operation_queue.dart';

void main() {
  test(
    'queued stale operations are skipped in favour of the latest one',
    () async {
      final LatestOperationQueue queue = LatestOperationQueue();
      final List<String> executed = <String>[];
      final Completer<void> releaseFirst = Completer<void>();

      final int firstGeneration = queue.supersede();
      final Future<void> first = queue.enqueue(firstGeneration, () async {
        executed.add('first-start');
        await releaseFirst.future;
        executed.add('first-end');
      });

      await Future<void>.delayed(Duration.zero);
      final int staleGeneration = queue.supersede();
      final Future<void> stale = queue.enqueue(staleGeneration, () async {
        executed.add('stale');
      });
      final int latestGeneration = queue.supersede();
      final Future<void> latest = queue.enqueue(latestGeneration, () async {
        executed.add('latest');
      });

      releaseFirst.complete();
      await Future.wait(<Future<void>>[first, stale, latest]);

      expect(executed, <String>['first-start', 'first-end', 'latest']);
    },
  );

  test(
    'a hung operation times out and does not block the next command',
    () async {
      final LatestOperationQueue queue = LatestOperationQueue(
        timeout: const Duration(milliseconds: 50),
      );
      final int hungGeneration = queue.supersede();
      final Completer<void> never = Completer<void>();

      await expectLater(
        queue.enqueue(hungGeneration, () => never.future),
        throwsA(isA<TimeoutException>()),
      );

      var ran = false;
      final int nextGeneration = queue.supersede();
      await queue.enqueue(nextGeneration, () async => ran = true);
      expect(ran, isTrue);
    },
  );

  test('runs timeout cleanup before allowing the next operation', () async {
    final LatestOperationQueue queue = LatestOperationQueue(
      timeout: const Duration(milliseconds: 20),
    );
    final Completer<void> never = Completer<void>();
    var cleanupCalls = 0;

    final int generation = queue.supersede();
    await expectLater(
      queue.enqueue(
        generation,
        () => never.future,
        onTimeout: () async => cleanupCalls += 1,
      ),
      throwsA(isA<TimeoutException>()),
    );

    expect(cleanupCalls, 1);
  });
  test('a failed operation does not block the next command', () async {
    final LatestOperationQueue queue = LatestOperationQueue();
    final int failedGeneration = queue.supersede();

    await expectLater(
      queue.enqueue(failedGeneration, () async => throw StateError('failed')),
      throwsStateError,
    );

    var ran = false;
    final int nextGeneration = queue.supersede();
    await queue.enqueue(nextGeneration, () async => ran = true);
    expect(ran, isTrue);
  });

  test(
    'leave restore runs after an already-started room source load',
    () async {
      final LatestOperationQueue queue = LatestOperationQueue();
      final List<String> playerSources = <String>[];
      final Completer<void> releaseRoomLoad = Completer<void>();

      final int roomGeneration = queue.supersede();
      final Future<void> roomLoad = queue.enqueue(roomGeneration, () async {
        await releaseRoomLoad.future;
        playerSources.add('room');
      });
      await Future<void>.delayed(Duration.zero);

      final int leaveGeneration = queue.supersede();
      final Future<void> localRestore = queue.enqueue(
        leaveGeneration,
        () async {
          playerSources.add('local');
        },
      );

      releaseRoomLoad.complete();
      await Future.wait(<Future<void>>[roomLoad, localRestore]);

      expect(playerSources, <String>['room', 'local']);
      expect(playerSources.last, 'local');
    },
  );
}
