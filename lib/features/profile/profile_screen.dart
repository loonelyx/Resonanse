import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../app/app.dart';
import '../../app/constants.dart';
import '../../core/utils/user_utils.dart';
import '../../shared/widgets/blurred_container.dart';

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
  final GlobalKey<_ProfilePageState> _profileKey = GlobalKey<_ProfilePageState>();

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
        _usernameError = 'Юзернейм: 3-20 символов, только буквы, цифры, _';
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
    final bool usernameChanged = newUsername != widget.username;
    final bool nicknameChanged = newNickname != widget.nickname;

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
    await setUsername(newUsername);
    await setNickname(newNickname);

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
          backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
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
      await clearUserData();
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
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14), // 🎯 PADDING: Основной отступ контента от краёв
        physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()), // 🎯 PHYSICS: iOS-стиль отскока для вертикального скролла
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
          if (!_showSettings) ...<Widget>[
              BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                border: Border.all(
                  color: Colors.white.withOpacity(UIConstants.borderOpacity),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(18), // 🎯 PADDING: Внутренний отступ карточки профиля
                child: Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Container(
                          width: 80, // 🎯 SIZE: Размер аватара
                          height: 80, // 🎯 SIZE: Размер аватара
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.1),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.person,
                            size: 40,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 16), // 🎯 SPACING: Отступ между аватаром и текстом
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
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4), // 🎯 SPACING: Отступ между никнеймом и юзернеймом
                                Text(
                                  formatUsername(_currentUsername),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                              ] else ...<Widget>[
                                MarqueeText(
                                  text: formatUsername(_currentUsername),
                                  style: TextStyle(
                                    fontSize: 18,
                                    color: Theme.of(context).colorScheme.primary,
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
              const SizedBox(height: 14), // 🎯 SPACING: Отступ между карточкой профиля и статистикой
              BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                border: Border.all(
                  color: Colors.white.withOpacity(UIConstants.borderOpacity),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(18), // 🎯 PADDING: Внутренний отступ карточки статистики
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
                    const SizedBox(height: 14), // 🎯 SPACING: Отступ между заголовком и статистикой
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Text(
                          'Дата регистрации',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        Text(
                          _formatDate(_registrationDate!),
                          style: Theme.of(context).textTheme.bodyMedium,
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
                borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                border: Border.all(
                  color: Colors.white.withOpacity(UIConstants.borderOpacity),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(18), // 🎯 PADDING: Внутренний отступ формы редактирования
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
                      maxLength: 20,
                      onChanged: _validateUsername,
                      decoration: InputDecoration(
                        labelText: 'Юзернейм',
                        hintText: 'Введите юзернейм',
                        prefixText: _usernameController.text.isEmpty ? null : '@',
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

class MarqueeText extends StatefulWidget {
  const MarqueeText({
    required this.text,
    required this.style,
    this.maxVisibleLength = 20,
    super.key,
  });

  final String text;
  final TextStyle? style;
  final int maxVisibleLength;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> with SingleTickerProviderStateMixin {
  late ScrollController _scrollController;
  late AnimationController _animationController;
  bool _needsScrolling = false;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    );

    // Проверяем длину текста
    if (widget.text.length > widget.maxVisibleLength) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _checkIfNeedsScrolling();
      });
    }
  }

  void _checkIfNeedsScrolling() {
    if (!mounted) return;

    if (_scrollController.hasClients) {
      final double maxScroll = _scrollController.position.maxScrollExtent;
      if (maxScroll > 0) {
        setState(() {
          _needsScrolling = true;
        });
        _startScrolling();
      }
    }
  }

  void _startScrolling() async {
    if (!mounted || !_needsScrolling) return;

    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;

    while (mounted && _needsScrolling) {
      // Прокрутка вправо
      await _animationController.forward(from: 0);
      if (!mounted) return;

      await _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: Duration(milliseconds: (widget.text.length * 100).clamp(3000, 8000)),
        curve: Curves.linear,
      );

      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted) return;

      // Прокрутка влево
      await _scrollController.animateTo(
        0,
        duration: Duration(milliseconds: (widget.text.length * 100).clamp(3000, 8000)),
        curve: Curves.linear,
      );

      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Если текст короткий - просто отображаем
    if (widget.text.length <= widget.maxVisibleLength) {
      return Text(
        widget.text,
        style: widget.style,
        maxLines: 1,
        overflow: TextOverflow.visible,
      );
    }

    // Если длинный - используем прокрутку
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      controller: _scrollController,
      physics: const NeverScrollableScrollPhysics(),
      child: Text(
        widget.text,
        style: widget.style,
        maxLines: 1,
        overflow: TextOverflow.visible,
      ),
    );
  }
}
