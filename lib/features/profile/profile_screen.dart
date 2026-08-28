import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../app/app.dart';
import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/utils/account_export_service.dart';
import '../../core/utils/auth_service.dart';
import '../../core/utils/diagnostic_share_service.dart';
import '../../core/utils/error_log_service.dart';
import '../../core/utils/local_auth_store.dart';
import '../../core/utils/sensitive_clipboard_service.dart';
import '../../core/utils/user_utils.dart';
import '../../core/validation/username_validator.dart';
import '../../shared/widgets/blurred_container.dart';
import '../library/library_controller.dart';
import '../rooms/room_controller.dart';
import 'widgets/marquee_text.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => ProfileScreenState();
}

class ProfileScreenState extends State<ProfileScreen> {
  String? _userId;
  String? _username;
  String? _nickname;
  bool _isLoading = true;
  final GlobalKey<_ProfilePageState> _profileKey =
      GlobalKey<_ProfilePageState>();

  void toggleSettings() {
    _profileKey.currentState?.toggleSettings();
  }

  @override
  void initState() {
    super.initState();
    _loadUserData();
  }

  Future<void> _loadUserData() async {
    _userId = AuthService.instance.accountId;
    _username = await getUsername();
    _nickname = await getNickname();
    if (mounted) {
      setState(() {
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return ProfilePage(
      key: _profileKey,
      userId: _userId ?? '',
      username: _username ?? '',
      nickname: _nickname ?? '',
    );
  }
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({
    required this.userId,
    required this.username,
    required this.nickname,
    super.key,
  });

  final String userId;
  final String username;
  final String nickname;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  DateTime? _registrationDate;
  bool _isLoading = true;
  bool _showSettings = false;
  bool _isExporting = false;
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _nicknameController = TextEditingController();
  String? _usernameError;
  late String _currentUsername;
  late String _currentNickname;

  @override
  void initState() {
    super.initState();
    _currentUsername = widget.username;
    _currentNickname = widget.nickname;
    _loadData();
    _usernameController.text = widget.username;
    _nicknameController.text = widget.nickname;
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _nicknameController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final DateTime regDate = await getRegistrationDate();
    if (mounted) {
      setState(() {
        _registrationDate = regDate;
        _isLoading = false;
      });
    }
  }

  void _validateUsername(String value) {
    final String normalized = normalizeUsername(value);
    setState(() {
      if (normalized.isEmpty) {
        _usernameError = 'Юзернейм не может быть пустым';
      } else if (!isValidUsername(normalized)) {
        _usernameError = 'Юзернейм: 4-32 символа, только буквы, цифры, _';
      } else {
        _usernameError = null;
      }
    });
  }

  Future<void> _saveProfile() async {
    final String newUsername = normalizeUsername(_usernameController.text);
    final String newNickname = _nicknameController.text.trim();

    if (!isValidUsername(newUsername)) {
      setState(() {
        _usernameError = 'Некорректный юзернейм';
      });
      return;
    }

    // Проверяем, были ли реальные изменения
    final bool usernameChanged = newUsername != _currentUsername;
    final bool nicknameChanged = newNickname != _currentNickname;

    if (!usernameChanged && !nicknameChanged) {
      // Нет изменений - просто закрываем настройки
      if (mounted) {
        setState(() {
          _showSettings = false;
        });
      }
      return;
    }

    // Есть изменения - сохраняем
    final ProfileSaveResult saveResult = await AuthService.instance
        .updateProfile(newUsername, newNickname);
    if (saveResult != ProfileSaveResult.success) {
      if (mounted) {
        setState(
          () => _usernameError = saveResult == ProfileSaveResult.usernameTaken
              ? 'Имя уже занято'
              : 'Не удалось сохранить профиль. Попробуйте ещё раз',
        );
      }
      return;
    }

    if (mounted) {
      setState(() {
        _currentUsername = newUsername;
        _currentNickname = newNickname;
        _showSettings = false;
      });

      // Определяем что именно изменилось
      String message = 'Профиль обновлён';
      if (usernameChanged && nicknameChanged) {
        message = 'Юзернейм и никнейм обновлены';
      } else if (usernameChanged) {
        message = 'Юзернейм обновлён';
      } else if (nicknameChanged) {
        message = 'Никнейм обновлён';
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontWeight: FontWeight.w400,
            ),
          ),
          backgroundColor: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          margin: const EdgeInsets.all(16),
        ),
      );
    }
  }

