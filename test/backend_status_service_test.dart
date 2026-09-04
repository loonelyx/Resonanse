import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/backend_status_service.dart';

BackendStatus _healthyStatus() => BackendStatus(
  ok: true,
  protocolVersion: 1,
  minSupportedProtocolVersion: 1,
  latestAppBuild: '1.0.0+6',
  minimumAppBuild: '1.0.0+1',
  serverTime: DateTime.now().millisecondsSinceEpoch,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('successful heartbeat marks the server as connected', () async {
    final BackendStatusService service = BackendStatusService(
      loader: () async => _healthyStatus(),
      errorReporter: (_, _) async {},
    );

    await service.check();

    expect(service.isConnected, isTrue);
    expect(service.connectionState, BackendConnectionState.connected);
    expect(service.lastCheckedAt, isNotNull);
    expect(service.lastConnectedAt, isNotNull);
    expect(service.latencyMs, isNotNull);
    expect(service.error, isNull);
    service.dispose();
  });

  test('a failed heartbeat invalidates a previous connected state', () async {
    var shouldFail = false;
    final BackendStatusService service = BackendStatusService(
      loader: () async {
        if (shouldFail) throw Exception('server stopped');
        return _healthyStatus();
      },
      errorReporter: (_, _) async {},
    );

    await service.check();
    shouldFail = true;
    await service.check();

    expect(service.isConnected, isFalse);
    expect(service.connectionState, BackendConnectionState.disconnected);
    expect(service.latencyMs, isNull);
    expect(service.error, isNotNull);
    service.dispose();
  });

  test('an invalid status payload is never treated as connected', () async {
    final BackendStatusService service = BackendStatusService(
      loader: () async => BackendStatus(
        ok: false,
        protocolVersion: 0,
        minSupportedProtocolVersion: 1,
        latestAppBuild: '1.0.0+6',
        minimumAppBuild: '1.0.0+1',
        serverTime: 0,
      ),
      errorReporter: (_, _) async {},
    );

    await service.check();

    expect(service.isConnected, isFalse);
    expect(service.connectionState, BackendConnectionState.disconnected);
    service.dispose();
  });

  test('retries do not return a known outage to initial-check UI', () async {
    final Completer<BackendStatus> retry = Completer<BackendStatus>();
    var attempt = 0;
    final BackendStatusService service = BackendStatusService(
      loader: () {
        attempt += 1;
        if (attempt == 1) return Future<BackendStatus>.error('offline');
        return retry.future;
      },
      errorReporter: (_, _) async {},
    );

    await service.check();
    expect(service.isInitialCheck, isFalse);
    expect(service.isConnected, isFalse);

    final Future<void> pendingRetry = service.check();
    expect(service.isChecking, isTrue);
    expect(service.isInitialCheck, isFalse);
    expect(service.isConnected, isFalse);

    retry.complete(_healthyStatus());
    await pendingRetry;
    service.dispose();
  });

  test('status payload includes live usage counters', () {
    final BackendStatus status = BackendStatus.fromJson(<String, dynamic>{
      'ok': true,
      'protocolVersion': 1,
      'minSupportedProtocolVersion': 1,
      'latestAppBuild': '1.0.0+6',
      'minimumAppBuild': '1.0.0+1',
      'serverTime': DateTime.now().millisecondsSinceEpoch,
      'activeUsers': 14,
      'activeRooms': 3,
      'roomParticipants': 8,
      'roomListeners': 6,
    });

    expect(status.activeUsers, 14);
    expect(status.activeRooms, 3);
    expect(status.roomParticipants, 8);
    expect(status.roomListeners, 6);
  });

  test(
    'monitor pauses in background and checks immediately on resume',
    () async {
      var checks = 0;
      final BackendStatusService service = BackendStatusService(
        loader: () async {
          checks += 1;
          return _healthyStatus();
        },
        errorReporter: (_, _) async {},
        checkInterval: const Duration(minutes: 1),
        resumeCheckCooldown: Duration.zero,
        jitterSource: () => 0.5,
      );

      service.startMonitoring();
      await Future<void>.delayed(Duration.zero);
      expect(checks, 1);
      expect(service.hasScheduledMonitorCheck, isTrue);
      expect(service.scheduledMonitorDelay, const Duration(minutes: 1));

      service.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(service.hasScheduledMonitorCheck, isFalse);

      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(checks, 2);
      expect(service.hasScheduledMonitorCheck, isTrue);
      service.dispose();
    },
  );

  test('monitor failures use capped exponential backoff', () async {
    final BackendStatusService service = BackendStatusService(
      loader: () async => throw StateError('offline'),
      errorReporter: (_, _) async {},
      failureRetryInterval: const Duration(seconds: 5),
      maxFailureRetryInterval: const Duration(seconds: 12),
      resumeCheckCooldown: Duration.zero,
      jitterSource: () => 0.5,
    );

    service.startMonitoring();
    await Future<void>.delayed(Duration.zero);
    expect(service.consecutiveFailures, 1);
    expect(service.scheduledMonitorDelay, const Duration(seconds: 5));

    await service.check();
    expect(service.consecutiveFailures, 2);
    service.didChangeAppLifecycleState(AppLifecycleState.paused);
    service.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(service.consecutiveFailures, 3);
    expect(service.scheduledMonitorDelay, const Duration(seconds: 12));
    service.dispose();
  });
}
