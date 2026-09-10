import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/app/bootstrap.dart';

Future<void> _ok() async {}

AppBootstrapDependencies _dependencies({
  BootstrapAction? systemUi,
  BootstrapAction? deviceProfile,
  BootstrapAction? pickerCache,
  BootstrapAction? artworkCache,
  BootstrapAction? audioBackground,
  BootstrapAction? audioEngine,
  BootstrapAction? localSession,
  BootstrapErrorRecorder? recordError,
  Duration criticalTimeout = const Duration(seconds: 1),
}) {
  return AppBootstrapDependencies(
    configureSystemUi: systemUi ?? _ok,
    initializeDeviceProfile: deviceProfile ?? _ok,
    maintainPickerCache: pickerCache ?? _ok,
    maintainArtworkCache: artworkCache ?? _ok,
    initializeAudioBackground: audioBackground ?? _ok,
    initializeAudioEngine: audioEngine ?? _ok,
    loadLocalSession: localSession ?? _ok,
    recordError:
        recordError ??
        (String source, Object error, StackTrace stackTrace) async {},
    optionalStepTimeout: const Duration(milliseconds: 50),
    criticalStepTimeout: criticalTimeout,
  );
}

void main() {
  test(
    'optional bootstrap failures use safe defaults and do not block startup',
    () async {
      final List<String> recorded = <String>[];
      final AppBootstrapController controller = AppBootstrapController(
        _dependencies(
          deviceProfile: () async => throw StateError('native profile failure'),
          recordError:
              (String source, Object error, StackTrace stackTrace) async {
                recorded.add(source);
              },
        ),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(controller.status, AppBootstrapStatus.ready);
      expect(
        controller.completedSteps,
        contains(AppBootstrapStep.deviceProfile),
      );
      await Future<void>.delayed(Duration.zero);
      expect(recorded, contains('startup_device_profile'));
    },
  );

  test('artwork cache maintenance failure does not block startup', () async {
    final List<String> recorded = <String>[];
    final AppBootstrapController controller = AppBootstrapController(
      _dependencies(
        artworkCache: () async => throw StateError('cache unavailable'),
        recordError:
            (String source, Object error, StackTrace stackTrace) async {
              recorded.add(source);
            },
      ),
    );
    addTearDown(controller.dispose);

    await controller.start();

    expect(controller.status, AppBootstrapStatus.ready);
    await controller.runDeferredSteps();
    expect(controller.completedSteps, contains(AppBootstrapStep.artworkCache));
    await Future<void>.delayed(Duration.zero);
    expect(recorded, contains('startup_artwork_cache'));
  });

  test('cache maintenance is deferred until after the app is ready', () async {
    final List<String> order = <String>[];
    final AppBootstrapController controller = AppBootstrapController(
      _dependencies(
        pickerCache: () async => order.add('picker'),
        artworkCache: () async => order.add('artwork'),
        localSession: () async => order.add('session'),
      ),
    );
    addTearDown(controller.dispose);

    await controller.start();
    expect(controller.status, AppBootstrapStatus.ready);
    // Reconciling the picker and artwork caches walks the filesystem; on slow
    // storage it pushed the first interactive frame back by the whole walk.
    // It now runs once the app is on screen.
    expect(order, <String>['session']);
    expect(
      controller.completedSteps,
      isNot(contains(AppBootstrapStep.pickerCache)),
    );

    await controller.runDeferredSteps();
    expect(order, <String>['session', 'picker', 'artwork']);
    expect(controller.completedSteps, contains(AppBootstrapStep.pickerCache));
    expect(controller.completedSteps, contains(AppBootstrapStep.artworkCache));

    // Idempotent: a second call does not repeat the maintenance.
    await controller.runDeferredSteps();
    expect(order, <String>['session', 'picker', 'artwork']);
  });

  testWidgets(
    'the bootstrap widget runs deferred maintenance after the first frame',
    (WidgetTester tester) async {
      final List<String> order = <String>[];
      await tester.pumpWidget(
        ResonanseBootstrap(
          dependencies: _dependencies(
            pickerCache: () async => order.add('picker'),
            artworkCache: () async => order.add('artwork'),
          ),
          readyBuilder: (_) {
            order.add('frame');
            return const MaterialApp(
              home: Scaffold(body: Center(child: Text('Приложение готово'))),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Приложение готово'), findsOneWidget);
      expect(order.first, 'frame');
      expect(order, containsAll(<String>['picker', 'artwork']));
      expect(tester.takeException(), isNull);
    },
  );

  test('picker cache cleanup failure does not block startup', () async {
    final List<String> recorded = <String>[];
    final AppBootstrapController controller = AppBootstrapController(
      _dependencies(
        pickerCache: () async => throw StateError('picker cache unavailable'),
        recordError:
            (String source, Object error, StackTrace stackTrace) async {
              recorded.add(source);
            },
      ),
    );
    addTearDown(controller.dispose);

    await controller.start();

    expect(controller.status, AppBootstrapStatus.ready);
    await controller.runDeferredSteps();
    expect(controller.completedSteps, contains(AppBootstrapStep.pickerCache));
    await Future<void>.delayed(Duration.zero);
    expect(recorded, contains('startup_picker_cache'));
  });

  test(
    'retry resumes at the failed critical step without repeating completed plugins',
    () async {
      var backgroundCalls = 0;
      var engineCalls = 0;
      var sessionCalls = 0;
      final AppBootstrapController controller = AppBootstrapController(
        _dependencies(
          audioBackground: () async {
            backgroundCalls += 1;
          },
          audioEngine: () async {
            engineCalls += 1;
            if (engineCalls == 1) {
              throw StateError('audio failed with token=secret');
            }
          },
          localSession: () async {
            sessionCalls += 1;
          },
        ),
      );
      addTearDown(controller.dispose);

      await controller.start();
      expect(controller.status, AppBootstrapStatus.failed);
      expect(controller.failure?.step, AppBootstrapStep.audioEngine);
      expect(controller.failure?.diagnosticCode, 'startup_audio_engine');

      await controller.retry();
      expect(controller.status, AppBootstrapStatus.ready);
      expect(backgroundCalls, 1);
      expect(engineCalls, 2);
      expect(sessionCalls, 1);
    },
  );

  test('retry after a timeout awaits the original native Future', () async {
    final Completer<void> background = Completer<void>();
    var backgroundCalls = 0;
    final AppBootstrapController controller = AppBootstrapController(
      _dependencies(
        audioBackground: () {
          backgroundCalls += 1;
          return background.future;
        },
        criticalTimeout: const Duration(milliseconds: 30),
      ),
    );
    addTearDown(controller.dispose);

    await controller.start();
    expect(controller.status, AppBootstrapStatus.failed);
    expect(controller.failure?.isTimeout, isTrue);

    final Future<void> retry = controller.retry();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(backgroundCalls, 1);
    background.complete();
    await retry;
    expect(controller.status, AppBootstrapStatus.ready);
    expect(backgroundCalls, 1);
  });

  testWidgets(
    'startup failure renders a safe diagnostic screen and retry recovers',
    (WidgetTester tester) async {
      var engineCalls = 0;
      await tester.pumpWidget(
        ResonanseBootstrap(
          dependencies: _dependencies(
            audioEngine: () async {
              engineCalls += 1;
              if (engineCalls == 1) {
                throw StateError('Bearer should-not-appear');
              }
            },
          ),
          readyBuilder: (_) => const MaterialApp(
            home: Scaffold(body: Center(child: Text('Приложение готово'))),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Не удалось запустить приложение'), findsOneWidget);
      expect(find.text('Код: startup_audio_engine'), findsOneWidget);
      expect(find.textContaining('should-not-appear'), findsNothing);

      await tester.tap(find.text('Повторить запуск'));
      await tester.pumpAndSettle();

      expect(find.text('Приложение готово'), findsOneWidget);
      expect(engineCalls, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
