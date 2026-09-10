import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import '../core/audio/audio_player_service.dart';
import '../core/utils/auth_service.dart';
import '../core/utils/backend_status_service.dart';
import '../core/utils/device_performance_service.dart';
import '../core/utils/external_link_service.dart';
import '../features/auth/account_onboarding_screen.dart';
import '../features/library/library_controller.dart';
import '../features/rooms/room_controller.dart';
import '../shared/widgets/shader_background.dart';
import 'home_screen.dart';
import 'theme.dart';
import '../shared/widgets/resonanse_toast.dart';

class ResonanseApp extends StatefulWidget {
  const ResonanseApp({super.key});

  @override
  State<ResonanseApp> createState() => _ResonanseAppState();
}

class _ResonanseAppState extends State<ResonanseApp>
    with WidgetsBindingObserver {
  RoomController? _roomController;
  // Owns the palette of the single app-level shader; HomeScreen writes to it
  // through ShaderBackgroundScope instead of painting a second shader.
  final ShaderBackgroundController _shaderController =
      ShaderBackgroundController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _roomController ??= context.read<RoomController>();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(_roomController?.shutdown());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_roomController?.shutdown());
    _shaderController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ShaderBackgroundScope(
      controller: _shaderController,
      child: MaterialApp(
        title: 'Resonanse',
        locale: const Locale('ru'),
        supportedLocales: const <Locale>[Locale('ru')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildResonanseDarkTheme(),
        themeMode: ThemeMode.dark,
        scrollBehavior: const _ResonanseScrollBehavior(),
        debugShowCheckedModeBanner: false,
        builder: (BuildContext context, Widget? child) {
          // Every touch anywhere in the app is the signal for the fastest
          // display mode; after a few idle seconds the window returns to
          // 60 Hz (see DevicePerformanceService.noteUserInteraction).
          // Translucent: observes, never consumes.
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) =>
                DevicePerformanceService.noteUserInteraction(),
            onPointerMove: (_) =>
                DevicePerformanceService.noteUserInteraction(),
            onPointerSignal: (_) =>
                DevicePerformanceService.noteUserInteraction(),
            // The only full-screen shader in the app. It sits beneath the
            // Navigator, so Home, the translucent full player and the search
            // overlay all composite over this same instance.
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[const DefaultShaderBackground(), ?child],
            ),
          );
        },
        home: const BackendStatusGate(),
      ),
    );
  }
}

/// Use the same elastic motion throughout the app and remove Android's
/// stretching overscroll indicator. The latter temporarily scales/repaints
/// blurred surfaces while a finger pulls beyond an edge.
class _ResonanseScrollBehavior extends MaterialScrollBehavior {
  const _ResonanseScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const BouncingScrollPhysics();
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

class BackendStatusGate extends StatelessWidget {
  const BackendStatusGate({super.key});

