import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';

import 'app_version.dart';
import 'error_log_service.dart';
import 'resonanse_api_client.dart';

class BackendStatus {
  const BackendStatus({
    required this.ok,
    required this.protocolVersion,
    required this.minSupportedProtocolVersion,
    required this.latestAppBuild,
    required this.minimumAppBuild,
    required this.serverTime,
    this.updateUrl,
    this.updateMessage,
    this.activeUsers = 0,
    this.activeRooms = 0,
    this.roomParticipants = 0,
    this.roomListeners = 0,
  });

  final bool ok;
  final int protocolVersion;
  final int minSupportedProtocolVersion;
  final String latestAppBuild;
  final String minimumAppBuild;
  final int serverTime;
  final String? updateUrl;
  final String? updateMessage;
  final int activeUsers;
  final int activeRooms;
  final int roomParticipants;
  final int roomListeners;

  bool get isProtocolSupported =>
      AppVersion.protocolVersion >= minSupportedProtocolVersion;

  bool get isAppOutdated =>
      AppVersion.buildNumberOf(AppVersion.build) <
      AppVersion.buildNumberOf(latestAppBuild);

  bool get isAppBuildSupported =>
      AppVersion.buildNumberOf(AppVersion.build) >=
      AppVersion.buildNumberOf(minimumAppBuild);

  bool get requiresUpdate => !isProtocolSupported || !isAppBuildSupported;

  factory BackendStatus.fromJson(Map<String, dynamic> json) {
    return BackendStatus(
      ok: json['ok'] as bool? ?? false,
      protocolVersion: (json['protocolVersion'] as num?)?.round() ?? 0,
      minSupportedProtocolVersion:
          (json['minSupportedProtocolVersion'] as num?)?.round() ?? 1,
      latestAppBuild: json['latestAppBuild']?.toString() ?? AppVersion.build,
      minimumAppBuild: json['minimumAppBuild']?.toString() ?? AppVersion.build,
      updateUrl: json['updateUrl']?.toString(),
      updateMessage: json['updateMessage']?.toString(),
      serverTime: (json['serverTime'] as num?)?.round() ?? 0,
      activeUsers: (json['activeUsers'] as num?)?.round() ?? 0,
      activeRooms: (json['activeRooms'] as num?)?.round() ?? 0,
      roomParticipants: (json['roomParticipants'] as num?)?.round() ?? 0,
      roomListeners: (json['roomListeners'] as num?)?.round() ?? 0,
    );
  }
}

enum BackendConnectionState { checking, connected, disconnected }

typedef BackendStatusLoader = Future<BackendStatus> Function();
typedef BackendStatusErrorReporter =
    Future<void> Function(Object error, StackTrace stackTrace);
typedef StatusJitterSource = double Function();

class BackendStatusService extends ChangeNotifier with WidgetsBindingObserver {
  BackendStatusService({
    BackendStatusLoader? loader,
    BackendStatusErrorReporter? errorReporter,
    this.checkInterval = const Duration(seconds: 15),
    this.failureRetryInterval = const Duration(seconds: 5),
    this.maxFailureRetryInterval = const Duration(seconds: 60),
    this.checkTimeout = const Duration(seconds: 20),
    this.resumeCheckCooldown = const Duration(seconds: 2),
    StatusJitterSource? jitterSource,
  }) : _loader = loader ?? _loadStatus,
       _errorReporter = errorReporter ?? _reportError,
       _jitterSource = jitterSource ?? Random.secure().nextDouble;

  final BackendStatusLoader _loader;
  final BackendStatusErrorReporter _errorReporter;
  final StatusJitterSource _jitterSource;
  final Duration checkInterval;
  final Duration failureRetryInterval;
  final Duration maxFailureRetryInterval;
  final Duration checkTimeout;
  final Duration resumeCheckCooldown;

  BackendStatus? _status;
  String? _error;
  bool _isChecking = false;
  bool _isUpdateNoticeDismissed = false;
  bool _isMonitoring = false;
  bool _outageReported = false;
  bool _hasCompletedCheck = false;
  bool _isForeground = true;
  int _consecutiveFailures = 0;
  Timer? _monitorTimer;
  Duration? _scheduledMonitorDelay;
  BackendConnectionState _connectionState = BackendConnectionState.checking;
  DateTime? _lastCheckedAt;
  DateTime? _lastConnectedAt;
  int? _latencyMs;

  BackendStatus? get status => _status;
  String? get error => _error;
  bool get isChecking => _isChecking;
  bool get isInitialCheck => !_hasCompletedCheck;
  bool get isConnected => _connectionState == BackendConnectionState.connected;
  BackendConnectionState get connectionState => _connectionState;
  DateTime? get lastCheckedAt => _lastCheckedAt;
  DateTime? get lastConnectedAt => _lastConnectedAt;
  int? get latencyMs => _latencyMs;
  bool get isReady => !(_status?.requiresUpdate ?? false);
  bool get shouldShowUpdateNotice =>
      (_status?.isAppOutdated ?? false) &&
      !(_status?.requiresUpdate ?? false) &&
      !_isUpdateNoticeDismissed;
  @visibleForTesting
  bool get hasScheduledMonitorCheck => _monitorTimer?.isActive ?? false;
  @visibleForTesting
  Duration? get scheduledMonitorDelay => _scheduledMonitorDelay;
  @visibleForTesting
  int get consecutiveFailures => _consecutiveFailures;

  void dismissUpdateNotice() {
    _isUpdateNoticeDismissed = true;
    notifyListeners();
  }

