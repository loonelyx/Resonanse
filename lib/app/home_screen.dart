import 'dart:ui';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../core/audio/local_player_controller.dart';
import '../core/utils/color_extractor.dart';
import '../features/library/library_controller.dart';
import '../features/library/library_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/rooms/rooms_screen.dart';
import '../features/rooms/room_controller.dart';
import '../shared/widgets/mini_player.dart';
import '../shared/widgets/custom_navigation_bar.dart';
import '../shared/widgets/shader_background.dart';
import 'constants.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  late PageController _pageController;
  int _selectedTabIndex = 1; // Стартуем с Комнат (центр)
  final GlobalKey<RoomsScreenState> _roomsKey = GlobalKey<RoomsScreenState>();
  final GlobalKey<ProfileScreenState> _profileKey = GlobalKey<ProfileScreenState>();
  final TextEditingController _searchController = TextEditingController();
  int _searchCategoryIndex = 0; // 0 = Все, 1 = Первая категория, 2 = Вторая, и т.д.

  List<Color> _albumColors = <Color>[
    const Color(0xFF141414),
    const Color(0xFF0A0A0A),
    const Color(0xFF1A1A1A),
  ];
  String? _lastArtworkPath;

  // Для плавной интерполяции цвета буквы "R"
  static const Color _defaultLogoColor = Color(0xFF141414);
  Color _currentLogoColor = _defaultLogoColor;
  Color _targetLogoColor = _defaultLogoColor;
  late Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _selectedTabIndex);
    _ticker = createTicker((Duration elapsed) {
      setState(() {
        _updateLogoColor();
      });
    });
    _ticker.start();
  }

  @override
  void dispose() {
    _pageController.dispose();
    _ticker.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _updateLogoColor() {
    // Плавная интерполяция к целевому цвету (та же скорость что и шейдер)
    const double lerpSpeed = 0.008;
    _currentLogoColor = Color.lerp(_currentLogoColor, _targetLogoColor, lerpSpeed) ?? _targetLogoColor;
  }

  Future<void> _extractColorsFromArtwork(String? artworkPath) async {
    print('[HomeScreen] _extractColorsFromArtwork called with: $artworkPath');

    if (artworkPath == null || artworkPath == _lastArtworkPath) {
      print('[HomeScreen] Skipping: artworkPath is null or same as last');
      return;
    }

    _lastArtworkPath = artworkPath;

    try {
      final File imageFile = File(artworkPath);
      final bool exists = await imageFile.exists();
      print('[HomeScreen] Image file exists: $exists');

      if (exists) {
        final List<Color> colors = await ColorExtractor.extractColorsFromImageProvider(
          FileImage(imageFile),
          dominantCount: 2, // 1 или 2 доминирующих цвета
        );

        print('[HomeScreen] Extracted colors: ${colors.map((c) => c.value.toRadixString(16)).join(", ")}');

        if (mounted) {
          setState(() {
            _albumColors = colors;
          });
        }
      }
    } catch (e) {
      print('[HomeScreen] Error extracting colors: $e');
    }
  }

  void _onTabSelected(int index) {
    print('Tab selected: $index');
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
    );
  }

  void _onPageChanged(int index) {
    setState(() {
      _selectedTabIndex = index;
      print('Page changed to: $index');
      // Очищаем поиск при смене вкладки
      _searchController.clear();
      _searchCategoryIndex = 0;
      _handleSearchClear();
    });
  }

  List<String> _getSearchCategories() {
    if (_selectedTabIndex == 0) {
      // Профиль
      return <String>['Все', 'Друзья', 'Недавние'];
    } else if (_selectedTabIndex == 1) {
      // Комнаты
      return <String>['Все', 'Активные', 'Мои'];
    } else {
      // Библиотека
      return <String>['Все', 'Треки', 'Плейлисты'];
    }
  }

  void _handleSearchChange(String value) {
    if (_selectedTabIndex == 2) {
      // Библиотека - поиск треков
      final library = Provider.of<LibraryController>(context, listen: false);
      library.setSearchQuery(value);
    } else if (_selectedTabIndex == 1) {
      // Комнаты - поиск комнат (TODO)
      // final rooms = Provider.of<RoomController>(context, listen: false);
      // rooms.setSearchQuery(value);
    } else if (_selectedTabIndex == 0) {
      // Профиль - поиск друзей (TODO)
      // final profile = Provider.of<ProfileController>(context, listen: false);
      // profile.setSearchQuery(value);
    }
  }

  void _handleSearchClear() {
    if (_selectedTabIndex == 2) {
      // Библиотека
      final library = Provider.of<LibraryController>(context, listen: false);
      library.setSearchQuery('');
    } else if (_selectedTabIndex == 1) {
      // Комнаты (TODO)
    } else if (_selectedTabIndex == 0) {
      // Профиль (TODO)
    }
  }

  Widget _buildNavIcon(String assetPath, {required bool selected}) {
    return SvgPicture.asset(
      assetPath,
      width: 24,
      height: 24,
      colorFilter: ColorFilter.mode(
        selected ? Colors.white : Colors.white60,
        BlendMode.srcIn,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isProfileTab = _selectedTabIndex == 0;
    final bool isRoomsTab = _selectedTabIndex == 1;
    final bool isLibraryTab = _selectedTabIndex == 2;

    return Consumer2<LocalPlayerController, RoomController>(
      builder: (BuildContext context, LocalPlayerController localPlayer, RoomController roomController, Widget? child) {
        // Извлекаем цвета из обложки при смене трека
        final String? artworkPath = roomController.hasActiveRoom
            ? roomController.currentTrackArtworkPath
            : localPlayer.currentArtworkPath;

        if (artworkPath != _lastArtworkPath) {
          _extractColorsFromArtwork(artworkPath);
        }

        final bool isPlaying = localPlayer.hasTrack || roomController.hasActiveRoom;
        final double colorMix = isPlaying ? 1.0 : 0.0;

        // Обновляем целевой цвет для буквы "R"
        _targetLogoColor = isPlaying && _albumColors.isNotEmpty
            ? _albumColors[0]
            : _defaultLogoColor;

        return Stack(
          children: <Widget>[
            // Shader background with animated color transition
            Positioned.fill(
              child: AnimatedSwitcher(
                duration: const Duration(seconds: 2),
                child: ShaderBackground(
                  key: ValueKey<String>(_lastArtworkPath ?? 'default'),
                  color1: _albumColors.isNotEmpty ? _albumColors[0] : const Color(0xFF141414),
                  color2: _albumColors.length > 1 ? _albumColors[1] : const Color(0xFF0A0A0A),
                  color3: _albumColors.length > 2 ? _albumColors[2] : const Color(0xFF1A1A1A),
                  colorMix: colorMix,
                ),
              ),
            ),
            Scaffold(
              backgroundColor: Colors.transparent,
              extendBodyBehindAppBar: true,
              extendBody: true,
              appBar: PreferredSize(
                preferredSize: Size.fromHeight(64 + MediaQuery.of(context).padding.top),
                child: Container(
                  height: 64 + MediaQuery.of(context).padding.top,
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
                          top: MediaQuery.of(context).padding.top,
                          left: 16,
                          right: 8,
                        ),
                        child: Row(
                          children: <Widget>[
                            Transform.translate(
                              offset: const Offset(2, -6),
                              child: Text(
                                'R',
                                style: TextStyle(
                                  fontSize: 36,
                                  fontWeight: FontWeight.w100,
                                  fontFamily: 'Sonic',
                                  color: _currentLogoColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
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
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: isProfileTab
                                        ? 'Поиск друзей...'
                                        : isRoomsTab
                                            ? 'Поиск комнат...'
                                            : 'Поиск треков...',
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
                                                _searchCategoryIndex = 0;
                                              });
                                              _handleSearchClear();
                                            },
                                          )
                                        : null,
                                    border: InputBorder.none,
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                                  ),
                                  onChanged: (String value) {
                                    setState(() {});
                                    _handleSearchChange(value);
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (isRoomsTab)
                              IconButton(
                                tooltip: 'Создать комнату',
                                onPressed: () {
                                  _roomsKey.currentState?.showCreateRoomDialog();
                                },
                                icon: SvgPicture.asset(
                                  'assets/icon/Add.svg',
                                  width: 24,
                                  height: 24,
                                  colorFilter: const ColorFilter.mode(
                                    Colors.white,
                                    BlendMode.srcIn,
                                  ),
                                ),
                              )
                            else
                              IconButton(
                                tooltip: 'Настройки',
                                onPressed: () {
                                  if (isProfileTab) {
                                    _profileKey.currentState?.toggleSettings();
                                  } else {
                                    // TODO: Open general settings
                                  }
                                },
                                icon: isProfileTab
                                    ? SvgPicture.asset(
                                        'assets/icon/Edit.svg',
                                        width: 24,
                                        height: 24,
                                        colorFilter: const ColorFilter.mode(
                                          Colors.white,
                                          BlendMode.srcIn,
                                        ),
                                      )
                                    : const Icon(Icons.settings_outlined, size: 24),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              body: Column(
            children: <Widget>[
              // Категории поиска (показываются только если есть текст в поиске)
              if (_searchController.text.isNotEmpty)
                Container(
                  height: 48,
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
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          itemCount: _getSearchCategories().length,
                          itemBuilder: (BuildContext context, int index) {
                            final bool isSelected = _searchCategoryIndex == index;
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _searchCategoryIndex = index;
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? Colors.white.withOpacity(0.2)
                                        : Colors.white.withOpacity(0.05),
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: isSelected
                                          ? Colors.white.withOpacity(0.3)
                                          : Colors.white.withOpacity(0.1),
                                      width: 1,
                                    ),
                                  ),
                                  child: Center(
                                    child: Text(
                                      _getSearchCategories()[index],
                                      style: TextStyle(
                                        color: isSelected ? Colors.white : Colors.white70,
                                        fontSize: 14,
                                        fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                                      ),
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
              Expanded(
                child: Consumer2<RoomController, LocalPlayerController>(
                  builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
                    return ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context).copyWith(
                        physics: const ClampingScrollPhysics(),
                        overscroll: false,
                      ),
                      child: PageView(
                        controller: _pageController,
                        onPageChanged: _onPageChanged,
                        physics: const ClampingScrollPhysics(),
                        children: <Widget>[
                          ProfileScreen(key: _profileKey),
                          RoomsScreen(key: _roomsKey),
                          const LibraryScreen(),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          bottomNavigationBar: CustomNavigationBar(
            selectedIndex: _selectedTabIndex,
            onDestinationSelected: _onTabSelected,
            destinations: <CustomNavigationDestination>[
              CustomNavigationDestination(
                icon: _buildNavIcon('assets/icon/Profile.svg', selected: false),
                selectedIcon: _buildNavIcon('assets/icon/Profile.svg', selected: true),
                label: 'Профиль',
              ),
              CustomNavigationDestination(
                icon: _buildNavIcon('assets/icon/Rooms.svg', selected: false),
                selectedIcon: _buildNavIcon('assets/icon/Rooms.svg', selected: true),
                label: 'Комнаты',
              ),
              CustomNavigationDestination(
                icon: _buildNavIcon('assets/icon/Library.svg', selected: false),
                selectedIcon: _buildNavIcon('assets/icon/Library.svg', selected: true),
                label: 'Библиотека',
              ),
            ],
          ),
            ),
            // Mini-player внизу
            Positioned(
              bottom: 92 + MediaQuery.of(context).padding.bottom,
              left: 0,
              right: 0,
              child: Consumer2<RoomController, LocalPlayerController>(
                builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
                  if (!roomController.hasActiveRoom && !localPlayer.hasTrack) {
                    return const SizedBox.shrink();
                  }
                  return const IgnorePointer(
                    ignoring: false,
                    child: MiniPlayer(),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
