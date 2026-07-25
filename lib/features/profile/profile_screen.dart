import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../app/app.dart';
import '../../app/constants.dart';
import '../../core/utils/auth_service.dart';
import '../../core/utils/error_log_service.dart';
import '../../core/utils/user_utils.dart';
import '../../core/validation/username_validator.dart';
import '../../shared/widgets/blurred_container.dart';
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
    _userId = await getUserId();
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
    final ProfileSaveResult saveResult = await saveServerProfile(
      newUsername,
      newNickname,
    );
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
      await AuthService.instance.clear();
      await clearUserData(preserveIdentity: true);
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

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
  }

  Future<void> _copyErrorReport() async {
    final String report = await ErrorLogService.exportText();
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Отчёт ошибок скопирован')));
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
                        Container(
                          width: 80, // 🎯 SIZE: Размер аватара
                          height: 80, // 🎯 SIZE: Размер аватара
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.person,
                            size: 40,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(
                          width: 16,
                        ), // 🎯 SPACING: Отступ между аватаром и текстом
                        Expanded(
                          child: Transform.translate(
                            offset: const Offset(0, 0),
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
                          ),
                        ),
                        IconButton(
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
                        ),
                      ],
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
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Text(
                          'Информация',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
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
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _copyErrorReport,
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            label: const Text('Скопировать отчёт'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        IconButton(
                          tooltip: 'Очистить журнал ошибок',
                          onPressed: _clearErrorReport,
                          icon: const Icon(Icons.delete_outline_rounded),
                        ),
                      ],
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
