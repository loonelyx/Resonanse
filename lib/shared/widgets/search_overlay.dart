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
  final FocusNode _focusNode = FocusNode();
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
    // Автофокус на поле поиска при открытии
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _closeOverlay() async {
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final double topPadding = MediaQuery.of(context).padding.top;
    final double appBarHeight = 64 + topPadding;
    final double searchFieldTop = topPadding + 9 - 6; // top padding + позиция AnimatedPositioned + Transform offset
    final double searchFieldHeight = 46; // Увеличенная высота при открытом overlay
    final double searchFieldLeft = 16 + 57; // AppBar padding + AnimatedPositioned left
    final double searchFieldRight = 16 + 57; // AppBar padding + AnimatedPositioned right

    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: <Widget>[
            // Размытие всего экрана КРОМЕ поля поиска
            Positioned.fill(
              child: AnimatedBuilder(
                animation: widget.animation,
                builder: (BuildContext context, Widget? child) {
                  return Opacity(
                    opacity: widget.animation.value,
                    child: child,
                  );
                },
                child: ClipPath(
                  clipper: SearchFieldClipper(
                    searchFieldTop: searchFieldTop,
                    searchFieldHeight: searchFieldHeight,
                    searchFieldLeft: searchFieldLeft,
                    searchFieldRight: searchFieldRight,
                  ),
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
            ),
            // Невидимый TextField поверх поля поиска для ввода
            Positioned(
              left: searchFieldLeft,
              right: searchFieldRight,
              top: searchFieldTop,
              height: searchFieldHeight,
              child: AnimatedBuilder(
                animation: widget.animation,
                builder: (BuildContext context, Widget? child) {
                  return Opacity(
                    opacity: widget.animation.value,
                    child: child,
                  );
                },
                child: TextField(
                  controller: _searchController,
                  focusNode: _focusNode,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                  ),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.only(left: 44, right: 12, top: 12, bottom: 12),
                    hintText: '',
                    hintStyle: TextStyle(
                      color: Colors.white.withOpacity(0.5),
                      fontSize: 14,
                    ),
                  ),
                  onChanged: (String value) {
                    setState(() {});
                  },
                ),
              ),
            ),
            // Контент overlay поверх размытия
            Column(
              children: <Widget>[
                // Пустое место под AppBar (он остаётся на месте с полем поиска)
                SizedBox(height: appBarHeight),
                // Сегментированный контроль (категории)
                AnimatedBuilder(
                  animation: widget.animation,
                  builder: (BuildContext context, Widget? child) {
                    return Opacity(
                      opacity: widget.animation.value,
                      child: child,
                    );
                  },
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
                  child: _buildSearchResults(),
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

// CustomClipper для вырезания области поля поиска из размытия
class SearchFieldClipper extends CustomClipper<Path> {
  SearchFieldClipper({
    required this.searchFieldTop,
    required this.searchFieldHeight,
    required this.searchFieldLeft,
    required this.searchFieldRight,
  });

  final double searchFieldTop;
  final double searchFieldHeight;
  final double searchFieldLeft;
  final double searchFieldRight;

  @override
  Path getClip(Size size) {
    final Path path = Path();

    // Весь экран
    path.addRect(Rect.fromLTWH(0, 0, size.width, size.height));

    // Вырезаем прямоугольник поля поиска
    final double searchFieldWidth = size.width - searchFieldLeft - searchFieldRight;
    path.addRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          searchFieldLeft,
          searchFieldTop,
          searchFieldWidth,
          searchFieldHeight,
        ),
        const Radius.circular(23), // Увеличенный радиус для открытого состояния
      ),
    );

    path.fillType = PathFillType.evenOdd;
    return path;
  }

  @override
  bool shouldReclip(SearchFieldClipper oldClipper) {
    return searchFieldTop != oldClipper.searchFieldTop ||
        searchFieldHeight != oldClipper.searchFieldHeight ||
        searchFieldLeft != oldClipper.searchFieldLeft ||
        searchFieldRight != oldClipper.searchFieldRight;
  }
}
