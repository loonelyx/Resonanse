import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/validation/username_validator.dart';

/// Специализированное текстовое поле для ввода username.
///
/// Особенности:
/// - Real-time валидация при вводе
/// - Автоматическая нормализация (lowercase, trim)
/// - Фильтрация недопустимых символов
/// - Опциональная проверка в БД при потере фокуса
/// - Префикс "@" для визуального оформления
class UsernameTextField extends StatefulWidget {
  const UsernameTextField({
    required this.controller,
    this.onValidationChanged,
    this.checkDatabase,
    this.enabled = true,
    this.autofocus = false,
    this.labelText = 'Имя пользователя',
    this.hintText = 'Введите имя пользователя',
    super.key,
  });

  final TextEditingController controller;

  /// Callback вызывается при изменении статуса валидации.
  /// [isValid] — true если username валиден (без учета БД).
  /// [error] — текст ошибки или null.
  final void Function(bool isValid, String? error)? onValidationChanged;

  /// Функция для проверки занятости username в БД.
  /// Вызывается при потере фокуса, если локальная валидация пройдена.
  final Future<bool> Function(String username)? checkDatabase;

  final bool enabled;
  final bool autofocus;
  final String labelText;
  final String hintText;

  @override
  State<UsernameTextField> createState() => _UsernameTextFieldState();
}

class _UsernameTextFieldState extends State<UsernameTextField> {
  final FocusNode _focusNode = FocusNode();
  String? _errorText;
  bool _isCheckingDatabase = false;
  int _validationRequestId = 0;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    _validationRequestId += 1;
    // Real-time синхронная валидация при вводе
    final String text = widget.controller.text;
    final String? error = UsernameValidator.validateSync(text);

    setState(() {
      _errorText = error;
    });

    // Уведомляем родителя об изменении валидации
    widget.onValidationChanged?.call(error == null, error);
  }

  Future<void> _onFocusChanged() async {
    // При потере фокуса проверяем в БД (если локальная валидация пройдена)
    if (!_focusNode.hasFocus && widget.checkDatabase != null) {
      final String text = widget.controller.text;
      final String? localError = UsernameValidator.validateSync(text);

      if (localError == null) {
        setState(() {
          _isCheckingDatabase = true;
        });

        final int requestId = ++_validationRequestId;
        final String normalized = UsernameValidator.normalize(text);
        final bool isTaken = await widget.checkDatabase!(normalized);

        if (mounted &&
            requestId == _validationRequestId &&
            UsernameValidator.normalize(widget.controller.text) == normalized) {
          setState(() {
            _isCheckingDatabase = false;
            if (isTaken) {
              _errorText = 'Это имя пользователя уже занято';
              widget.onValidationChanged?.call(false, _errorText);
            }
          });
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      focusNode: _focusNode,
      enabled: widget.enabled,
      autofocus: widget.autofocus,
      maxLength: UsernameValidator.maxLength,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.done,

      // Фильтрация ввода: только a-z, 0-9, _
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9_]')),
        LowercaseTextInputFormatter(),
      ],

      decoration: InputDecoration(
        labelText: widget.labelText,
        hintText: widget.hintText,
        prefixText: widget.controller.text.isEmpty ? null : '@',
        prefixStyle: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontSize: 16,
        ),
        errorText: _errorText,
        counterText: '', // Скрываем счетчик символов
        // Индикатор загрузки при проверке БД
        suffixIcon: _isCheckingDatabase
            ? const Padding(
                padding: EdgeInsets.all(12.0),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : null,
      ),
    );
  }
}

/// InputFormatter для автоматического преобразования в lowercase
class LowercaseTextInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    return TextEditingValue(
      text: newValue.text.toLowerCase(),
      selection: newValue.selection,
    );
  }
}
