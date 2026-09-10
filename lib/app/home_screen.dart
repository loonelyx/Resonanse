import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../core/audio/local_player_controller.dart';
import '../core/utils/backend_status_service.dart';
import '../core/utils/auth_service.dart';
import '../core/utils/catalog_service.dart';
import '../core/utils/color_extractor.dart';
import '../core/utils/device_performance_service.dart';
import '../core/utils/ui_color_utils.dart';
import '../features/library/library_screen.dart';
import '../features/library/library_controller.dart';
import '../features/library/models/catalog_track.dart';
import '../features/profile/profile_screen.dart';
import '../features/rooms/rooms_screen.dart';
import '../features/rooms/room_controller.dart';
import '../shared/widgets/app_status_orb.dart';
import '../shared/widgets/custom_navigation_bar.dart';
import '../shared/widgets/full_player_screen.dart';
import '../shared/widgets/mini_player.dart';
import '../shared/widgets/optional_blur.dart';
import '../shared/widgets/performance_settings_sheet.dart';
import '../shared/widgets/shader_background.dart';
import '../shared/widgets/search_overlay.dart';
import 'constants.dart';

@visibleForTesting
const bool homePageContentUsesSelectorChild = true;

typedef _HomeVisualState = ({
  bool usesRoomPlayback,
  String? artworkPath,
  String? trackKey,
  bool hasPlaybackIntent,
  bool backendInitialCheck,
  bool backendConnected,
  bool roomConnecting,
  bool roomHasActive,
  bool roomConnected,
  bool roomInSync,
});

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  late PageController _pageController;
  int _selectedTabIndex = 1; // Стартуем с Комнат (центр)
  final GlobalKey<RoomsScreenState> _roomsKey = GlobalKey<RoomsScreenState>();
  final GlobalKey<ProfileScreenState> _profileKey =
      GlobalKey<ProfileScreenState>();
  bool _isSearchOverlayOpen = false;
  final TextEditingController _searchController = TextEditingController();
  String _cachedSearchQuery = '';
  List<CatalogTrack> _cachedSearchTracks = const <CatalogTrack>[];
  late final AnimationController _playerChromeController;
  bool _isFullPlayerOpen = false;
  bool _isStatusCenterOpen = false;

  ArtworkPalette _albumPalette = ColorExtractor.defaultPalette();
  String? _paletteRequestKey;
  String? _paletteReadyKey;
  String? _paletteTargetKey;
  bool _paletteReadyIsFallback = true;
  bool _paletteTargetIsFallback = true;
  int _paletteRequestGeneration = 0;

  static const Color _defaultColor = Color(0xFF141414);
  static const Color _defaultColor2 = Color(0xFF0A0A0A);
  static const Color _defaultColor3 = Color(0xFF1A1A1A);
  static const double _defaultColorMix = 0.0;

  // Единый тикер для плавной интерполяции всех цветов. Акцент верхнего бара
  // интерполируется отдельно: tone mapping применяется только к стабильной
  // цели, а не повторно к каждому промежуточному кадру.
  Color _lerpColor1 = _defaultColor;
  Color _lerpColor2 = _defaultColor2;
  Color _lerpColor3 = _defaultColor3;
  double _lerpColorMix = _defaultColorMix;
  double _lerpSecondaryInfluence = 0;
  double _lerpTertiaryInfluence = 0;
  Color _lerpTopBarAccent = UiColorUtils.neutralTopBarAccent;

  Color _targetColor1 = _defaultColor;
  Color _targetColor2 = _defaultColor2;
  Color _targetColor3 = _defaultColor3;
  double _targetColorMix = _defaultColorMix;
  double _targetSecondaryInfluence = 0;
  double _targetTertiaryInfluence = 0;
  Color _targetTopBarAccent = UiColorUtils.neutralTopBarAccent;

  late final Ticker _colorTicker;
  final ValueNotifier<int> _colorFrame = ValueNotifier<int>(0);
  final ValueNotifier<Color> _topBarAccentFrame = ValueNotifier<Color>(
    UiColorUtils.neutralTopBarAccent,
  );
  Duration? _lastColorTick;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _selectedTabIndex);
    _colorTicker = createTicker(_onColorTick);
    _playerChromeController = AnimationController(
      vsync: this,
      duration: fullPlayerEnterDuration,
      reverseDuration: fullPlayerExitDuration,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _roomsKey.currentState?.setPageVisibility(_selectedTabIndex == 1);
      unawaited(_hydrateCatalogLibrary());
    });
    AuthService.instance.addListener(_handleAuthSessionChanged);
  }

  void _handleAuthSessionChanged() {
    if (AuthService.instance.hasRemoteSession) {
      unawaited(_hydrateCatalogLibrary());
    }
  }

  Future<void> _hydrateCatalogLibrary() async {
    if (!AuthService.instance.hasRemoteSession) return;
    try {
      final library = context.read<LibraryController>();
      await library.initialize();
      final List<CatalogTrack> tracks = await CatalogService.library();
      if (!mounted) return;
      await library.hydrateCatalogTracks(tracks);
    } catch (_) {
      // The local library remains usable offline. BackendStatusService already
      // owns the visible connectivity state and retry loop.
    }
  }

  void _onColorTick(Duration elapsed) {
    // The palette crossfade drives three ValueListenableBuilders. On a 120 Hz
    // panel an uncapped ticker fired 120 increments per second for a transition
    // that is visually complete in ~1.2 s — the shader behind it is already
    // capped the same way. The cap is on the *published* frame, not on the
    // interpolation: lerpSpeed is derived from real elapsed time, so the fade
    // takes exactly as long as before.
    final Duration minimumInterval = _minimumColorFrameInterval;
    if (_lastColorTick != null && elapsed - _lastColorTick! < minimumInterval) {
      return;
    }
    final double elapsedSeconds = _lastColorTick == null
        ? 1 / 60
        : (elapsed - _lastColorTick!).inMicroseconds /
              Duration.microsecondsPerSecond;
    _lastColorTick = elapsed;
    final double equivalentFrames = (elapsedSeconds * 60).clamp(0.25, 60);
    // Roughly 95% of a palette transition completes in 1.2 seconds and 99%
    // in under two seconds at 60 Hz. This keeps crossfades smooth without
    // leaving the previous cover visible for several seconds.
    final double lerpSpeed =
        1 - math.pow(1 - 0.04, equivalentFrames).toDouble();
    bool changed = false;

    Color lerped = _lerpVisibleColor(_lerpColor1, _targetColor1, lerpSpeed);
    if (lerped != _lerpColor1) {
      _lerpColor1 = lerped;
      changed = true;
    }

    lerped = _lerpVisibleColor(_lerpColor2, _targetColor2, lerpSpeed);
    if (lerped != _lerpColor2) {
      _lerpColor2 = lerped;
      changed = true;
    }

    lerped = _lerpVisibleColor(_lerpColor3, _targetColor3, lerpSpeed);
    if (lerped != _lerpColor3) {
      _lerpColor3 = lerped;
      changed = true;
    }

    lerped = _lerpVisibleColor(
      _lerpTopBarAccent,
      _targetTopBarAccent,
      lerpSpeed,
    );
    if (lerped != _lerpTopBarAccent) {
      _lerpTopBarAccent = lerped;
      _topBarAccentFrame.value = lerped;
      changed = true;
    }

    final double mixLerp =
        _lerpColorMix + (_targetColorMix - _lerpColorMix) * lerpSpeed;
    if ((mixLerp - _lerpColorMix).abs() > 0.0001) {
      _lerpColorMix = mixLerp;
      changed = true;
    } else if (_lerpColorMix != _targetColorMix) {
      _lerpColorMix = _targetColorMix;
      changed = true;
    }

    final double secondaryInfluence = _lerpVisibleDouble(
      _lerpSecondaryInfluence,
      _targetSecondaryInfluence,
      lerpSpeed,
    );
    if (secondaryInfluence != _lerpSecondaryInfluence) {
      _lerpSecondaryInfluence = secondaryInfluence;
      changed = true;
    }

    final double tertiaryInfluence = _lerpVisibleDouble(
      _lerpTertiaryInfluence,
      _targetTertiaryInfluence,
      lerpSpeed,
    );
    if (tertiaryInfluence != _lerpTertiaryInfluence) {
      _lerpTertiaryInfluence = tertiaryInfluence;
      changed = true;
    }

    // Если во время затухания успела подготовиться палитра другого источника,
    // подменяем её только после достижения полностью нейтрального фона. Такая
    // смена невидима и не искажает цвет уходящего комнатного трека.
    if (_targetColorMix <= 0.001 &&
        _lerpColorMix <= 0.001 &&
        _paletteReadyKey == _paletteRequestKey &&
        _paletteTargetKey != _paletteReadyKey) {
      _snapToReadyPalette();
    }

    if (changed) {
      _colorFrame.value += 1;
    } else {
      _colorTicker.stop();
      _lastColorTick = null;
    }
  }

  /// Minimum gap between published palette frames.
  ///
  /// Matches [ShaderBackground]'s own cap: the crossfade and the shader it feeds
  /// are one visual effect, so throttling only one of them would be pointless.
  Duration get _minimumColorFrameInterval =>
      DevicePerformanceService.isLowEndDevice
      ? const Duration(milliseconds: 33)
      : const Duration(milliseconds: 16);

  Color _lerpVisibleColor(Color current, Color target, double amount) {
    final Color next = Color.lerp(current, target, amount) ?? target;
    return next.toARGB32() == target.toARGB32() ? target : next;
  }

  double _lerpVisibleDouble(double current, double target, double amount) {
    final double next = current + (target - current) * amount;
    return (next - target).abs() < 0.001 ? target : next;
  }

  void _setReadyPaletteAsTarget() {
    _targetColor1 = _albumPalette.colors[0];
    _targetColor2 = _albumPalette.colors[1];
    _targetColor3 = _albumPalette.colors[2];
    _targetSecondaryInfluence = _albumPalette.secondaryInfluence;
    _targetTertiaryInfluence = _albumPalette.tertiaryInfluence;
    _paletteTargetIsFallback = _paletteReadyIsFallback;
    _paletteTargetKey = _paletteReadyKey;
  }

  void _snapToReadyPalette() {
    _setReadyPaletteAsTarget();
    _lerpColor1 = _targetColor1;
    _lerpColor2 = _targetColor2;
    _lerpColor3 = _targetColor3;
    _lerpSecondaryInfluence = _targetSecondaryInfluence;
    _lerpTertiaryInfluence = _targetTertiaryInfluence;
    _targetTopBarAccent = UiColorUtils.neutralTopBarAccent;
    _lerpTopBarAccent = UiColorUtils.neutralTopBarAccent;
  }

  void _ensureColorAnimation() {
    if (_colorTicker.isActive) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_colorTicker.isActive) {
        _lastColorTick = null;
        _colorTicker.start();
      }
    });
  }

  @override
  void dispose() {
    AuthService.instance.removeListener(_handleAuthSessionChanged);
    _colorTicker.dispose();
    _playerChromeController.dispose();
    _colorFrame.dispose();
    _topBarAccentFrame.dispose();
    _pageController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _schedulePaletteExtraction({
    required String requestKey,
    required String? artworkPath,
  }) {
    if (_paletteRequestKey == requestKey) return;

    _paletteRequestKey = requestKey;
    final int generation = ++_paletteRequestGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _paletteRequestGeneration) return;
      unawaited(
        _extractColorsFromArtwork(
          requestKey: requestKey,
          artworkPath: artworkPath,
          generation: generation,
        ),
      );
    });
  }

  Future<void> _extractColorsFromArtwork({
    required String requestKey,
    required String? artworkPath,
    required int generation,
  }) async {
    ArtworkPalette palette = ColorExtractor.defaultPalette();
    bool hasRealPalette = false;
    try {
      if (artworkPath != null) {
        final File imageFile = File(artworkPath);
        if (await imageFile.exists()) {
          final ArtworkPalette? extracted =
              await ColorExtractor.tryExtractPaletteFromImageProvider(
                ResizeImage(FileImage(imageFile), width: 160, height: 160),
                // Artwork files are written to content-addressed paths, so the
                // path identifies the pixels: returning to a track that played
                // earlier serves the palette from memory instead of re-running
                // the k-means pass.
                cacheKey: artworkPath,
              );
          if (extracted != null) {
            palette = extracted;
            hasRealPalette = true;
          }
        }
      }
    } catch (error) {
      debugPrint('[HomeScreen] Artwork palette error: $error');
    }

    assert(() {
      debugPrint(
        '[Palette] real=$hasRealPalette path=$artworkPath '
        'colors=${palette.colors.map((Color color) => '#${color.toARGB32().toRadixString(16).padLeft(8, '0')}').join(',')} '
        'shares=${palette.shares.map((double share) => share.toStringAsFixed(3)).join(',')} '
        'secondary=${palette.secondaryInfluence.toStringAsFixed(3)} '
        'tertiary=${palette.tertiaryInfluence.toStringAsFixed(3)}',
      );
      return true;
    }());

    if (!mounted ||
        generation != _paletteRequestGeneration ||
        requestKey != _paletteRequestKey) {
      return;
    }
    setState(() {
      _albumPalette = palette;
      _paletteReadyIsFallback = !hasRealPalette;
      _paletteReadyKey = requestKey;
    });
  }

  void _onTabSelected(int index) {
    assert(() {
      debugPrint('Tab selected: $index');
      return true;
    }());
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
    );
  }

  Future<void> _openFullPlayer() async {
    if (_isFullPlayerOpen || !mounted) return;
    setState(() => _isFullPlayerOpen = true);
    _animatePlayerChrome(hidden: true);

    try {
      await Navigator.of(context).push(fullPlayerRoute());
    } finally {
      if (mounted) {
        setState(() => _isFullPlayerOpen = false);
        if (!_isStatusCenterOpen) _animatePlayerChrome(hidden: false);
      }
    }
  }

  void _onStatusCenterVisibilityChanged(bool visible) {
    if (!mounted || _isStatusCenterOpen == visible) return;
    setState(() => _isStatusCenterOpen = visible);
    if (visible) {
      _animatePlayerChrome(hidden: true);
    } else if (!_isFullPlayerOpen) {
      _animatePlayerChrome(hidden: false);
    }
  }

  void _animatePlayerChrome({required bool hidden}) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _playerChromeController.value = hidden ? 1 : 0;
      return;
    }
    if (hidden) {
      unawaited(
        _playerChromeController.animateTo(
          1,
          duration: fullPlayerEnterDuration,
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      unawaited(
        _playerChromeController.animateBack(
          0,
          duration: fullPlayerExitDuration,
          curve: Curves.easeInOutCubic,
        ),
      );
    }
  }

  Widget _slidePlayerChrome({required String keyName, required Widget child}) {
    return AnimatedBuilder(
      key: ValueKey<String>(keyName),
      animation: _playerChromeController,
      child: child,
      builder: (BuildContext context, Widget? child) {
        final double slideDistance =
            180 + MediaQuery.viewPaddingOf(context).bottom;
        return IgnorePointer(
          ignoring:
              _isFullPlayerOpen ||
              _isStatusCenterOpen ||
              _playerChromeController.value > 0.001,
          child: Transform.translate(
            offset: Offset(0, slideDistance * _playerChromeController.value),
            child: child,
          ),
        );
      },
    );
  }

  void _onPageChanged(int index) {
    setState(() {
      _selectedTabIndex = index;
    });
    _roomsKey.currentState?.setPageVisibility(index == 1);
    assert(() {
      debugPrint('Page changed to: $index');
      return true;
    }());
  }

  void _openSearchOverlay() {
    final String currentQuery = _searchController.text.trim();
    final bool hasRestorableResults =
        currentQuery == _cachedSearchQuery && _cachedSearchTracks.isNotEmpty;
    final bool shouldOpenKeyboard = !hasRestorableResults;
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
                  return SearchOverlay(
                    animation: animation,
                    searchController: _searchController,
                    autofocus: shouldOpenKeyboard,
                    initialQuery: _cachedSearchQuery,
                    initialTracks: _cachedSearchTracks,
                    onResultsChanged:
                        (String query, List<CatalogTrack> tracks) {
                          _cachedSearchQuery = query;
                          _cachedSearchTracks = List<CatalogTrack>.unmodifiable(
                            tracks,
                          );
                        },
                  );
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
          if (!mounted) return;
          setState(() {
            _isSearchOverlayOpen = false;
          });
        });
  }

  String _searchPlaceholder(_HomeVisualState state) {
    // Connectivity is deliberately absent here. A missing backend resolves
    // itself on the next successful poll, so announcing it in the search field
    // asks for attention no action can satisfy — and it used to re-align the
    // field, which visibly moved the user's own query. Room states stay: those
    // describe something the user actively started.
    if (state.roomConnecting) {
      return 'Подключение к комнате...';
    }
    if (state.roomHasActive && !state.roomConnected) {
      return 'Восстанавливаем комнату...';
    }
    if (state.roomHasActive && !state.roomInSync) {
      return 'Синхронизация...';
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
  Widget build(BuildContext context) {
    final bool isProfileTab = _selectedTabIndex == 0;
    final bool isRoomsTab = _selectedTabIndex == 1;

    return Selector3<
      LocalPlayerController,
      RoomController,
      BackendStatusService,
      _HomeVisualState
    >(
      selector:
          (
            BuildContext context,
            LocalPlayerController localPlayer,
            RoomController roomController,
            BackendStatusService backendStatus,
          ) {
            final bool usesRoomPlayback = roomController.hasActiveRoom;
            return (
              usesRoomPlayback: usesRoomPlayback,
              artworkPath: usesRoomPlayback
                  ? roomController.currentTrackArtworkPath
                  : localPlayer.currentArtworkPath,
              trackKey: usesRoomPlayback
                  ? roomController.currentTrackUrl
                  : localPlayer.currentTrackId,
              hasPlaybackIntent: usesRoomPlayback
                  ? roomController.hasPlaybackIntent
                  : localPlayer.hasPlaybackIntent,
              backendInitialCheck: backendStatus.isInitialCheck,
              backendConnected: backendStatus.isConnected,
              roomConnecting: roomController.isConnecting,
              roomHasActive: roomController.hasActiveRoom,
              roomConnected: roomController.isConnected,
              roomInSync: roomController.isLocallyInSync,
            );
          },
      child: PageView(
        controller: _pageController,
        onPageChanged: _onPageChanged,
        physics: const BouncingScrollPhysics(),
        children: <Widget>[
          ProfileScreen(key: _profileKey),
          RoomsScreen(
            key: _roomsKey,
            onOpenFullPlayer: _openFullPlayer,
            emptyStateAccent: _topBarAccentFrame,
          ),
          const LibraryScreen(),
        ],
      ),
      builder: (BuildContext context, _HomeVisualState visualState, Widget? child) {
        final String paletteRequestKey =
            '${visualState.usesRoomPlayback ? 'room' : 'local'}:'
            '${visualState.trackKey ?? 'none'}:'
            '${visualState.artworkPath ?? 'none'}';
        _schedulePaletteExtraction(
          requestKey: paletteRequestKey,
          artworkPath: visualState.artworkPath,
        );

        final bool isPaletteReady = _paletteReadyKey == paletteRequestKey;
        final bool hasUsablePalette =
            isPaletteReady && !_paletteReadyIsFallback;
        final bool canKeepPreviousPalette =
            visualState.hasPlaybackIntent &&
            !isPaletteReady &&
            _paletteReadyKey != null &&
            !_paletteTargetIsFallback &&
            (_targetColorMix > 0.001 || _lerpColorMix > 0.001);
        final double targetMix =
            visualState.hasPlaybackIntent &&
                (hasUsablePalette || canKeepPreviousPalette)
            ? 1.0
            : 0.0;

        if (isPaletteReady && _paletteTargetKey != paletteRequestKey) {
          if (visualState.hasPlaybackIntent) {
            // При смене играющего трека сохраняем старую палитру до
            // готовности новой, затем делаем прямой цветовой кроссфейд.
            _setReadyPaletteAsTarget();
          } else if (_lerpColorMix <= 0.001) {
            // В нейтральном состоянии можно сменить скрытую палитру без
            // отдельной невидимой многосекундной анимации.
            _snapToReadyPalette();
          }
        }

        // _onColorTick плавно подтягивает видимые значения к целям.
        _targetColorMix = targetMix;
        _targetTopBarAccent = _paletteTargetIsFallback
            ? UiColorUtils.neutralTopBarAccent
            : UiColorUtils.topBarAccent(
                _targetColor1,
                activation: _targetColorMix,
              );
        if (_lerpColor1 != _targetColor1 ||
            _lerpColor2 != _targetColor2 ||
            _lerpColor3 != _targetColor3 ||
            (_lerpSecondaryInfluence - _targetSecondaryInfluence).abs() >
                0.001 ||
            (_lerpTertiaryInfluence - _targetTertiaryInfluence).abs() > 0.001 ||
            _lerpTopBarAccent != _targetTopBarAccent ||
            (_lerpColorMix - _targetColorMix).abs() > 0.0001) {
          _ensureColorAnimation();
        }

        final String searchPlaceholder = _searchPlaceholder(visualState);
        // The bottom navigation bar and the mini-player above it are separate
        // BackdropFilters over the same shader background. Wrapping both in one
        // group makes the engine blur that backdrop once per frame instead of
        // twice; they are stacked, never overlapping, so the result is identical.
        // The app bar is deliberately left out — it is far from them and sharing
        // a key across a screen-wide gap buys nothing.
        return BackdropGroup(
          child: Stack(
            children: <Widget>[
              // Shader background — цвета интерполируются в HomeScreen, шейдер только рисует
              Positioned.fill(
                child: ValueListenableBuilder<int>(
                  valueListenable: _colorFrame,
                  builder: (BuildContext context, int frame, Widget? child) {
                    assert(() {
                      if (frame % 60 == 0) {
                        debugPrint(
                          '[Shader] mix=${_lerpColorMix.toStringAsFixed(3)} '
                          'ready=$isPaletteReady fallback=$_paletteReadyIsFallback '
                          'c1=#${_lerpColor1.toARGB32().toRadixString(16).padLeft(8, '0')} '
                          'secondary=${_lerpSecondaryInfluence.toStringAsFixed(3)} '
                          'tertiary=${_lerpTertiaryInfluence.toStringAsFixed(3)}',
                        );
                      }
                      return true;
                    }());
                    return ShaderBackground(
                      color1: _lerpColor1,
                      color2: _lerpColor2,
                      color3: _lerpColor3,
                      colorMix: _lerpColorMix,
                      secondaryInfluence: _lerpSecondaryInfluence,
                      tertiaryInfluence: _lerpTertiaryInfluence,
                      lowPerformanceMode:
                          DevicePerformanceService.isLowEndDevice,
                    );
                  },
                ),
              ),
              Scaffold(
                backgroundColor: Colors.transparent,
                // Search lives in the fixed app bar. Keeping the home viewport
                // unchanged prevents page content (especially empty states)
                // from jumping upward when the Android keyboard appears.
                resizeToAvoidBottomInset: false,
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
                      child: OptionalBlur(
                        sigma: UIConstants.blurSigma,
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
                                    duration: const Duration(milliseconds: 250),
                                    curve: Curves.easeInOut,
                                    height: _isSearchOverlayOpen
                                        ? searchFieldExpandedHeight
                                        : searchFieldCollapsedHeight,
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
                                    child: Semantics(
                                      button: !_isSearchOverlayOpen,
                                      textField: _isSearchOverlayOpen,
                                      label: 'Поиск музыки',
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
                                              // The pill's `left` animates 57→60
                                              // while collapsing, so a fixed
                                              // padding dragged the icon and the
                                              // query 3px sideways. This padding
                                              // animates 12→9 with the same
                                              // duration and curve, so
                                              // `left + padding` is 69 at every
                                              // point of the curve and the
                                              // content stays anchored while the
                                              // pill itself still grows and
                                              // shrinks exactly as designed.
                                              AnimatedPadding(
                                                duration: const Duration(
                                                  milliseconds: 250,
                                                ),
                                                curve: Curves.easeInOut,
                                                padding: EdgeInsets.only(
                                                  left: _isSearchOverlayOpen
                                                      ? 12
                                                      : 9,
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
                                                child: _isSearchOverlayOpen
                                                    ? const SizedBox.expand()
                                                    : TextField(
                                                        key:
                                                            const ValueKey<
                                                              String
                                                            >(
                                                              'home-search-field',
                                                            ),
                                                        controller:
                                                            _searchController,
                                                        readOnly: true,
                                                        enableInteractiveSelection:
                                                            false,
                                                        showCursor: false,
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 14,
                                                        ),
                                                        // Always start-aligned:
                                                        // textAlign moves the
                                                        // typed query too, not
                                                        // just the hint.
                                                        textAlign:
                                                            TextAlign.start,
                                                        decoration: InputDecoration(
                                                          hintText:
                                                              searchPlaceholder,
                                                          hintStyle: TextStyle(
                                                            color: const Color(
                                                              0x80FFFFFF,
                                                            ),
                                                            fontSize: 14,
                                                            fontWeight:
                                                                FontWeight.w400,
                                                          ),
                                                          border:
                                                              InputBorder.none,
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
                              ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Transform.translate(
                                  offset: const Offset(0, -6),
                                  child: ValueListenableBuilder<int>(
                                    valueListenable: _colorFrame,
                                    builder:
                                        (
                                          BuildContext context,
                                          int frame,
                                          Widget? child,
                                        ) {
                                          return AppStatusOrb(
                                            accentColor: _lerpTopBarAccent,
                                            onDetailsVisibilityChanged:
                                                _onStatusCenterVisibilityChanged,
                                          );
                                        },
                                  ),
                                ),
                              ),
                              // Одинаковый центр по вертикали у сферы, поиска и
                              // правой кнопки. SizedBox сохраняет удобную область
                              // нажатия независимо от размера самой иконки.
                              Align(
                                alignment: Alignment.centerRight,
                                child: Transform.translate(
                                  offset: const Offset(0, -6),
                                  child: SizedBox(
                                    width: 48,
                                    height: 48,
                                    child: Semantics(
                                      button: true,
                                      label: isRoomsTab
                                          ? 'Создать комнату'
                                          : isProfileTab
                                          ? 'Редактировать профиль'
                                          : 'Открыть настройки',
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () {
                                          if (isRoomsTab) {
                                            _roomsKey.currentState
                                                ?.showCreateRoomDialog();
                                          } else if (isProfileTab) {
                                            _profileKey.currentState
                                                ?.toggleSettings();
                                          } else {
                                            unawaited(
                                              showPerformanceSettingsSheet(
                                                context,
                                              ),
                                            );
                                          }
                                        },
                                        child: Center(
                                          // The accent colour is interpolated
                                          // per frame while a palette
                                          // crossfades, so this icon repaints
                                          // continuously inside the blurred app
                                          // bar. Its own layer keeps that off
                                          // the bar's glass.
                                          child: RepaintBoundary(
                                            child: ValueListenableBuilder<int>(
                                              valueListenable: _colorFrame,
                                              builder:
                                                  (
                                                    BuildContext context,
                                                    int frame,
                                                    Widget? child,
                                                  ) {
                                                    if (isRoomsTab) {
                                                      return SvgPicture.asset(
                                                        'assets/icon/Plus.svg',
                                                        width: 36,
                                                        height: 36,
                                                        colorFilter:
                                                            ColorFilter.mode(
                                                              _lerpTopBarAccent,
                                                              BlendMode.srcIn,
                                                            ),
                                                      );
                                                    }
                                                    if (isProfileTab) {
                                                      return SvgPicture.asset(
                                                        'assets/icon/Edit.svg',
                                                        width: 24,
                                                        height: 24,
                                                        colorFilter:
                                                            ColorFilter.mode(
                                                              _lerpTopBarAccent,
                                                              BlendMode.srcIn,
                                                            ),
                                                      );
                                                    }
                                                    return Icon(
                                                      Icons.settings_outlined,
                                                      size: 24,
                                                      color: _lerpTopBarAccent,
                                                    );
                                                  },
                                            ),
                                          ),
                                        ),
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
                  ),
                ),
                body: IgnorePointer(
                  key: const ValueKey<String>('home-page-content-visibility'),
                  ignoring: _isFullPlayerOpen,
                  child: Column(
                    children: <Widget>[
                      Expanded(
                        child: ScrollConfiguration(
                          behavior: ScrollConfiguration.of(context).copyWith(
                            physics: const BouncingScrollPhysics(),
                            // Bounce comes from the physics; disable the Android
                            // stretch indicator so blurred layers are not
                            // re-rasterised during the gesture.
                            overscroll: false,
                          ),
                          child: child!,
                        ),
                      ),
                    ],
                  ),
                ),
                bottomNavigationBar: _slidePlayerChrome(
                  keyName: 'bottom-navigation-slide',
                  child: CustomNavigationBar(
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
              ),
              // Mini-player внизу
              Positioned(
                bottom: 92 + MediaQuery.viewPaddingOf(context).bottom,
                left: 0,
                right: 0,
                child: _slidePlayerChrome(
                  keyName: 'mini-player-slide',
                  child: MiniPlayer(
                    onOpenFullPlayer: () => unawaited(_openFullPlayer()),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