  void startMonitoring() {
    if (_isMonitoring) return;
    _isMonitoring = true;
    WidgetsBinding.instance.addObserver(this);
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    _isForeground = state == null || state == AppLifecycleState.resumed;
    if (_isForeground) unawaited(_runMonitoredCheck());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isForeground = true;
      _cancelMonitorTimer();
      ResonanseApiClient.resetResolved();
      final DateTime? lastChecked = _lastCheckedAt;
      final bool cooldownElapsed =
          lastChecked == null ||
          DateTime.now().difference(lastChecked) >= resumeCheckCooldown;
      if (_isMonitoring && cooldownElapsed) unawaited(_runMonitoredCheck());
    } else {
      _isForeground = false;
      _cancelMonitorTimer();
    }
  }

  Future<void> _runMonitoredCheck() async {
    await check();
    _scheduleNextCheck();
  }

  void _scheduleNextCheck() {
    _cancelMonitorTimer();
    if (!_isMonitoring || !_isForeground) return;

    final Duration baseDelay = _consecutiveFailures == 0
        ? checkInterval
        : _failureBackoffDelay();
    final double jitterMultiplier = 0.9 + (_jitterSource() * 0.2);
    final Duration delay = Duration(
      milliseconds: max(
        1,
        (baseDelay.inMilliseconds * jitterMultiplier).round(),
      ),
    );
    _scheduledMonitorDelay = delay;
    _monitorTimer = Timer(delay, () => unawaited(_runMonitoredCheck()));
  }

  Duration _failureBackoffDelay() {
    final int exponent = min(_consecutiveFailures - 1, 10);
    final int multiplier = 1 << exponent;
    final int milliseconds = min(
      failureRetryInterval.inMilliseconds * multiplier,
      maxFailureRetryInterval.inMilliseconds,
    );
    return Duration(milliseconds: milliseconds);
  }

  void _cancelMonitorTimer() {
    _monitorTimer?.cancel();
    _monitorTimer = null;
    _scheduledMonitorDelay = null;
  }

  Future<void> check() async {
    if (_isChecking) return;

    final Stopwatch stopwatch = Stopwatch()..start();
    _isChecking = true;
    if (!_hasCompletedCheck) {
      _connectionState = BackendConnectionState.checking;
    }
    _notifyIfChanged();

    try {
      final BackendStatus status = await _loader().timeout(checkTimeout);
      if (!status.ok || status.protocolVersion <= 0 || status.serverTime <= 0) {
        throw const FormatException('Invalid backend status response');
      }

      final BackendStatus? previousStatus = _status;
      _status = status;
      stopwatch.stop();
      _latencyMs = stopwatch.elapsedMilliseconds;
      _connectionState = BackendConnectionState.connected;
      _consecutiveFailures = 0;
      _lastConnectedAt = DateTime.now();
      _error = null;
      _outageReported = false;
      if (previousStatus == null ||
          previousStatus.latestAppBuild != status.latestAppBuild ||
          previousStatus.minimumAppBuild != status.minimumAppBuild ||
          previousStatus.minSupportedProtocolVersion !=
              status.minSupportedProtocolVersion) {
        _isUpdateNoticeDismissed = false;
      }

      if (status.requiresUpdate) {
        _error =
            'Эта сборка больше не поддерживается сервером. Обновите приложение.';
      }
    } catch (e, stackTrace) {
      stopwatch.stop();
      _latencyMs = null;
      _connectionState = BackendConnectionState.disconnected;
      _consecutiveFailures += 1;
      _error = 'Не удалось проверить состояние сервера';
      // A previously discovered LAN address may no longer be valid after a
      // network change. Let the next heartbeat resolve the backend again.
      ResonanseApiClient.resetResolved();
      if (!_outageReported) {
        _outageReported = true;
        await _errorReporter(e, stackTrace);
      }
    } finally {
      _lastCheckedAt = DateTime.now();
      _hasCompletedCheck = true;
      _isChecking = false;
      _notifyIfChanged();
    }
  }

  /// Notifies only when something a listener can observe actually changed.
  ///
  /// The heartbeat runs every 15 s and used to notify twice per check
  /// unconditionally. Each notification makes main.dart's listener push the
  /// connection flag into CatalogService and AuthService, and a `true` flag
  /// triggers a pending-sync flush in both — i.e. two network flush attempts
  /// every 15 s even when nothing moved. `lastCheckedAt` and `latencyMs` are
  /// deliberately excluded: no UI renders them continuously, and including them
  /// would make every heartbeat a change by definition.
  void _notifyIfChanged() {
    final String signature = <String>[
      _connectionState.name,
      _isChecking.toString(),
      _hasCompletedCheck.toString(),
      _error ?? '',
      _isUpdateNoticeDismissed.toString(),
      _consecutiveFailures.toString(),
      _status?.latestAppBuild.toString() ?? '',
      _status?.minimumAppBuild.toString() ?? '',
      _status?.minSupportedProtocolVersion.toString() ?? '',
      _status?.protocolVersion.toString() ?? '',
      _status?.updateUrl ?? '',
    ].join('|');
    if (signature == _notifiedSignature) return;
    _notifiedSignature = signature;
    notifyListeners();
  }

  String? _notifiedSignature;

  static Future<BackendStatus> _loadStatus() async {
    final response = await ResonanseApiClient.get('/status');
    if (response.statusCode != 200) {
      throw Exception('Status HTTP ${response.statusCode}');
    }
    final Map<String, dynamic> json =
        jsonDecode(response.body) as Map<String, dynamic>;
    return BackendStatus.fromJson(json);
  }

  static Future<void> _reportError(Object error, StackTrace stackTrace) =>
      ErrorLogService.record('BackendStatusService.check', error, stackTrace);

  @override
  void dispose() {
    _isMonitoring = false;
    _cancelMonitorTimer();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
