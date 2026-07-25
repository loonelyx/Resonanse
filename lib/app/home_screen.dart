import 'dart:ui';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../core/audio/local_player_controller.dart';
import '../core/utils/backend_status_service.dart';
import '../core/utils/color_extractor.dart';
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

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  late PageController _pageController;
  int _selectedTabIndex = 1; // Стартуем с Комнат (центр)
  final GlobalKey<RoomsScreenState> _roomsKey = GlobalKey<RoomsScreenState>();
  final GlobalKey<ProfileScreenState> _profileKey =
      GlobalKey<ProfileScreenState>();
  bool _isSearchOverlayOpen = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  List<Color> _albumColors = <Color>[
    const Color(0xFF141414),
    const Color(0xFF0A0A0A),
    const Color(0xFF1A1A1A),
  ];
  String? _lastArtworkPath;

  static const Color _defaultColor = Color(0xFF141414);
  static const Color _defaultColor2 = Color(0xFF0A0A0A);
  static const Color _defaultColor3 = Color(0xFF1A1A1A);
  static const double _defaultColorMix = 0.0;

  // Единый тикер для плавной интерполяции всех цветов.
  // И шейдер, и логотип питаются из одних полей — рассинхрон невозможен.
  Color _lerpColor1 = _defaultColor;
  Color _lerpColor2 = _defaultColor2;
  Color _lerpColor3 = _defaultColor3;
  double _lerpColorMix = _defaultColorMix;

  Color _targetColor1 = _defaultColor;
  Color _targetColor2 = _defaultColor2;
  Color _targetColor3 = _defaultColor3;
  double _targetColorMix = _defaultColorMix;

  late final Ticker _colorTicker;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _selectedTabIndex);
    _colorTicker = createTicker(_onColorTick);
  }

  void _onColorTick(Duration elapsed) {
    const double lerpSpeed = 0.008;
    bool changed = false;

    Color lerped =
        Color.lerp(_lerpColor1, _targetColor1, lerpSpeed) ?? _targetColor1;
    if (lerped != _lerpColor1) {
      _lerpColor1 = lerped;
      changed = true;
    }

    lerped = Color.lerp(_lerpColor2, _targetColor2, lerpSpeed) ?? _targetColor2;
    if (lerped != _lerpColor2) {
      _lerpColor2 = lerped;
      changed = true;
    }

    lerped = Color.lerp(_lerpColor3, _targetColor3, lerpSpeed) ?? _targetColor3;
    if (lerped != _lerpColor3) {
      _lerpColor3 = lerped;
      changed = true;
    }

    final double mixLerp =
        _lerpColorMix + (_targetColorMix - _lerpColorMix) * lerpSpeed;
    if ((mixLerp - _lerpColorMix).abs() > 0.0001) {
      _lerpColorMix = mixLerp;
      changed = true;
    }

    if (changed) {
      setState(() {});
    } else {
      _colorTicker.stop();
    }
  }

  void _ensureColorAnimation() {
    if (_colorTicker.isActive) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_colorTicker.isActive) _colorTicker.start();
    });
  }

  @override
  void dispose() {
    _colorTicker.dispose();
    _pageController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _extractColorsFromArtwork(String? artworkPath) async {
    debugPrint(
      '[HomeScreen] _extractColorsFromArtwork called with: $artworkPath',
    );

    if (artworkPath == null || artworkPath == _lastArtworkPath) {
      debugPrint('[HomeScreen] Skipping: artworkPath is null or same as last');
      return;
    }

    _lastArtworkPath = artworkPath;

    try {
      final File imageFile = File(artworkPath);
      final bool exists = await imageFile.exists();
      debugPrint('[HomeScreen] Image file exists: $exists');

      if (exists) {
        final List<Color> colors =
            await ColorExtractor.extractColorsFromImageProvider(
              FileImage(imageFile),
              dominantCount: 2, // 1 или 2 доминирующих цвета
            );

        debugPrint(
          '[HomeScreen] Extracted colors: ${colors.map((c) => c.toARGB32().toRadixString(16)).join(", ")}',
        );

        if (mounted) {
          setState(() {
            _albumColors = colors;
          });
        }
      }
    } catch (e) {
      debugPrint('[HomeScreen] Error extracting colors: $e');
    }
  }

  void _onTabSelected(int index) {
    debugPrint('Tab selected: $index');
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
    );
  }

  void _onPageChanged(int index) {
    setState(() {
      _selectedTabIndex = index;
      debugPrint('Page changed to: $index');
    });
  }

  void _openSearchOverlay() {
    setState(() {
      _isSearchOverlayOpen = true;
    });

    Navigator.of(context)
        .push(
          PageRouteBuilder<void>(
            pageBuilder:
                (
                  BuildContext context,
                  Animation<double> animation,
                  Animation<double> secondaryAnimation,
                ) {
                  return SearchOverlay(animation: animation);
                },
            transitionsBuilder:
                (
                  BuildContext context,
                  Animation<double> animation,
                  Animation<double> secondaryAnimation,
                  Widget child,
                ) {
                  return child;
                },
            opaque: false,
          ),
        )
        .then((_) {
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

  String _searchPlaceholder(
    RoomController roomController,
    BackendStatusService backendStatus,
  ) {
    if (roomController.isConnecting) {
      return 'Подключение к комнате...';
    }
    if (roomController.hasActiveRoom && !roomController.isConnected) {
      return 'Восстанавливаем комнату...';
    }
    if (roomController.hasActiveRoom && !roomController.isLocallyInSync) {
      return 'Синхронизация...';
    }
    if (backendStatus.isChecking) {
      return 'Проверка сервера...';
    }
    if (backendStatus.error != null) {
      return 'Сервер недоступен';
    }
    return 'Поиск...';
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
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleColorExtraction();
  }

  bool _colorExtractionScheduled = false;

  void _scheduleColorExtraction() {
    // Защита от повторного вызова didChangeDependencies (каскадный вызов при смене темы/локали/MediaQuery).
    if (_colorExtractionScheduled) return;
    _colorExtractionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _colorExtractionScheduled = false;
      if (!mounted) return;
      final LocalPlayerController localPlayer = context
          .read<LocalPlayerController>();
      final RoomController roomController = context.read<RoomController>();
      final String? artworkPath = roomController.hasActiveRoom
          ? roomController.currentTrackArtworkPath
          : localPlayer.currentArtworkPath;
      if (artworkPath != _lastArtworkPath) {
        _extractColorsFromArtwork(artworkPath);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool isProfileTab = _selectedTabIndex == 0;
    final bool isRoomsTab = _selectedTabIndex == 1;

    return Consumer3<
      LocalPlayerController,
      RoomController,
      BackendStatusService
    >(
      builder:
          (
            BuildContext context,
            LocalPlayerController localPlayer,
            RoomController roomController,
            BackendStatusService backendStatus,
            Widget? child,
          ) {
            // Планируем извлечение цветов при смене трека (не в билде)
            final String? artworkPath = roomController.hasActiveRoom
                ? roomController.currentTrackArtworkPath
                : localPlayer.currentArtworkPath;

            if (artworkPath != _lastArtworkPath) {
              _scheduleColorExtraction();
            }

            final bool isPlaying =
                localPlayer.hasTrack || roomController.hasActiveRoom;
            final double targetMix = isPlaying ? 1.0 : 0.0;

            // Задаём цели для интерполяции. _onColorTick плавно подтянет _lerp* к _target*.
            _targetColor1 = isPlaying && _albumColors.isNotEmpty
                ? _albumColors[0]
                : _defaultColor;
            _targetColor2 = isPlaying && _albumColors.length > 1
                ? _albumColors[1]
                : _defaultColor2;
            _targetColor3 = isPlaying && _albumColors.length > 2
                ? _albumColors[2]
                : _defaultColor3;
            _targetColorMix = targetMix;
            if (_lerpColor1 != _targetColor1 ||
                _lerpColor2 != _targetColor2 ||
                _lerpColor3 != _targetColor3 ||
                (_lerpColorMix - _targetColorMix).abs() > 0.0001) {
              _ensureColorAnimation();
            }

            final String searchPlaceholder = _searchPlaceholder(
              roomController,
              backendStatus,
            );

            return Stack(
              children: <Widget>[
                // Shader background — цвета интерполируются в HomeScreen, шейдер только рисует
                Positioned.fill(
                  child: ShaderBackground(
                    color1: _lerpColor1,
                    color2: _lerpColor2,
                    color3: _lerpColor3,
                    colorMix: _lerpColorMix,
                  ),
                ),
                Scaffold(
                  backgroundColor: Colors.transparent,
                  resizeToAvoidBottomInset: true,
                  extendBodyBehindAppBar: true,
                  extendBody: true,
                  appBar: PreferredSize(
                    preferredSize: Size.fromHeight(
                      64 + MediaQuery.of(context).padding.top,
                    ),
                    child: Container(
                      height: 64 + MediaQuery.of(context).padding.top,
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: Colors.white.withValues(
                              alpha: UIConstants.borderOpacity,
                            ),
                            width: UIConstants.borderWidth,
                          ),
                        ),
                      ),
                      child: ClipRect(
                        child: BackdropFilter(
                          filter: ImageFilter.blur(
                            sigmaX: UIConstants.blurSigma,
                            sigmaY: UIConstants.blurSigma,
                          ),
                          child: Container(
                            color: Colors.black.withValues(
                              alpha: UIConstants.blurOpacity,
                            ),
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
                                      duration: const Duration(
                                        milliseconds: 250,
                                      ),
                                      curve: Curves.easeInOut,
                                      height: _isSearchOverlayOpen ? 46 : 40,
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(
                                          alpha:
                                              UIConstants.navBarSelectedOpacity,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          _isSearchOverlayOpen ? 23 : 20,
                                        ),
                                        border: Border.all(
                                          color: Colors.white.withValues(
                                            alpha: UIConstants.borderOpacity,
                                          ),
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
                                                padding: const EdgeInsets.only(
                                                  left: 12,
                                                ),
                                                child: Icon(
                                                  Icons.search,
                                                  color: Colors.white
                                                      .withValues(alpha: 0.6),
                                                  size: 20,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: TextField(
                                                  controller: _searchController,
                                                  focusNode: _searchFocusNode,
                                                  readOnly:
                                                      !_isSearchOverlayOpen,
                                                  enableInteractiveSelection:
                                                      _isSearchOverlayOpen,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 14,
                                                  ),
                                                  decoration: InputDecoration(
                                                    hintText: searchPlaceholder,
                                                    hintStyle: const TextStyle(
                                                      color: Color(0x80FFFFFF),
                                                      fontSize: 14,
                                                    ),
                                                    border: InputBorder.none,
                                                    enabledBorder:
                                                        InputBorder.none,
                                                    focusedBorder:
                                                        InputBorder.none,
                                                    disabledBorder:
                                                        InputBorder.none,
                                                    errorBorder:
                                                        InputBorder.none,
                                                    focusedErrorBorder:
                                                        InputBorder.none,
                                                    isDense: true,
                                                    contentPadding:
                                                        EdgeInsets.zero,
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
                                          color: _lerpColor1,
                                        ),
                                      ),
                                    ),
                                    const Spacer(),
                                    if (isRoomsTab)
                                      Transform.translate(
                                        offset: const Offset(-3, 0),
                                        child: GestureDetector(
                                          onTap: () {
                                            _roomsKey.currentState
                                                ?.showCreateRoomDialog();
                                          },
                                          child: SvgPicture.asset(
                                            'assets/icon/Plus.svg',
                                            width: 36,
                                            height: 36,
                                            colorFilter: ColorFilter.mode(
                                              _lerpColor1,
                                              BlendMode.srcIn,
                                            ),
                                          ),
                                        ),
                                      )
                                    else
                                      GestureDetector(
                                        onTap: () {
                                          if (isProfileTab) {
                                            _profileKey.currentState
                                                ?.toggleSettings();
                                          } else {
                                            // TODO: Open general settings
                                          }
                                        },
                                        child: isProfileTab
                                            ? SvgPicture.asset(
                                                'assets/icon/Edit.svg',
                                                width: 24,
                                                height: 24,
                                                colorFilter:
                                                    const ColorFilter.mode(
                                                      Colors.white,
                                                      BlendMode.srcIn,
                                                    ),
                                              )
                                            : const Icon(
                                                Icons.settings_outlined,
                                                size: 24,
                                                color: Colors.white,
                                              ),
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
                          builder:
                              (
                                BuildContext context,
                                RoomController roomController,
                                LocalPlayerController localPlayer,
                                Widget? child,
                              ) {
                                return ScrollConfiguration(
                                  behavior: ScrollConfiguration.of(context)
                                      .copyWith(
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
                        icon: _buildNavIcon(
                          'assets/icon/Profile.svg',
                          selected: false,
                        ),
                        selectedIcon: _buildNavIcon(
                          'assets/icon/Profile.svg',
                          selected: true,
                        ),
                        label: 'Профиль',
                      ),
                      CustomNavigationDestination(
                        icon: _buildNavIcon(
                          'assets/icon/Rooms.svg',
                          selected: false,
                        ),
                        selectedIcon: _buildNavIcon(
                          'assets/icon/Rooms.svg',
                          selected: true,
                        ),
                        label: 'Комнаты',
                      ),
                      CustomNavigationDestination(
                        icon: _buildNavIcon(
                          'assets/icon/Library.svg',
                          selected: false,
                        ),
                        selectedIcon: _buildNavIcon(
                          'assets/icon/Library.svg',
                          selected: true,
                        ),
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
                    builder:
                        (
                          BuildContext context,
                          RoomController roomController,
                          LocalPlayerController localPlayer,
                          Widget? child,
                        ) {
                          if (!roomController.hasActiveRoom &&
                              !localPlayer.hasTrack) {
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
