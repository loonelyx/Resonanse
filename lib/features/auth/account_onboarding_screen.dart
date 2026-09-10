import 'package:flutter/material.dart';

import '../../core/utils/api_config.dart';
import '../../core/utils/auth_service.dart';
import '../../core/utils/external_link_service.dart';
import '../../core/utils/performance_mode_service.dart';
import '../../core/utils/user_utils.dart';
import '../../core/validation/username_validator.dart';
import '../../shared/widgets/resonanse_toast.dart';

enum AccountOnboardingMode { signUpDetails, signUpPassword, login }

typedef SignUpCallback =
    Future<AuthenticationResult> Function(
      String username,
      String nickname,
      String password,
    );
typedef LoginCallback =
    Future<AuthenticationResult> Function(String username, String password);

/// Owns every controller used by registration and login. Switching steps
/// therefore never destroys the username or nickname the user entered.
class AccountOnboardingScreen extends StatefulWidget {
  const AccountOnboardingScreen({
    required this.onAuthenticated,
    this.initialMode = AccountOnboardingMode.signUpDetails,
    this.initialUsername,
    this.initialMessage,
    this.signUp,
    this.login,
    super.key,
  });

  final VoidCallback onAuthenticated;
  final AccountOnboardingMode initialMode;
  final String? initialUsername;
  final String? initialMessage;
  final SignUpCallback? signUp;
  final LoginCallback? login;

  @override
  State<AccountOnboardingScreen> createState() =>
      _AccountOnboardingScreenState();
}

class _AccountOnboardingScreenState extends State<AccountOnboardingScreen> {
  late final TextEditingController _usernameController;
  final TextEditingController _nicknameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _repeatPasswordController =
      TextEditingController();

