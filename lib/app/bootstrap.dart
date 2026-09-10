import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'theme.dart';

enum AppBootstrapStatus { idle, running, ready, failed }

enum AppBootstrapStep {
  systemUi,
  deviceProfile,
  pickerCache,
  artworkCache,
  audioBackground,
  audioEngine,
  localSession,
}

extension AppBootstrapStepPresentation on AppBootstrapStep {
  String get label => switch (this) {
    AppBootstrapStep.systemUi => 'Настраиваем интерфейс',
    AppBootstrapStep.deviceProfile => 'Проверяем возможности устройства',
    AppBootstrapStep.pickerCache => 'Очищаем временные аудиофайлы',
    AppBootstrapStep.artworkCache => 'Проверяем кэш обложек',
    AppBootstrapStep.audioBackground => 'Подключаем фоновое аудио',
    AppBootstrapStep.audioEngine => 'Запускаем аудиосистему',
    AppBootstrapStep.localSession => 'Загружаем защищённую сессию',
  };

  String get diagnosticCode =>
      'startup_${name.replaceAllMapped(RegExp(r'[A-Z]'), (Match match) => '_${match.group(0)!.toLowerCase()}')}';
}

typedef BootstrapAction = Future<void> Function();
typedef BootstrapErrorRecorder =
    Future<void> Function(String source, Object error, StackTrace stackTrace);

@immutable
class AppBootstrapDependencies {
  const AppBootstrapDependencies({
    required this.configureSystemUi,
    required this.initializeDeviceProfile,
    required this.maintainPickerCache,
    required this.maintainArtworkCache,
    required this.initializeAudioBackground,
    required this.initializeAudioEngine,
    required this.loadLocalSession,
    required this.recordError,
    this.optionalStepTimeout = const Duration(seconds: 5),
    this.criticalStepTimeout = const Duration(seconds: 20),
  });

  final BootstrapAction configureSystemUi;
  final BootstrapAction initializeDeviceProfile;
  final BootstrapAction maintainPickerCache;
  final BootstrapAction maintainArtworkCache;
  final BootstrapAction initializeAudioBackground;
  final BootstrapAction initializeAudioEngine;
  final BootstrapAction loadLocalSession;
  final BootstrapErrorRecorder recordError;
  final Duration optionalStepTimeout;
  final Duration criticalStepTimeout;
}

@immutable
class AppBootstrapFailure {
  const AppBootstrapFailure({
    required this.step,
    required this.isTimeout,
    required this.attempt,
  });

  final AppBootstrapStep step;
  final bool isTimeout;
  final int attempt;

  String get diagnosticCode => step.diagnosticCode;

  String get userMessage => isTimeout
      ? '${step.label} занимает слишком много времени. '
            'Проверьте состояние устройства и попробуйте снова.'
      : 'Не удалось завершить этап «${step.label}». '
            'Подробности сохранены в локальном журнале ошибок.';
}

class _BootstrapStepDefinition {
  const _BootstrapStepDefinition({
    required this.step,
    required this.action,
    required this.optional,
    this.deferred = false,
  });

  final AppBootstrapStep step;
  final BootstrapAction action;
  final bool optional;

  /// Runs after the app is on screen ([AppBootstrapController.runDeferredSteps])
  /// instead of gating [AppBootstrapStatus.ready]. Only for optional
  /// maintenance whose result nothing on the first frame depends on.
  final bool deferred;
}

/// Runs startup as an observable, retry-safe state machine.
///
/// A timed-out native Future remains cached. Retry awaits that same Future
/// instead of starting a second plugin initialization concurrently. Completed
/// critical steps are never repeated during the current process lifetime.
class AppBootstrapController extends ChangeNotifier {
  AppBootstrapController(this.dependencies);

  final AppBootstrapDependencies dependencies;
  final Set<AppBootstrapStep> _completed = <AppBootstrapStep>{};
  final Map<AppBootstrapStep, Future<void>> _inFlight =
      <AppBootstrapStep, Future<void>>{};

  AppBootstrapStatus _status = AppBootstrapStatus.idle;
  AppBootstrapStep? _currentStep;
  AppBootstrapFailure? _failure;
  Future<void>? _runFuture;
  int _attempt = 0;
  bool _disposed = false;

  AppBootstrapStatus get status => _status;
  AppBootstrapStep? get currentStep => _currentStep;
  AppBootstrapFailure? get failure => _failure;
  int get attempt => _attempt;
  Set<AppBootstrapStep> get completedSteps =>
      Set<AppBootstrapStep>.unmodifiable(_completed);

  Future<void> start() {
    if (_status == AppBootstrapStatus.ready) return Future<void>.value();
    if (_runFuture != null) return _runFuture!;
    _attempt += 1;
    _status = AppBootstrapStatus.running;
    _failure = null;
    _notify();
    late final Future<void> tracked;
    tracked = _run().whenComplete(() {
      if (identical(_runFuture, tracked)) _runFuture = null;
    });
    _runFuture = tracked;
    return tracked;
  }

  Future<void> retry() {
    if (_status != AppBootstrapStatus.failed) return start();
    return start();
  }