  Future<void> _openUpdateSource(BuildContext context, String? rawUrl) async {
    if (rawUrl == null || !rawUrl.startsWith('https://')) {
      showResonanseToast(context, 'Ссылка на обновление пока недоступна');
      return;
    }
    final bool opened = await ExternalLinkService.openHttpsUrl(rawUrl);
    if (!opened && context.mounted) {
      showResonanseToast(context, 'Не удалось открыть ссылку');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<BackendStatusService>(
      builder: (BuildContext context, BackendStatusService service, Widget? child) {
        final BackendStatus? status = service.status;
        if (status != null && status.requiresUpdate) {
          return Scaffold(
            body: SafeArea(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) =>
                    SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.all(24),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight - 48,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const Icon(Icons.system_update_rounded, size: 56),
                            const SizedBox(height: 20),
                            Text(
                              'Нужно обновить приложение',
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.bold),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              status.updateMessage ??
                                  service.error ??
                                  'Эта сборка несовместима с текущим сервером.',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 24),
                            if (status.updateUrl != null) ...<Widget>[
                              FilledButton.icon(
                                onPressed: () => _openUpdateSource(
                                  context,
                                  status.updateUrl,
                                ),
                                icon: const Icon(Icons.telegram_rounded),
                                label: const Text('Открыть канал Resonanse'),
                              ),
                              const SizedBox(height: 12),
                            ],
                            FilledButton(
                              onPressed: service.check,
                              child: const Text('Проверить снова'),
                            ),
                          ],
                        ),
                      ),
                    ),
              ),
            ),
          );
        }

        final Widget content = child ?? const UsernameGate();
        if (status != null && service.shouldShowUpdateNotice) {
          return Stack(
            children: <Widget>[
              content,
              Positioned(
                left: 16,
                right: 16,
                top: MediaQueryData.fromView(View.of(context)).padding.top + 12,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        const Icon(Icons.system_update_rounded, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            status.updateMessage ??
                                'Доступна новая сборка ${status.latestAppBuild}',
                            style: Theme.of(context).textTheme.bodyMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (status.updateUrl != null)
                          IconButton(
                            tooltip: 'Открыть канал Resonanse',
                            onPressed: () =>
                                _openUpdateSource(context, status.updateUrl),
                            icon: const Icon(Icons.telegram_rounded),
                          ),
                        IconButton(
                          tooltip: 'Напомнить позже',
                          onPressed: service.dismissUpdateNotice,
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        return content;
      },
      child: const UsernameGate(),
    );
  }
}

class UsernameGate extends StatefulWidget {
  const UsernameGate({super.key});

  @override
  State<UsernameGate> createState() => _UsernameGateState();
}

enum _AccountGateState { loading, onboarding, authenticated }

class _UsernameGateState extends State<UsernameGate>
    with WidgetsBindingObserver {
  _AccountGateState _state = _AccountGateState.loading;
  AccountOnboardingMode _onboardingMode = AccountOnboardingMode.signUpDetails;
  String? _message;
  bool _checkInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (AuthService.instance.hasSavedSession) {
      // Local features do not depend on a live backend. Enter immediately and
      // validate the server session in the background when possible.
      _state = _AccountGateState.authenticated;
    }
    unawaited(_resumeSession());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_resumeSession());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _resumeSession() async {
    if (_checkInFlight) return;
    _checkInFlight = true;
    final LibraryController libraryController = context
        .read<LibraryController>();
    final bool canEnterOffline = AuthService.instance.hasSavedSession;
    if (!canEnterOffline) {
      setState(() {
        _state = _AccountGateState.loading;
        _message = null;
      });
    }

    final AuthenticationResult result = await AuthService.instance
        .resumeSession();
    if (!mounted) {
      _checkInFlight = false;
      return;
    }
    final bool authenticated =
        result == AuthenticationResult.success ||
        (result == AuthenticationResult.unavailable &&
            AuthService.instance.hasSavedSession);
    if (!authenticated) {
      await AudioPlayerService.instance.stop();
    }
    await libraryController.switchAccount(
      authenticated ? AuthService.instance.accountId : null,
    );
    if (!mounted) {
      _checkInFlight = false;
      return;
    }
    _checkInFlight = false;
    setState(() {
      if (authenticated) {
        _state = _AccountGateState.authenticated;
        return;
      }

      _state = _AccountGateState.onboarding;
      _onboardingMode =
          (AuthService.instance.rememberedUsername?.isNotEmpty ?? false)
          ? AccountOnboardingMode.login
          : AccountOnboardingMode.signUpDetails;
      _message = AuthService.instance.lastErrorMessage;
    });
  }

  void _onAuthenticated() {
    unawaited(_activateAuthenticatedAccount());
  }

  Future<void> _activateAuthenticatedAccount() async {
    if (!mounted) return;
    await context.read<LibraryController>().switchAccount(
      AuthService.instance.accountId,
    );
    if (!mounted) return;
    setState(() {
      _state = _AccountGateState.authenticated;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_state == _AccountGateState.loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_state == _AccountGateState.onboarding) {
      return AccountOnboardingScreen(
        key: ValueKey<AccountOnboardingMode>(_onboardingMode),
        initialMode: _onboardingMode,
        initialUsername: AuthService.instance.rememberedUsername,
        initialMessage: _message,
        onAuthenticated: _onAuthenticated,
      );
    }
    return const HomeScreen();
  }
}