  late AccountOnboardingMode _mode;
  bool _isSubmitting = false;
  bool _obscurePassword = true;
  bool _obscureRepeatPassword = true;
  bool _policyAccepted = false;
  String? _usernameError;
  String? _nicknameError;
  String? _passwordError;
  String? _repeatPasswordError;
  String? _requestError;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _requestError = widget.initialMessage;
    _usernameController = TextEditingController(
      text: widget.initialUsername ?? '',
    );
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _nicknameController.dispose();
    _passwordController.dispose();
    _repeatPasswordController.dispose();
    super.dispose();
  }

  String get _username => normalizeUsername(_usernameController.text);

  void _changeMode(AccountOnboardingMode mode, {bool keepPassword = false}) {
    if (_isSubmitting) return;
    setState(() {
      _mode = mode;
      _usernameError = null;
      _nicknameError = null;
      _passwordError = null;
      _repeatPasswordError = null;
      _requestError = null;
      if (!keepPassword) {
        _passwordController.clear();
        _repeatPasswordController.clear();
      }
    });
  }

  void _validateUsername(String value) {
    final String? error = UsernameValidator.validateSync(
      normalizeUsername(value),
    );
    if (error != _usernameError) setState(() => _usernameError = error);
  }

  bool _validateDetails() {
    final String? usernameError = UsernameValidator.validateSync(_username);
    final String nickname = _nicknameController.text.trim();
    final String? nicknameError = nickname.isEmpty
        ? 'Введите отображаемое имя'
        : nickname.length > 30
        ? 'Максимум 30 символов'
        : null;
    setState(() {
      _usernameError = usernameError;
      _nicknameError = nicknameError;
      _requestError = null;
    });
    return usernameError == null && nicknameError == null;
  }

  bool _validatePasswordPair() {
    final String password = _passwordController.text;
    final String repeat = _repeatPasswordController.text;
    final String? passwordError = password.length < 8
        ? 'Минимум 8 символов'
        : password.length > 128
        ? 'Максимум 128 символов'
        : null;
    final String? repeatError = repeat.isEmpty
        ? 'Повторите пароль'
        : repeat != password
        ? 'Пароли не совпадают'
        : null;
    setState(() {
      _passwordError = passwordError;
      _repeatPasswordError = repeatError;
      _requestError = null;
    });
    return passwordError == null && repeatError == null;
  }

  void _continueSignUp() {
    if (!_validateDetails()) return;
    _usernameController.text = _username;
    _changeMode(AccountOnboardingMode.signUpPassword, keepPassword: true);
  }

  Future<void> _submitSignUp() async {
    if (!_validatePasswordPair()) return;
    if (!_policyAccepted) {
      setState(() {
        _requestError =
            'Примите политику конфиденциальности и условия использования';
      });
      return;
    }
    setState(() => _isSubmitting = true);
    final AuthenticationResult result =
        await (widget.signUp?.call(
              _username,
              _nicknameController.text.trim(),
              _passwordController.text,
            ) ??
            AuthService.instance.signUp(
              _username,
              _nicknameController.text.trim(),
              _passwordController.text,
              policyAccepted: _policyAccepted,
            ));
    if (!mounted) return;
    if (result == AuthenticationResult.success) {
      widget.onAuthenticated();
      return;
    }
    setState(() {
      _isSubmitting = false;
      if (result == AuthenticationResult.usernameTaken) {
        _mode = AccountOnboardingMode.signUpDetails;
        _usernameError = 'Это имя пользователя уже занято';
        _requestError = null;
      } else {
        _requestError = _messageFor(result);
      }
    });
  }

  Future<void> _openGovernanceDocument(String document) async {
    final String base = apiBaseUrl.endsWith('/')
        ? apiBaseUrl.substring(0, apiBaseUrl.length - 1)
        : apiBaseUrl;
    final bool opened = await ExternalLinkService.openHttpsUrl(
      '$base/governance/$document',
    );
    if (!opened && mounted) {
      showResonanseToast(
        context,
        'Не удалось открыть документ. Проверьте подключение.',
      );
    }
  }

  Future<void> _submitLogin() async {
    final String username = _username;
    final String password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() {
        _usernameError = username.isEmpty ? 'Введите имя пользователя' : null;
        _passwordError = password.isEmpty ? 'Введите пароль' : null;
      });
      return;
    }
    setState(() {
      _isSubmitting = true;
      _usernameError = null;
      _passwordError = null;
      _requestError = null;
    });
    final AuthenticationResult result =
        await (widget.login?.call(username, password) ??
            AuthService.instance.login(username, password));
    if (!mounted) return;
    if (result == AuthenticationResult.success) {
      widget.onAuthenticated();
      return;
    }
    setState(() {
      _isSubmitting = false;
      _requestError = _messageFor(result);
    });
  }

  String _messageFor(AuthenticationResult result) {
    final String? serverMessage = AuthService.instance.lastErrorMessage;
    if (serverMessage != null && serverMessage.isNotEmpty) return serverMessage;
    switch (result) {
      case AuthenticationResult.invalidCredentials:
        return 'Неверное имя пользователя или пароль';
      case AuthenticationResult.usernameTaken:
        return 'Это имя пользователя уже занято';
      case AuthenticationResult.unavailable:
        return 'Не удалось подключиться к серверу';
      case AuthenticationResult.noSession:
        return 'Сессия истекла. Войдите снова';
      case AuthenticationResult.rejected:
        return 'Сервер отклонил запрос. Проверьте введённые данные';
      case AuthenticationResult.success:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  24,
                  24,
                  24,
                  24 + MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: (constraints.maxHeight - 48).clamp(
                      0,
                      double.infinity,
                    ),
                  ),
                  child: AutofillGroup(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildHeader(context),
                        const SizedBox(height: 36),
                        if (_mode == AccountOnboardingMode.signUpDetails)
                          _buildSignUpDetails()
                        else if (_mode == AccountOnboardingMode.signUpPassword)
                          _buildSignUpPassword()
                        else
                          _buildLogin(),
                      ],
                    ),
                  ),
                ),
              ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final bool showBrandLogo = _mode == AccountOnboardingMode.signUpDetails;
    final int brandLogoDecodeExtent =
        (256 * MediaQuery.devicePixelRatioOf(context)).round();
    final (String title, String? subtitle, IconData? icon) = switch (_mode) {
      AccountOnboardingMode.signUpDetails => ('Добро пожаловать', null, null),
      AccountOnboardingMode.signUpPassword => (
        'Придумайте пароль',
        'Он понадобится для входа после переустановки',
        Icons.lock_outline_rounded,
      ),
      AccountOnboardingMode.login => (
        'С возвращением',
        'Войдите в свой аккаунт Resonanse',
        Icons.login_rounded,
      ),
    };
    return Column(
      children: <Widget>[
        if (showBrandLogo)
          Opacity(
            opacity: 0.84,
            child: Image.asset(
              'assets/icon/rooms_empty_logo.png',
              key: const Key('auth_brand_logo'),
              width: 256,
              height: 256,
              fit: BoxFit.contain,
              filterQuality: imageFilterQualityForEffectsDisabled(
                performanceEffectsDisabledDependency(context),
              ),
              // The asset is 1000x1000 and draws into 256x256. Without a cap it
              // decodes at source resolution — ~4 MB of raster cache instead of
              // ~260 KB — and this is the first screen a new account sees.
              cacheWidth: brandLogoDecodeExtent,
              cacheHeight: brandLogoDecodeExtent,
            ),
          )
        else
          Icon(icon!, size: 48),
        const SizedBox(height: 16),
        Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
          textAlign: TextAlign.center,
        ),
        if (subtitle != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
        if (_requestError != null) ...<Widget>[
          const SizedBox(height: 16),
          Text(
            _requestError!,
            key: const Key('auth_request_error'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }

  Widget _usernameField({TextInputAction action = TextInputAction.next}) {
    return TextField(
      key: const Key('auth_username'),
      controller: _usernameController,
      enabled: !_isSubmitting,
      maxLength: UsernameValidator.maxLength,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: action,
      autofillHints: const <String>[AutofillHints.username],
      onChanged: _validateUsername,
      decoration: InputDecoration(
        labelText: 'Юзернейм',
        hintText: 'username',
        prefixText: '@',
        errorText: _usernameError,
        counterText: '',
      ),
    );
  }

  Widget _passwordField({required bool repeated}) {
    final bool obscure = repeated ? _obscureRepeatPassword : _obscurePassword;
    return TextField(
      key: Key(repeated ? 'auth_password_repeat' : 'auth_password'),
      controller: repeated ? _repeatPasswordController : _passwordController,
      enabled: !_isSubmitting,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      textInputAction: repeated ? TextInputAction.done : TextInputAction.next,
      autofillHints: <String>[
        _mode == AccountOnboardingMode.login
            ? AutofillHints.password
            : AutofillHints.newPassword,
      ],
      onChanged: (_) {
        if ((repeated ? _repeatPasswordError : _passwordError) != null) {
          setState(() {
            if (repeated) {
              _repeatPasswordError = null;
            } else {
              _passwordError = null;
            }
          });
        }
      },
      onSubmitted: repeated
          ? (_) {
              if (_mode == AccountOnboardingMode.signUpPassword) {
                _submitSignUp();
              }
            }
          : _mode == AccountOnboardingMode.login
          ? (_) => _submitLogin()
          : null,
      decoration: InputDecoration(
        labelText: repeated ? 'Повторите пароль' : 'Пароль',
        errorText: repeated ? _repeatPasswordError : _passwordError,
        helperText: repeated ? null : 'От 8 до 128 символов',
        suffixIcon: IconButton(
          tooltip: obscure ? 'Показать пароль' : 'Скрыть пароль',
          onPressed: _isSubmitting
              ? null
              : () => setState(() {
                  if (repeated) {
                    _obscureRepeatPassword = !_obscureRepeatPassword;
                  } else {
                    _obscurePassword = !_obscurePassword;
                  }
                }),
          icon: Icon(
            obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
          ),
        ),
      ),
    );
  }

  Widget _primaryButton(String label, VoidCallback action) {
    return FilledButton(
      key: Key('auth_primary_${_mode.name}'),
      onPressed: _isSubmitting ? null : action,
      style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
      child: _isSubmitting
          ? const SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(label),
    );
  }

  Widget _buildSignUpDetails() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _usernameField(),
        const SizedBox(height: 16),
        TextField(
          key: const Key('auth_nickname'),
          controller: _nicknameController,
          enabled: !_isSubmitting,
          maxLength: 30,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _continueSignUp(),
          onChanged: (_) {
            if (_nicknameError != null) {
              setState(() => _nicknameError = null);
            }
          },
          decoration: InputDecoration(
            labelText: 'Никнейм',
            hintText: 'Как вас будут видеть другие',
            errorText: _nicknameError,
            counterText: '',
          ),
        ),
        const SizedBox(height: 24),
        _primaryButton('Продолжить', _continueSignUp),
        const SizedBox(height: 10),
        TextButton(
          onPressed: _isSubmitting
              ? null
              : () => _changeMode(AccountOnboardingMode.login),
          child: const Text('Уже есть аккаунт? Войти'),
        ),
      ],
    );
  }

  Widget _buildSignUpPassword() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _passwordField(repeated: false),
        const SizedBox(height: 16),
        _passwordField(repeated: true),
        const SizedBox(height: 12),
        CheckboxListTile(
          key: const Key('auth_policy_acceptance'),
          value: _policyAccepted,
          enabled: !_isSubmitting,
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          onChanged: (bool? value) {
            setState(() {
              _policyAccepted = value ?? false;
              if (_policyAccepted) _requestError = null;
            });
          },
          title: const Text(
            'Я принимаю политику конфиденциальности и условия использования',
          ),
        ),
        Wrap(
          spacing: 8,
          children: <Widget>[
            TextButton(
              onPressed: _isSubmitting
                  ? null
                  : () => _openGovernanceDocument('privacy'),
              child: const Text('Политика'),
            ),
            TextButton(
              onPressed: _isSubmitting
                  ? null
                  : () => _openGovernanceDocument('terms'),
              child: const Text('Условия'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _primaryButton('Создать аккаунт', _submitSignUp),
        const SizedBox(height: 10),
        TextButton.icon(
          onPressed: _isSubmitting
              ? null
              : () => _changeMode(
                  AccountOnboardingMode.signUpDetails,
                  keepPassword: true,
                ),
          icon: const Icon(Icons.arrow_back_rounded),
          label: const Text('Вернуться к профилю'),
        ),
      ],
    );
  }

  Widget _buildLogin() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _usernameField(),
        const SizedBox(height: 16),
        _passwordField(repeated: false),
        const SizedBox(height: 24),
        _primaryButton('Войти', _submitLogin),
        const SizedBox(height: 8),
        TextButton(
          onPressed: _isSubmitting
              ? null
              : () => _changeMode(AccountOnboardingMode.signUpDetails),
          child: const Text('Создать новый аккаунт'),
        ),
      ],
    );
  }
}
