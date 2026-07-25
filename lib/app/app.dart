import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/utils/auth_service.dart';
import '../core/utils/backend_status_service.dart';
import '../core/utils/user_utils.dart';
import 'home_screen.dart';
import 'theme.dart';

class ResonanseApp extends StatelessWidget {
  const ResonanseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Resonanse',
      theme: buildResonanseDarkTheme(),
      themeMode: ThemeMode.dark,
      debugShowCheckedModeBanner: false,
      home: const BackendStatusGate(),
    );
  }
}

class BackendStatusGate extends StatelessWidget {
  const BackendStatusGate({super.key});

  static const MethodChannel _externalLinks = MethodChannel(
    'com.resonanse.app/external_links',
  );

  Future<void> _openUpdateSource(BuildContext context, String? rawUrl) async {
    final Uri? uri = rawUrl == null ? null : Uri.tryParse(rawUrl);
    if (uri == null || uri.scheme != 'https') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ссылка на обновление пока недоступна')),
      );
      return;
    }
    bool opened = false;
    try {
      opened =
          await _externalLinks.invokeMethod<bool>(
            'openHttpsUrl',
            <String, String>{'url': uri.toString()},
          ) ??
          false;
    } on PlatformException {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть ссылку')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<BackendStatusService>(
      builder: (BuildContext context, BackendStatusService service, Widget? child) {
        final BackendStatus? status = service.status;
        if (service.isChecking && status == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (status != null && status.requiresUpdate) {
          return Scaffold(
            body: SafeArea(
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) =>
                    SingleChildScrollView(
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

class _UsernameGateState extends State<UsernameGate> {
  bool _isLoading = true;
  String? _username;
  bool _authFailed = false;
  AuthenticationResult? _authError;
  bool _authInFlight = false;

  @override
  void initState() {
    super.initState();
    _checkUser();
  }

  Future<void> _checkUser() async {
    String? username = await getUsername();
    final String? nickname = await getNickname();

    // Миграция: если нет username, но есть nickname - используем userId
    if ((username == null || username.isEmpty) &&
        nickname != null &&
        nickname.isNotEmpty) {
      final String userId = await getUserId();
      // Используем userId как временный username
      username = userId.replaceAll('user_', 'user');
      await setUsername(username);
    }

    if (!mounted) return;
    _username = username;
    if (username != null && username.isNotEmpty) {
      await _authenticateAndProceed();
    } else if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _authenticateAndProceed() async {
    if (_authInFlight) return;
    _authInFlight = true;
    setState(() {
      _isLoading = true;
      _authFailed = false;
      _authError = null;
    });

    final String userId = await getUserId();

    final AuthenticationResult result = await AuthService.instance.authenticate(
      userId,
    );
    if (!mounted) {
      _authInFlight = false;
      return;
    }

    if (result == AuthenticationResult.usernameTaken) {
      await clearUsername();
      if (!mounted) return;
      setState(() {
        _username = null;
        _isLoading = false;
        _authError = result;
      });
      _authInFlight = false;
      return;
    }

    if (result != AuthenticationResult.success) {
      setState(() {
        _isLoading = false;
        _authFailed = true;
        _authError = result;
      });
      _authInFlight = false;
      return;
    }

    setState(() => _isLoading = false);
    _authInFlight = false;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_authFailed) {
      return Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) =>
                SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight - 48,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Icon(Icons.cloud_off_rounded, size: 56),
                        const SizedBox(height: 20),
                        Text(
                          _authError == AuthenticationResult.profileSyncFailed
                              ? 'Профиль не синхронизирован'
                              : 'Нет подключения к серверу',
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _authError == AuthenticationResult.profileSyncFailed
                              ? 'Авторизация выполнена, но сервер не сохранил профиль. Попробуйте ещё раз.'
                              : 'Не удалось авторизоваться. Проверьте подключение к серверу.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: _authenticateAndProceed,
                          child: const Text('Попробовать снова'),
                        ),
                      ],
                    ),
                  ),
                ),
          ),
        ),
      );
    }

    if (_username == null || _username!.isEmpty) {
      return UsernameSetupScreen(
        initialError: _authError == AuthenticationResult.usernameTaken
            ? 'Это имя пользователя уже занято'
            : null,
        onCompleted: (String username) {
          setState(() {
            _username = username;
          });
          _authenticateAndProceed();
        },
      );
    }

    return const HomeScreen();
  }
}

class UsernameSetupScreen extends StatefulWidget {
  const UsernameSetupScreen({
    super.key,
    required this.onCompleted,
    this.initialError,
  });

  final ValueChanged<String> onCompleted;
  final String? initialError;

  @override
  State<UsernameSetupScreen> createState() => _UsernameSetupScreenState();
}

class _UsernameSetupScreenState extends State<UsernameSetupScreen> {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _nicknameController = TextEditingController();
  bool _isSaving = false;
  String? _usernameError;

  @override
  void initState() {
    super.initState();
    _usernameError = widget.initialError;
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _nicknameController.dispose();
    super.dispose();
  }

  void _validateUsername(String value) {
    final String normalized = normalizeUsername(value);
    if (normalized.isEmpty) {
      setState(() {
        _usernameError = 'Имя пользователя не может быть пустым';
      });
      return;
    }
    if (!isValidUsername(normalized)) {
      setState(() {
        _usernameError = 'Только латиница, цифры и _ (4-32 символа)';
      });
      return;
    }
    setState(() {
      _usernameError = null;
    });
  }

  Future<void> _save() async {
    final String username = normalizeUsername(_usernameController.text);
    final String nickname = _nicknameController.text.trim();

    if (username.isEmpty) {
      setState(() {
        _usernameError = 'Имя пользователя не может быть пустым';
      });
      return;
    }

    if (!isValidUsername(username)) {
      setState(() {
        _usernameError = 'Только латиница, цифры и _ (4-32 символа)';
      });
      return;
    }

    setState(() {
      _isSaving = true;
    });

    await setUsername(username);
    if (nickname.isNotEmpty) {
      await setNickname(nickname);
    }

    if (!mounted) return;

    widget.onCompleted(username);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  24,
                  24,
                  24,
                  24 + MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: constraints.maxHeight - 48,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        'Добро пожаловать',
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Создайте свой профиль',
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 48),
                      TextField(
                        controller: _usernameController,
                        maxLength: 32,
                        onChanged: _validateUsername,
                        decoration: InputDecoration(
                          labelText: 'Имя пользователя',
                          hintText: 'username',
                          prefixText: '@',
                          errorText: _usernameError,
                          helperText: 'Уникальный идентификатор',
                          counterText: '',
                        ),
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: _nicknameController,
                        maxLength: 30,
                        decoration: const InputDecoration(
                          labelText: 'Отображаемое имя',
                          hintText: 'Ваш никнейм',
                          helperText: 'Может содержать любые символы',
                          counterText: '',
                        ),
                      ),
                      const SizedBox(height: 24),
                      FilledButton(
                        onPressed: _isSaving || _usernameError != null
                            ? null
                            : _save,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 52),
                          textStyle: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(_isSaving ? 'Сохранение...' : 'Продолжить'),
                      ),
                    ],
                  ),
                ),
              ),
        ),
      ),
    );
  }
}
