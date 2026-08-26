import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/constants.dart';
import '../../core/utils/performance_mode_service.dart';

class CustomNavigationBar extends StatefulWidget {
  const CustomNavigationBar({
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.destinations,
    super.key,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<CustomNavigationDestination> destinations;

  @override
  State<CustomNavigationBar> createState() => _CustomNavigationBarState();
}

class _CustomNavigationBarState extends State<CustomNavigationBar> {
  double? _dragPosition;

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    super.dispose();
  }

  int _getIndexFromPosition(double position, double width) {
    final double itemWidth = width / widget.destinations.length;
    final int index = (position / itemWidth).floor().clamp(
      0,
      widget.destinations.length - 1,
    );
    return index;
  }

  @override
  Widget build(BuildContext context) {
    // Получаем высоту системной навигации для Edge-to-Edge
    final double bottomPadding = MediaQuery.viewPaddingOf(context).bottom;
    final bool blurAllowed =
        !performanceEffectsDisabled(context);

    final Widget content = GestureDetector(
          onHorizontalDragUpdate: (DragUpdateDetails details) {
            setState(() {
              _dragPosition = details.localPosition.dx;
            });
          },
          onHorizontalDragEnd: (DragEndDetails details) {
            if (_dragPosition != null) {
              final RenderBox box = context.findRenderObject() as RenderBox;
              final int newIndex = _getIndexFromPosition(
                _dragPosition!,
                box.size.width,
              );
              if (newIndex != widget.selectedIndex) {
                widget.onDestinationSelected(newIndex);
              }
              setState(() {
                _dragPosition = null;
              });
            }
          },
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: UIConstants.blurOpacity),
              border: Border(
                top: BorderSide(
                  color: Colors.white.withValues(
                    alpha: UIConstants.borderOpacity,
                  ),
                  width: UIConstants.borderWidth,
                ),
              ),
            ),
            // Отступ снизу для системной навигации
            padding: EdgeInsets.only(bottom: bottomPadding),
            child: SizedBox(
              height: 80,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    // Учитываем margin кнопок (4 с каждой стороны = 8 на кнопку)
                    final double totalMargin = 8.0 * widget.destinations.length;
                    final double availableWidth =
                        constraints.maxWidth - totalMargin;
                    final double itemWidth =
                        availableWidth / widget.destinations.length;

                    double indicatorPosition;
                    if (_dragPosition != null) {
                      // При драге следуем за пальцем
                      final int dragIndex = _getIndexFromPosition(
                        _dragPosition!,
                        constraints.maxWidth,
                      );
                      indicatorPosition = dragIndex * (itemWidth + 8) + 4;
                    } else {
                      // Обычная позиция по выбранному индексу
                      indicatorPosition =
                          widget.selectedIndex * (itemWidth + 8) + 4;
                    }

                    return Stack(
                      children: <Widget>[
                        // Анимированный индикатор
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 125),
                          curve: Curves.easeInOut,
                          left: indicatorPosition,
                          top: 0,
                          bottom: 0,
                          width: itemWidth,
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(
                                alpha: UIConstants.navBarSelectedOpacity,
                              ),
                              borderRadius: BorderRadius.circular(
                                UIConstants.borderRadiusMedium,
                              ),
                              border: Border.all(
                                color: Colors.white.withValues(
                                  alpha: UIConstants.borderOpacity,
                                ),
                                width: UIConstants.borderWidth,
                              ),
                            ),
                          ),
                        ),
                        // Кнопки
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: List.generate(widget.destinations.length, (
                            int index,
                          ) {
                            final CustomNavigationDestination destination =
                                widget.destinations[index];
                            final bool isSelected =
                                index == widget.selectedIndex;

                            return Expanded(
                              child: Semantics(
                                button: true,
                                selected: isSelected,
                                label: destination.label,
                                child: GestureDetector(
                                  onTap: () =>
                                      widget.onDestinationSelected(index),
                                  behavior: HitTestBehavior.opaque,
                                  child: Container(
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: <Widget>[
                                        isSelected
                                            ? destination.selectedIcon
                                            : destination.icon,
                                        const SizedBox(height: 4),
                                        Text(
                                          destination.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: isSelected
                                                ? Colors.white
                                                : Colors.white60,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );

    return ClipRect(
      child: blurAllowed
          ? BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: UIConstants.blurSigma,
                sigmaY: UIConstants.blurSigma,
              ),
              child: content,
            )
          : content,
    );
  }
}

class CustomNavigationDestination {
  const CustomNavigationDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  final Widget icon;
  final Widget selectedIcon;
  final String label;
}
