import 'package:flutter/material.dart';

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
      home: const UsernameGate(),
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

  @override
  void initState() {
    super.initState();
    _checkUser();
  }

  Future<void> _checkUser() async {
    String? username = await getUsername();
    final String? nickname = await getNickname();

    // Миграция: если нет username, но есть nickname - используем userId
    if ((username == null || username.isEmpty) && nickname != null && nickname.isNotEmpty) {
      final String userId = await getUserId();
      // Используем userId как временный username
      username = userId.replaceAll('user_', 'user');
      await setUsername(username);
    }

    if (!mounted) return;
    setState(() {
      _username = username;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_username == null || _username!.isEmpty) {
      return const UsernameSetupScreen();
    }
    return const HomeScreen();
  }
}

class UsernameSetupScreen extends StatefulWidget {
  const UsernameSetupScreen({super.key});

  @override
  State<UsernameSetupScreen> createState() => _UsernameSetupScreenState();
}

class _UsernameSetupScreenState extends State<UsernameSetupScreen> {
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _nicknameController = TextEditingController();
  bool _isSaving = false;
  String? _usernameError;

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
        _usernameError = 'Только латиница, цифры и _ (3-20 символов)';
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
        _usernameError = 'Только латиница, цифры и _ (3-20 символов)';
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

    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const HomeScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                'Добро пожаловать',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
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
                maxLength: 20,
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
    );
  }
}