  Future<void> _logout() async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Выйти'),
          content: const Text('Вы уверены, что хотите выйти?'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Выйти'),
            ),
          ],
        );
      },
    );
    if (confirm == true && mounted) {
      final RoomController roomController = context.read<RoomController>();
      final LibraryController library = context.read<LibraryController>();
      await roomController.leaveRoom();
      await AuthService.instance.logout();
      await AudioPlayerService.instance.stop();
      await library.switchAccount(null);
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const UsernameGate(),
          ),
          (Route<dynamic> route) => false,
        );
      }
    }
  }

  Future<void> _copyRecoveryKey() async {
    String? key;
    try {
      key = await AuthService.instance.recoveryKey();
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Защищённое хранилище устройства недоступно'),
        ),
      );
      return;
    }
    if (!mounted) return;
    if (key == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Код восстановления пока недоступен')),
      );
      return;
    }
    await _copyKeyToSensitiveClipboard(key);
  }

  Future<void> _copyKeyToSensitiveClipboard(String recoveryKey) async {
    final bool copied = await SensitiveClipboardService.copyRecoveryKey(
      recoveryKey,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          copied
              ? 'Код скопирован и будет удалён из буфера через 60 секунд'
              : 'Не удалось безопасно скопировать код',
        ),
      ),
    );
  }

  Future<void> _rotateRecoveryKey() async {
    final TextEditingController passwordController = TextEditingController();
    final String? password = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Создать новый код?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'Текущий код восстановления сразу перестанет действовать.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: passwordController,
              autofocus: true,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.visiblePassword,
              decoration: const InputDecoration(labelText: 'Текущий пароль'),
              onSubmitted: (String value) =>
                  Navigator.of(dialogContext).pop(value),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(passwordController.text),
            child: const Text('Создать'),
          ),
        ],
      ),
    );
    passwordController.dispose();
    if (password == null || !mounted) return;
    if (password.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Введите текущий пароль')));
      return;
    }

    final String? recoveryKey = await AuthService.instance.rotateRecoveryKey(
      password,
      username: _currentUsername,
    );
    if (!mounted) return;
    if (recoveryKey == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AuthService.instance.lastErrorMessage ??
                'Не удалось обновить код восстановления',
          ),
        ),
      );
      return;
    }
    AuthService.instance.takePendingRecoveryKey();
    await _showNewRecoveryKey(recoveryKey);
  }

  Future<void> _showNewRecoveryKey(String recoveryKey) {
    final String? storageWarning = AuthService.instance.lastErrorMessage;
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Новый код восстановления'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'Старый код больше не действует. Сохраните новый код сейчас.',
            ),
            if (storageWarning != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(storageWarning),
            ],
            const SizedBox(height: 16),
            SelectableText(
              recoveryKey,
              key: const Key('profile_rotated_recovery_key'),
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            const Text(
              'При копировании Android пометит код как конфиденциальный и '
              'Resonanse очистит его из буфера через 60 секунд. Лучше сохраните '
              'код в менеджере паролей.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton.icon(
            onPressed: () => _copyKeyToSensitiveClipboard(recoveryKey),
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Скопировать'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Я сохранил'),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteAccount() async {
    final TextEditingController passwordController = TextEditingController();
    final String? password = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Удалить аккаунт навсегда?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'Профиль и история на сервере будут удалены. Это действие нельзя отменить.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: passwordController,
              autofocus: true,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.visiblePassword,
              decoration: const InputDecoration(
                labelText: 'Пароль',
                hintText: 'Подтвердите удаление',
              ),
              onSubmitted: (String value) =>
                  Navigator.of(dialogContext).pop(value),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(passwordController.text),
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            child: const Text('Удалить навсегда'),
          ),
        ],
      ),
    );
    passwordController.dispose();
    if (password == null || !mounted) return;
    if (password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введите пароль от аккаунта')),
      );
      return;
    }
    final String? deletedAccountId = AuthService.instance.accountId;
    final LibraryController library = context.read<LibraryController>();
    final bool deleted = await AuthService.instance.deleteAccount(password);
    if (!mounted) return;
    if (!deleted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AuthService.instance.lastErrorMessage ??
                'Не удалось удалить аккаунт',
          ),
        ),
      );
      return;
    }
    await context.read<RoomController>().leaveRoom();
    await AudioPlayerService.instance.stop();
    if (deletedAccountId != null) {
      await library.deleteAccountData(deletedAccountId);
    } else {
      await library.switchAccount(null);
    }
    await clearUserData();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const UsernameGate(),
      ),
      (Route<dynamic> route) => false,
    );
  }

  Future<void> _exportAccountData() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    final AccountExportResult result =
        await AccountExportService.exportAndShare();
    if (!mounted) return;
    setState(() => _isExporting = false);
    final String message = switch (result) {
      AccountExportResult.shared => 'Открыто системное меню сохранения',
      AccountExportResult.tooLarge =>
        'Экспорт слишком велик. Обратитесь к оператору проекта.',
      AccountExportResult.rejected =>
        'Сервер не смог подготовить экспорт данных',
      AccountExportResult.unavailable =>
        'Не удалось открыть системное меню сохранения',
    };
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
  }

  Future<void> _shareErrorReport() async {
    final String report = await ErrorLogService.exportText();
    if (!mounted) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Диагностический отчёт'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                'Отчёт очищен от известных токенов, ссылок и локальных путей. '
                'Перед отправкой всё равно проверьте текст: журнал может '
                'содержать технические сведения о действиях в приложении.',
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(dialogContext).colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(
                      report,
                      key: const ValueKey<String>('diagnostic-report-preview'),
                      style: Theme.of(
                        dialogContext,
                      ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.share_rounded),
            label: const Text('Поделиться'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final bool shared = await DiagnosticShareService.shareText(report);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          shared
              ? 'Открыто системное меню отправки'
              : 'Не удалось открыть системное меню отправки',
        ),
      ),
    );
  }

  Future<void> _clearErrorReport() async {
    await ErrorLogService.clear();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Журнал ошибок очищен')));
  }

  void toggleSettings() {
    setState(() {
      _showSettings = !_showSettings;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return SafeArea(
      bottom: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(
          left: 14,
          right: 14,
          top: 14,
          bottom: 14,
        ),
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const _AccountSyncBanner(),
            if (!_showSettings) ...<Widget>[
              BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(
                  UIConstants.borderRadiusMedium,
                ),
                border: Border.all(
                  color: Colors.white.withValues(
                    alpha: UIConstants.borderOpacity,
                  ),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(
                  18,
                ), // 🎯 PADDING: Внутренний отступ карточки профиля
                child: Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _copyRecoveryKey,
                            icon: const Icon(Icons.key_rounded, size: 18),
                            label: const Text('Код восстановления'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _rotateRecoveryKey,
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Создать новый код'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (BuildContext context, BoxConstraints constraints) {
                        final bool largeText =
                            MediaQuery.textScalerOf(context).scale(16) >= 32;
                        final Widget identity = Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              if (_currentNickname.isNotEmpty) ...<Widget>[
                                MarqueeText(
                                  text: _currentNickname,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(
                                  height: 4,
                                ), // 🎯 SPACING: Отступ между никнеймом и юзернеймом
                                Text(
                                  formatUsername(_currentUsername),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                              ] else ...<Widget>[
                                MarqueeText(
                                  text: formatUsername(_currentUsername),
                                  style: TextStyle(
                                    fontSize: 18,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                        final Widget avatar = Container(
                          width: largeText ? 56 : 80,
                          height: largeText ? 56 : 80,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.person,
                            size: largeText ? 30 : 40,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        );
                        final Widget logout = IconButton(
                          tooltip: 'Выйти',
                          onPressed: _logout,
                          icon: SvgPicture.asset(
                            'assets/icon/LogOut.svg',
                            width: 28,
                            height: 28,
                            colorFilter: ColorFilter.mode(
                              Colors.red.shade400,
                              BlendMode.srcIn,
                            ),
                          ),
                        );
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            avatar,
                            const SizedBox(width: 12),
                            identity,
                            logout,
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(
                height: 14,
              ), // 🎯 SPACING: Отступ между карточкой профиля и статистикой
              BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(
                  UIConstants.borderRadiusMedium,
                ),
                border: Border.all(
                  color: Colors.white.withValues(
                    alpha: UIConstants.borderOpacity,
                  ),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(
                  18,
                ), // 🎯 PADDING: Внутренний отступ карточки статистики
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            'Информация',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SvgPicture.asset(
                          'assets/icon/Info.svg',
                          width: 20,
                          height: 20,
                          colorFilter: ColorFilter.mode(
                            Theme.of(context).colorScheme.onSurfaceVariant,
                            BlendMode.srcIn,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(
                      height: 14,
                    ), // 🎯 SPACING: Отступ между заголовком и статистикой
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      runSpacing: 6,
                      spacing: 12,
                      children: <Widget>[
                        Text(
                          'Дата регистрации',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        Text(
                          _formatDate(_registrationDate!),
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    LayoutBuilder(
                      builder:
                          (BuildContext context, BoxConstraints constraints) {
                            final bool stackActions =
                                MediaQuery.textScalerOf(context).scale(14) >=
                                28;
                            final Widget copy = OutlinedButton.icon(
                              onPressed: _shareErrorReport,
                              icon: const Icon(Icons.preview_rounded, size: 18),
                              label: const Text('Просмотреть отчёт'),
                            );
                            final Widget clear = IconButton(
                              tooltip: 'Очистить журнал ошибок',
                              onPressed: _clearErrorReport,
                              icon: const Icon(Icons.delete_outline_rounded),
                            );
                            if (stackActions) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[copy, clear],
                              );
                            }
                            return Row(
                              children: <Widget>[
                                Expanded(child: copy),
                                const SizedBox(width: 10),
                                clear,
                              ],
                            );
                          },
                    ),
                  ],
                ),
              ),
            ] else ...<Widget>[
              BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(
                  UIConstants.borderRadiusMedium,
                ),
                border: Border.all(
                  color: Colors.white.withValues(
                    alpha: UIConstants.borderOpacity,
                  ),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(
                  18,
                ), // 🎯 PADDING: Внутренний отступ формы редактирования
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Редактирование',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 20),
                    TextField(
                      controller: _nicknameController,
                      maxLength: 30,
                      decoration: const InputDecoration(
                        labelText: 'Никнейм',
                        hintText: 'Введите никнейм',
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _usernameController,
                      maxLength: UsernameValidator.maxLength,
                      onChanged: _validateUsername,
                      decoration: InputDecoration(
                        labelText: 'Юзернейм',
                        hintText: 'Введите юзернейм',
                        prefixText: _usernameController.text.isEmpty
                            ? null
                            : '@',
                        errorText: _usernameError,
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _usernameError != null ? null : _saveProfile,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(double.infinity, 52),
                      ),
                      child: const Text('Сохранить'),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      key: const Key('profile_export_account_data'),
                      onPressed: _isExporting ? null : _exportAccountData,
                      icon: _isExporting
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_rounded),
                      label: Text(
                        _isExporting ? 'Подготовка…' : 'Экспортировать данные',
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _deleteAccount,
                      icon: const Icon(Icons.delete_forever_rounded),
                      label: const Text('Удалить аккаунт'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red.shade300,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Surfaces a failed server sync for the local account.
///
/// `LocalAuthAccount.syncError` was written by every failing sync path but read
/// by no widget, so an account that only exists on this device — a rejected
/// server-side registration, a password change the server refused — looked
/// completely normal until the next login from another device failed.
class _AccountSyncBanner extends StatefulWidget {
  const _AccountSyncBanner();

  @override
  State<_AccountSyncBanner> createState() => _AccountSyncBannerState();
}

class _AccountSyncBannerState extends State<_AccountSyncBanner> {
  bool _isRetrying = false;

  Future<void> _retry() async {
    setState(() => _isRetrying = true);
    try {
      await AuthService.instance.synchronizePendingAccount();
    } finally {
      if (mounted) setState(() => _isRetrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AuthService auth = AuthService.instance;
    if (!auth.hasUnsyncedAccount) return const SizedBox.shrink();

    final bool conflict = auth.syncState == LocalAccountSyncState.conflict;
    final String message =
        auth.syncError ??
        (conflict
            ? 'Аккаунт на сервере отличается от локального.'
            : 'Аккаунт сохранён только на этом устройстве.');
    final Color accent = conflict
        ? Colors.orange.shade300
        : Colors.amber.shade200;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: BlurredContainer(
        sigma: UIConstants.blurSigma,
        opacity: UIConstants.blurOpacity,
        borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
        border: Border.all(
          color: accent.withValues(alpha: 0.5),
          width: UIConstants.borderWidth,
        ),
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              conflict ? Icons.sync_problem_rounded : Icons.cloud_off_rounded,
              size: 20,
              color: accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    conflict
                        ? 'Конфликт синхронизации'
                        : 'Аккаунт не синхронизирован',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: const TextStyle(fontSize: 13, height: 1.3),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _isRetrying ? null : _retry,
                      icon: _isRetrying
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync_rounded, size: 18),
                      label: Text(_isRetrying ? 'Синхронизация…' : 'Повторить'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
