import 'dart:ui';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../core/audio/local_player_controller.dart';
import '../core/utils/color_extractor.dart';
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

class _HomeScreenState extends State<HomeScreen> {
  late PageController _pageController;
  int _selectedTabIndex = 1; // Стартуем с Комнат (центр)
  final GlobalKey<RoomsScreenState> _roomsKey = GlobalKey<RoomsScreenState>();
  final GlobalKey<ProfileScreenState> _profileKey = GlobalKey<ProfileScreenState>();

  List<Color> _albumColors = <Color>[
    const Color(0xFF141414),
    const Color(0xFF0A0A0A),
    const Color(0xFF1A1A1A),
  ];
  String? _lastArtworkPath;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _selectedTabIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _extractColorsFromArtwork(String? artworkPath) async {
    if (artworkPath == null || artworkPath == _lastArtworkPath) {
      return;
    }

    _lastArtworkPath = artworkPath;

    try {
      final File imageFile = File(artworkPath);
      if (await imageFile.exists()) {
        final List<Color> colors = await ColorExtractor.extractColorsFromImageProvider(
          FileImage(imageFile),
        );

        if (mounted) {
          setState(() {
            _albumColors = colors;
          });
        }
      }
    } catch (e) {
      print('Error extracting colors: $e');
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
            // Фоновое изображение (закомментировано)
            // Positioned.fill(
            //   child: Image.asset(
            //     'assets/9cd1b1a02951f3d73322033017e7cd7b.jpg',
            //     fit: BoxFit.cover,
            //   ),
            // ),
            Scaffold(
              backgroundColor: Colors.transparent,
              extendBodyBehindAppBar: true,
              extendBody: true,
              appBar: PreferredSize(
                preferredSize: const Size.fromHeight(64),
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: UIConstants.blurSigma, sigmaY: UIConstants.blurSigma),
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(UIConstants.blurOpacity),
                        border: Border(
                          bottom: BorderSide(
                            color: Colors.white.withOpacity(UIConstants.borderOpacity),
                            width: UIConstants.borderWidth,
                          ),
                        ),
                      ),
                      child: AppBar(
                        backgroundColor: Colors.transparent,
                        elevation: 0,
                        toolbarHeight: 64,
                        titleSpacing: 16,
                        title: Transform.translate(
                          offset: const Offset(0, -6),
                          child: const Text(
                            'Resonanse',
                            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
                          ),
                        ),
                        actions: isRoomsTab
                            ? <Widget>[
                                Transform.translate(
                                  offset: const Offset(0, -8),
                                  child: IconButton(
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
                                  ),
                                ),
                              ]
                            : isLibraryTab
                                ? <Widget>[
                                    Transform.translate(
                                      offset: const Offset(0, -8),
                                      child: IconButton(
                                        tooltip: 'Поиск',
                                        onPressed: () {
                                          // TODO: Implement search
                                        },
                                        icon: const Icon(Icons.search, size: 24),
                                      ),
                                    ),
                                  ]
                                : isProfileTab
                                    ? <Widget>[
                                        Transform.translate(
                                          offset: const Offset(0, -8),
                                          child: IconButton(
                                            tooltip: 'Настройки',
                                            onPressed: () {
                                              _profileKey.currentState?.toggleSettings();
                                            },
                                            icon: SvgPicture.asset(
                                              'assets/icon/Edit.svg',
                                              width: 24,
                                              height: 24,
                                              colorFilter: const ColorFilter.mode(
                                                Colors.white,
                                                BlendMode.srcIn,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ]
                                    : null,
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
                        physics: const ClampingScrollPhysics(), // 🎯 PHYSICS: Отключаем overscroll эффект на PageView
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
              bottom: 92,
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