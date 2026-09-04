import 'package:flutter/material.dart';

import '../../../core/utils/performance_mode_service.dart';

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

class _MarqueeTextState extends State<MarqueeText> {
  late ScrollController _scrollController;
  bool _needsScrolling = false;
  int _runId = 0;
  // The scroll loop is an unbounded `while` that keeps animating for as long as
  // the widget lives. Without this flag it kept running while the profile was
  // off-screen behind another route, animating text nobody could see.
  bool _isVisible = true;
  bool _effectsDisabled = false;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scheduleMeasurement();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _effectsDisabled = performanceEffectsDisabledDependency(context);
    if (_effectsDisabled) {
      _needsScrolling = false;
      _runId += 1;
    }
  }

  @override
  void didUpdateWidget(MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.maxVisibleLength != widget.maxVisibleLength) {
      _runId += 1;
      _needsScrolling = false;
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
      _scheduleMeasurement();
    }
  }

  void _scheduleMeasurement() {
    if (widget.text.length <= widget.maxVisibleLength) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _checkIfNeedsScrolling(),
    );
  }

  void _checkIfNeedsScrolling() {
    if (!mounted || _effectsDisabled) return;

    if (_scrollController.hasClients) {
      final double maxScroll = _scrollController.position.maxScrollExtent;
      if (maxScroll > 0) {
        setState(() {
          _needsScrolling = true;
        });
        _startScrolling(++_runId);
      }
    }
  }

  Future<void> _startScrolling(int runId) async {
    if (!mounted || !_needsScrolling) return;

    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;

    while (mounted && _needsScrolling && runId == _runId) {
      if (!_isVisible) {
        // Off-screen: idle instead of animating, and pick the loop back up when
        // the route becomes visible again.
        await Future<void>.delayed(const Duration(milliseconds: 400));
        continue;
      }
      await _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: Duration(
          milliseconds: (widget.text.length * 100).clamp(3000, 8000),
        ),
        curve: Curves.linear,
      );

      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted || runId != _runId) return;

      // Прокрутка влево
      await _scrollController.animateTo(
        0,
        duration: Duration(
          milliseconds: (widget.text.length * 100).clamp(3000, 8000),
        ),
        curve: Curves.linear,
      );

      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) || _effectsDisabled) {
      return Text(
        widget.text,
        style: widget.style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    // Если текст короткий - просто отображаем
    if (widget.text.length <= widget.maxVisibleLength) {
      return Text(
        widget.text,
        style: widget.style,
        maxLines: 1,
        overflow: TextOverflow.visible,
      );
    }

    // Если длинный - используем прокрутку. RepaintBoundary keeps the scrolling
    // text from repainting whatever is composited around it, and TickerMode
    // reports when this subtree's route is no longer on screen.
    return RepaintBoundary(
      child: Builder(
        builder: (BuildContext context) {
          _isVisible = TickerMode.valuesOf(context).enabled;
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
        },
      ),
    );
  }
}
