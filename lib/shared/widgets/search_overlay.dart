import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app/constants.dart';

class SearchOverlay extends StatefulWidget {
  const SearchOverlay({super.key, required this.animation});

  final Animation<double> animation;

  @override
  State<SearchOverlay> createState() => _SearchOverlayState();
}

class _SearchOverlayState extends State<SearchOverlay> {
  final TextEditingController _searchController = TextEditingController();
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
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _closeOverlay() async {
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final double topPadding = MediaQuery.of(context).padding.top;
    final double appBarHeight = 64 + topPadding;

    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: <Widget>[
            // Полноэкранное размытие всего что под overlay
            Positioned.fill(
              child: AnimatedBuilder(
                animation: widget.animation,
                builder: (BuildContext context, Widget? child) {
                  return Opacity(
                    opacity: widget.animation.value,
                    child: child,
                  );
                },
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(
                      sigmaX: UIConstants.blurSigma * 2,
                      sigmaY: UIConstants.blurSigma * 2,
                    ),
                    child: Container(
                      color: Colors.black.withOpacity(0.3),
                    ),
                  ),
                ),
              ),
            ),
            // Контент overlay поверх размытия
            Column(
              children: <Widget>[
                // AppBar с полем поиска
                Container(
                  height: appBarHeight,
                  padding: EdgeInsets.only(
                    top: topPadding,
                    left: 16,
                    right: 16,
                  ),
                  child: AnimatedBuilder(
                    animation: widget.animation,
                    builder: (BuildContext context, Widget? child) {
                      return Opacity(
                        opacity: widget.animation.value,
                        child: child,
                      );
                    },
                    child: Row(
                      children: <Widget>[
                        const SizedBox(width: 44), // Место под лого
                        Expanded(
                          child: Transform.translate(
                            offset: const Offset(0, -6),
                            child: Container(
                              height: 40,
                              decoration: BoxDecoration(
                                color: Colors.white.withOpacity(UIConstants.navBarSelectedOpacity),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: Colors.white.withOpacity(UIConstants.borderOpacity),
                                  width: UIConstants.borderWidth,
                                ),
                              ),
                              child: Row(
                                children: <Widget>[
                                  Padding(
                                    padding: const EdgeInsets.only(left: 12),
                                    child: Icon(
                                      Icons.search,
                                      color: Colors.white.withOpacity(0.6),
                                      size: 20,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TextField(
                                      controller: _searchController,
                                      autofocus: true,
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
                                        border: InputBorder.none,
                                        isDense: true,
                                        contentPadding: EdgeInsets.zero,
                                      ),
                                      onChanged: (String value) {
                                        setState(() {});
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 44), // Место под иконку
                      ],
                    ),
                  ),
                ),
                // Сегментированный контроль (категории)
                AnimatedBuilder(
                  animation: widget.animation,
                  builder: (BuildContext context, Widget? child) {
                    return Opacity(
                      opacity: widget.animation.value,
                      child: child,
                    );
                  },
                  child: Padding(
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
            // Результаты поиска
            Expanded(
              child: AnimatedBuilder(
                animation: widget.animation,
                builder: (BuildContext context, Widget? child) {
                  return Opacity(
                    opacity: widget.animation.value,
                    child: child,
                  );
                },
                child: GestureDetector(
                  onTap: _closeOverlay,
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
            ),
          ],
        ),
      ],
    ),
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
    return GestureDetector(
      onTap: () {
        // TODO: Handle tap
      },
      child: Container(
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
        ),
      ),
    );
  }
}
