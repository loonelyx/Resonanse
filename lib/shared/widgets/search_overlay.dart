import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/constants.dart';

class SearchOverlay extends StatefulWidget {
  const SearchOverlay({super.key});

  @override
  State<SearchOverlay> createState() => _SearchOverlayState();
}

class _SearchOverlayState extends State<SearchOverlay> with SingleTickerProviderStateMixin {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  late AnimationController _animationController;
  late Animation<double> _expandAnimation;
  late Animation<double> _fadeAnimation;
  int _selectedCategoryIndex = 0;

  final List<String> _categories = <String>[
    'Люди',
    'Треки',
    'Комнаты',
    'Плейлисты',
    'Исполнители',
    'Альбомы',
  ];

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );

    // Анимация расширения от поля ввода
    _expandAnimation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeOutCubic,
    );

    // Анимация появления контента с задержкой
    _fadeAnimation = CurvedAnimation(
      parent: _animationController,
      curve: const Interval(0.3, 1.0, curve: Curves.easeOut),
    );

    _animationController.forward();

    // Автофокус на поле ввода с небольшой задержкой
    Future.delayed(const Duration(milliseconds: 400), () {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _focusNode.dispose();
    _animationController.dispose();
    super.dispose();
  }

  Future<void> _closeOverlay() async {
    _focusNode.unfocus();
    await _animationController.reverse();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvoked: (bool didPop) async {
        if (!didPop) {
          await _closeOverlay();
        }
      },
      child: Stack(
        children: <Widget>[
          // Затемнённый фон
          AnimatedBuilder(
            animation: _fadeAnimation,
            builder: (BuildContext context, Widget? child) {
              return Opacity(
                opacity: _fadeAnimation.value * 0.5,
                child: Container(
                  color: Colors.black,
                ),
              );
            },
          ),
          // Основной контент поиска - разворачивается от поля ввода
          AnimatedBuilder(
            animation: _expandAnimation,
            builder: (BuildContext context, Widget? child) {
              final double topPadding = MediaQuery.of(context).padding.top;
              final double screenHeight = MediaQuery.of(context).size.height;

              // Начальные параметры (поле ввода в AppBar)
              const double startLeft = 16.0;
              const double startRight = 16.0;
              final double startTop = topPadding + 8;
              const double startHeight = 40.0;

              // Конечные параметры (полный экран)
              const double endLeft = 0.0;
              const double endRight = 0.0;
              const double endTop = 0.0;
              final double endHeight = screenHeight;

              // Интерполяция
              final double currentLeft = startLeft + (endLeft - startLeft) * _expandAnimation.value;
              final double currentRight = startRight + (endRight - startRight) * _expandAnimation.value;
              final double currentTop = startTop + (endTop - startTop) * _expandAnimation.value;
              final double currentHeight = startHeight + (endHeight - startHeight) * _expandAnimation.value;
              final double currentRadius = 20.0 * (1 - _expandAnimation.value);

              return Positioned(
                top: currentTop,
                left: currentLeft,
                right: currentRight,
                height: currentHeight,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(currentRadius),
                  child: child!,
                ),
              );
            },
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: Column(
                children: <Widget>[
                  // Верхняя панель с поиском
                  Container(
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: Colors.white.withOpacity(UIConstants.borderOpacity),
                          width: UIConstants.borderWidth,
                        ),
                      ),
                    ),
                    child: ClipRect(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: UIConstants.blurSigma, sigmaY: UIConstants.blurSigma),
                        child: Container(
                          color: Colors.black.withOpacity(UIConstants.blurOpacity),
                          padding: EdgeInsets.only(
                            top: MediaQuery.of(context).padding.top + 8,
                            left: 8,
                            right: 16,
                            bottom: 8,
                          ),
                          child: Row(
                            children: <Widget>[
                              IconButton(
                                icon: const Icon(Icons.arrow_back, size: 24),
                                onPressed: _closeOverlay,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Container(
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: Colors.white.withOpacity(0.2),
                                      width: 1,
                                    ),
                                  ),
                                  child: TextField(
                                    controller: _searchController,
                                    focusNode: _focusNode,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                    ),
                                    decoration: InputDecoration(
                                      hintText: 'Поиск...',
                                      hintStyle: TextStyle(
                                        color: Colors.white.withOpacity(0.5),
                                        fontSize: 14,
                                      ),
                                      prefixIcon: Icon(
                                        Icons.search,
                                        color: Colors.white.withOpacity(0.6),
                                        size: 20,
                                      ),
                                      suffixIcon: _searchController.text.isNotEmpty
                                          ? IconButton(
                                              icon: Icon(
                                                Icons.clear,
                                                color: Colors.white.withOpacity(0.6),
                                                size: 20,
                                              ),
                                              onPressed: () {
                                                setState(() {
                                                  _searchController.clear();
                                                });
                                              },
                                            )
                                          : null,
                                      border: InputBorder.none,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                                    ),
                                    onChanged: (String value) {
                                      setState(() {});
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                    // Сегментированный контроль (категории)
                    FadeTransition(
                      opacity: _fadeAnimation,
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: Colors.white.withOpacity(UIConstants.borderOpacity),
                              width: UIConstants.borderWidth,
                            ),
                          ),
                        ),
                        child: ClipRect(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: UIConstants.blurSigma, sigmaY: UIConstants.blurSigma),
                            child: Container(
                              color: Colors.black.withOpacity(UIConstants.blurOpacity),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              child: Container(
                                height: 36,
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.05),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: Colors.white.withOpacity(0.1),
                                    width: 1,
                                  ),
                                ),
                                child: ListView.builder(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: _categories.length,
                                  itemBuilder: (BuildContext context, int index) {
                                    final bool isSelected = _selectedCategoryIndex == index;

                                    return GestureDetector(
                                      onTap: () {
                                        setState(() {
                                          _selectedCategoryIndex = index;
                                        });
                                      },
                                      child: Container(
                                        margin: const EdgeInsets.all(2),
                                        padding: const EdgeInsets.symmetric(horizontal: 20),
                                        decoration: BoxDecoration(
                                          color: isSelected
                                              ? Colors.white.withOpacity(0.2)
                                              : Colors.transparent,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Center(
                                          child: Text(
                                            _categories[index],
                                            style: TextStyle(
                                              color: isSelected ? Colors.white : Colors.white60,
                                              fontSize: 13,
                                              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Результаты поиска
                    Expanded(
                      child: FadeTransition(
                        opacity: _fadeAnimation,
                        child: ClipRect(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: UIConstants.blurSigma, sigmaY: UIConstants.blurSigma),
                            child: Container(
                              color: Colors.black.withOpacity(UIConstants.blurOpacity * 0.8),
                              child: _buildSearchResults(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchResults() {
    // TODO: Получить реальные данные "Недавние" из API/БД
    final List<Map<String, String>> recentItems = <Map<String, String>>[];
    // Пример: recentItems = [{'name': 'User 1', 'subtitle': 'Был в комнате "Chill"'}];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        // Секция "Недавние" (показывается только если есть реальные данные)
        if ((_searchController.text.isEmpty || _searchController.text.length < 2) && recentItems.isNotEmpty) ...<Widget>[
          _buildSectionHeader('Недавние'),
          ...recentItems.map((Map<String, String> item) =>
            _buildResultItem(item['name']!, item['subtitle']!, Icons.person)
          ),
          const SizedBox(height: 24),
        ],
        // Результаты поиска в зависимости от выбранной категории
        if (_searchController.text.isNotEmpty) ...<Widget>[
          if (_selectedCategoryIndex == 0) ...<Widget>[
            // Люди
            _buildSectionHeader('Люди'),
            _buildResultItem('User 1', 'В сети', Icons.person),
            _buildResultItem('User 2', 'Не в сети', Icons.person),
          ] else if (_selectedCategoryIndex == 1) ...<Widget>[
            // Треки
            _buildSectionHeader('Треки'),
            _buildResultItem('Track 1', 'Artist 1', Icons.music_note),
            _buildResultItem('Track 2', 'Artist 2', Icons.music_note),
          ] else if (_selectedCategoryIndex == 2) ...<Widget>[
            // Комнаты
            _buildSectionHeader('Комнаты'),
            _buildResultItem('Room 1', '5 участников', Icons.people),
            _buildResultItem('Room 2', '3 участника', Icons.people),
          ] else if (_selectedCategoryIndex == 3) ...<Widget>[
            // Плейлисты
            _buildSectionHeader('Плейлисты'),
            _buildResultItem('Playlist 1', '20 треков', Icons.queue_music),
            _buildResultItem('Playlist 2', '15 треков', Icons.queue_music),
          ] else if (_selectedCategoryIndex == 4) ...<Widget>[
            // Исполнители
            _buildSectionHeader('Исполнители'),
            _buildResultItem('Artist 1', '50 треков', Icons.mic),
            _buildResultItem('Artist 2', '30 треков', Icons.mic),
          ] else if (_selectedCategoryIndex == 5) ...<Widget>[
            // Альбомы
            _buildSectionHeader('Альбомы'),
            _buildResultItem('Album 1', 'Artist 1 • 2024', Icons.album),
            _buildResultItem('Album 2', 'Artist 2 • 2023', Icons.album),
          ],
        ] else if (recentItems.isEmpty) ...<Widget>[
          // Если нет недавних и нет ввода - показываем подсказку
          const SizedBox(height: 100),
          Center(
            child: Text(
              'Начните ввод для поиска',
              style: TextStyle(
                color: Colors.white.withOpacity(0.5),
                fontSize: 16,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          color: Colors.white.withOpacity(0.7),
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildResultItem(String title, String subtitle, IconData icon) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.white.withOpacity(0.1),
          width: 1,
        ),
      ),
      child: ListTile(
        leading: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            color: Colors.white.withOpacity(0.6),
            size: 24,
          ),
        ),
        title: Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w500,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(
            color: Colors.white.withOpacity(0.6),
            fontSize: 13,
          ),
        ),
        onTap: () {
          // TODO: Handle tap
        },
      ),
    );
  }
}
