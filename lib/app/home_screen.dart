import 'dart:ui';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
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
import '../shared/widgets/search_overlay.dart';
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
  bool _isSearchOverlayOpen = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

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
    _searchFocusNode.dispose();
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
    });
  }

  void _openSearchOverlay() {
    setState(() {
      _isSearchOverlayOpen = true;
    });

    Navigator.of(context).push(
      PageRouteBuilder<void>(
        pageBuilder: (BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
          return SearchOverlay(animation: animation);
        },
        transitionsBuilder: (BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
          return child;
        },
        opaque: false,
      ),
    ).then((_) {
      _searchFocusNode.unfocus();
      setState(() {
        _isSearchOverlayOpen = false;
      });
    });

    // Активируем фокус после того как overlay отрисовался
    Future.delayed(const Duration(milliseconds: 500), () {
      if (_isSearchOverlayOpen) {
        _searchFocusNode.requestFocus();
      }
    });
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
              resizeToAvoidBottomInset: false, // Игнорируем клавиатуру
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
                          right: 16,
                        ),
                        child: Stack(
                          children: <Widget>[
                            // Поле поиска с фиксированными отступами
                            AnimatedPositioned(
                              duration: const Duration(milliseconds: 250),
                              curve: Curves.easeInOut,
                              left: _isSearchOverlayOpen ? 57 : 60,
                              right: _isSearchOverlayOpen ? 57 : 60,
                              top: _isSearchOverlayOpen ? 9 : 12,
                              child: Transform.translate(
                                offset: const Offset(0, -6),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 250),
                                  curve: Curves.easeInOut,
                                  height: _isSearchOverlayOpen ? 46 : 40,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(UIConstants.navBarSelectedOpacity),
                                    borderRadius: BorderRadius.circular(_isSearchOverlayOpen ? 23 : 20),
                                    border: Border.all(
                                      color: Colors.white.withOpacity(UIConstants.borderOpacity),
                                      width: UIConstants.borderWidth,
                                    ),
                                  ),
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      if (!_isSearchOverlayOpen) {
                                        _openSearchOverlay();
                                      }
                                    },
                                    child: AbsorbPointer(
                                      absorbing: !_isSearchOverlayOpen,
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
                                          focusNode: _searchFocusNode,
                                          readOnly: !_isSearchOverlayOpen,
                                          enableInteractiveSelection: _isSearchOverlayOpen,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 14,
                                          ),
                                          decoration: const InputDecoration(
                                            hintText: 'Поиск...',
                                            hintStyle: TextStyle(
                                              color: Color(0x80FFFFFF),
                                              fontSize: 14,
                                            ),
                                            border: InputBorder.none,
                                            enabledBorder: InputBorder.none,
                                            focusedBorder: InputBorder.none,
                                            disabledBorder: InputBorder.none,
                                            errorBorder: InputBorder.none,
                                            focusedErrorBorder: InputBorder.none,
                                            isDense: true,
                                            contentPadding: EdgeInsets.zero,
                                            filled: false,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            ),
                            ),
                            // Иконки поверх
                            Row(
                              children: <Widget>[
                                Transform.translate(
                                  offset: const Offset(6, 0),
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
                                const Spacer(),
                                if (isRoomsTab)
                                  Transform.translate(
                                    offset: const Offset(-6, 0),
                                    child: GestureDetector(
                                      onTap: () {
                                        _roomsKey.currentState?.showCreateRoomDialog();
                                      },
                                      child: SvgPicture.asset(
                                        'assets/icon/Plus.svg',
                                        width: 30,
                                        height: 30,
                                        colorFilter: ColorFilter.mode(
                                          _currentLogoColor,
                                          BlendMode.srcIn,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  GestureDetector(
                                    onTap: () {
                                      if (isProfileTab) {
                                        _profileKey.currentState?.toggleSettings();
                                      } else {
                                        // TODO: Open general settings
                                      }
                                    },
                                    child: isProfileTab
                                        ? SvgPicture.asset(
                                            'assets/icon/Edit.svg',
                                            width: 24,
                                            height: 24,
                                            colorFilter: const ColorFilter.mode(
                                              Colors.white,
                                              BlendMode.srcIn,
                                            ),
                                          )
                                        : const Icon(Icons.settings_outlined, size: 24, color: Colors.white),
                                  ),
                              ],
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
