import 'package:flutter/material.dart';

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