  List<_BootstrapStepDefinition> get _steps => <_BootstrapStepDefinition>[
    _BootstrapStepDefinition(
      step: AppBootstrapStep.systemUi,
      action: dependencies.configureSystemUi,
      optional: true,
    ),
    _BootstrapStepDefinition(
      step: AppBootstrapStep.deviceProfile,
      action: dependencies.initializeDeviceProfile,
      optional: true,
    ),
    // Both cache reconciliations walk the filesystem. On slow storage they
    // pushed the first interactive frame back by the whole walk, for work the
    // first frame does not need: the picker cache only matters when a file is
    // picked, and covers repaint on their own once the artwork check finishes.
    _BootstrapStepDefinition(
      step: AppBootstrapStep.pickerCache,
      action: dependencies.maintainPickerCache,
      optional: true,
      deferred: true,
    ),
    _BootstrapStepDefinition(
      step: AppBootstrapStep.artworkCache,
      action: dependencies.maintainArtworkCache,
      optional: true,
      deferred: true,
    ),
    _BootstrapStepDefinition(
      step: AppBootstrapStep.audioBackground,
      action: dependencies.initializeAudioBackground,
      optional: false,
    ),
    _BootstrapStepDefinition(
      step: AppBootstrapStep.audioEngine,
      action: dependencies.initializeAudioEngine,
      optional: false,
    ),
    _BootstrapStepDefinition(
      step: AppBootstrapStep.localSession,
      action: dependencies.loadLocalSession,
      optional: false,
    ),
  ];

  Future<void> _run() async {
    for (final _BootstrapStepDefinition definition in _steps) {
      if (definition.deferred || _completed.contains(definition.step)) continue;
      _currentStep = definition.step;
      _notify();
      try {
        await _runStep(definition);
      } catch (error, stackTrace) {
        unawaited(
          dependencies
              .recordError(definition.step.diagnosticCode, error, stackTrace)
              .catchError((Object _) {}),
        );
        if (definition.optional) {
          // UI decoration and the low-memory profile can safely use defaults.
          _completed.add(definition.step);
          continue;
        }
        _failure = AppBootstrapFailure(
          step: definition.step,
          isTimeout: error is TimeoutException,
          attempt: _attempt,
        );
        _status = AppBootstrapStatus.failed;
        _notify();
        return;
      }
    }
    _currentStep = null;
    _failure = null;
    _status = AppBootstrapStatus.ready;
    _notify();
  }

  Future<void>? _deferredFuture;

  /// Runs the deferred maintenance steps. Call once the ready application has
  /// produced its first frame; no-op before [AppBootstrapStatus.ready] and on
  /// repeated calls. Failures are recorded like any optional step's.
  Future<void> runDeferredSteps() {
    if (_status != AppBootstrapStatus.ready) return Future<void>.value();
    return _deferredFuture ??= _runDeferred();
  }

  Future<void> _runDeferred() async {
    for (final _BootstrapStepDefinition definition in _steps) {
      if (!definition.deferred || _completed.contains(definition.step)) {
        continue;
      }
      try {
        await _runStep(definition);
      } catch (error, stackTrace) {
        unawaited(
          dependencies
              .recordError(definition.step.diagnosticCode, error, stackTrace)
              .catchError((Object _) {}),
        );
        _completed.add(definition.step);
      }
    }
  }

  Future<void> _runStep(_BootstrapStepDefinition definition) async {
    final Future<void> operation = _inFlight.putIfAbsent(
      definition.step,
      () => Future<void>.sync(definition.action),
    );
    try {
      await operation.timeout(
        definition.optional
            ? dependencies.optionalStepTimeout
            : dependencies.criticalStepTimeout,
      );
      _completed.add(definition.step);
      _inFlight.remove(definition.step);
    } on TimeoutException {
      // Keep the original Future. A retry observes its eventual completion and
      // never races a second native/plugin initialization against it.
      rethrow;
    } catch (_) {
      _inFlight.remove(definition.step);
      rethrow;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class ResonanseBootstrap extends StatefulWidget {
  const ResonanseBootstrap({
    required this.dependencies,
    required this.readyBuilder,
    super.key,
  });

  final AppBootstrapDependencies dependencies;
  final WidgetBuilder readyBuilder;

  @override
  State<ResonanseBootstrap> createState() => _ResonanseBootstrapState();
}

class _ResonanseBootstrapState extends State<ResonanseBootstrap> {
  late final AppBootstrapController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AppBootstrapController(widget.dependencies)
      ..addListener(_onChanged);
    unawaited(_controller.start());
  }

  bool _deferredScheduled = false;

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    if (_controller.status == AppBootstrapStatus.ready && !_deferredScheduled) {
      _deferredScheduled = true;
      // After the frame that shows the ready application, not before it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_controller.runDeferredSteps());
      });
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller.status == AppBootstrapStatus.ready) {
      return widget.readyBuilder(context);
    }
    return MaterialApp(
      title: 'Resonanse',
      locale: const Locale('ru'),
      supportedLocales: const <Locale>[Locale('ru')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildResonanseDarkTheme(),
      themeMode: ThemeMode.dark,
      debugShowCheckedModeBanner: false,
      home: _BootstrapScreen(controller: _controller),
    );
  }
}

class _BootstrapScreen extends StatelessWidget {
  const _BootstrapScreen({required this.controller});

  final AppBootstrapController controller;

  @override
  Widget build(BuildContext context) {
    final AppBootstrapFailure? failure = controller.failure;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 48,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Icon(
                      failure == null
                          ? Icons.graphic_eq_rounded
                          : Icons.error_outline_rounded,
                      size: 64,
                      color: failure == null
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(height: 24),
                    Text(
                      failure == null
                          ? 'Запускаем Resonanse'
                          : 'Не удалось запустить приложение',
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      failure?.userMessage ??
                          (controller.currentStep?.label ??
                              'Подготавливаем приложение'),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    if (failure == null)
                      const LinearProgressIndicator()
                    else ...<Widget>[
                      Text(
                        'Код: ${failure.diagnosticCode}',
                        style: Theme.of(context).textTheme.bodySmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: () => unawaited(controller.retry()),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Повторить запуск'),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Если ошибка повторяется, полностью закройте приложение, '
                        'откройте его снова и проверьте системную защиту устройства.',
                        style: Theme.of(context).textTheme.bodySmall,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
