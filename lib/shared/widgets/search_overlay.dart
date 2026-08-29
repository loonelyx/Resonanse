import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/utils/catalog_service.dart';
import '../../core/utils/performance_mode_service.dart';
import '../../features/library/library_controller.dart';
import '../../features/library/models/catalog_track.dart';
import '../../features/library/models/track.dart';
import '../../features/rooms/room_controller.dart';
import 'shimmer_loading.dart';

const double searchFieldCollapsedHeight = 40;
const double searchFieldExpandedHeight = 46;
const double searchCategoryBarHeight = 36;

String formatPlaybackCount(int count) {
  final int safeCount = count < 0 ? 0 : count;
  if (safeCount < 1000) return '$safeCount';
  if (safeCount < 1000000) {
    return '${_formatCompactNumber(safeCount / 1000)} тыс.';
  }
  if (safeCount < 1000000000) {
    return '${_formatCompactNumber(safeCount / 1000000)} млн';
  }
  return '${_formatCompactNumber(safeCount / 1000000000)} млрд';
}

String formatTrackDuration(Duration duration) {
  final int totalSeconds = duration.isNegative ? 0 : duration.inSeconds;
  final int minutes = totalSeconds ~/ Duration.secondsPerMinute;
  final int seconds = totalSeconds % Duration.secondsPerMinute;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

String _formatCompactNumber(double value) {
  final String formatted = value >= 100 || value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
  return formatted.replaceAll('.', ',');
}

class SearchOverlay extends StatefulWidget {
  const SearchOverlay({
    required this.animation,
    required this.searchController,
    this.autofocus = true,
    this.initialQuery = '',
    this.initialTracks = const <CatalogTrack>[],
    this.onResultsChanged,
    super.key,
  });

  final Animation<double> animation;
  final TextEditingController searchController;
  final bool autofocus;
  final String initialQuery;
  final List<CatalogTrack> initialTracks;
  final void Function(String query, List<CatalogTrack> tracks)?
  onResultsChanged;

  @override
  State<SearchOverlay> createState() => _SearchOverlayState();
}

class _SearchOverlayState extends State<SearchOverlay> {
  bool get _blurAllowed => !performanceEffectsDisabled(context);
  static const double _bottomFadeHeight = 72;

  int _selectedCategoryIndex = 1;
  Timer? _debounce;
  int _requestId = 0;
  bool _isLoading = false;
  bool _isStartingTrack = false;
  final Set<String> _downloadingTrackIds = <String>{};
  int _playRequestId = 0;
  String? _error;
  List<CatalogTrack> _tracks = const <CatalogTrack>[];
  final FocusNode _searchFocusNode = FocusNode(
    debugLabel: 'search-overlay-input',
  );
  final ScrollController _categoryScrollController = ScrollController();

  LibraryController? _libraryControllerOrNull() {
    try {
      return context.read<LibraryController>();
    } on ProviderNotFoundException {
      return null;
    }
  }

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
    final String query = widget.searchController.text.trim();
    final bool restoredResults =
        query.isNotEmpty &&
        query == widget.initialQuery &&
        widget.initialTracks.isNotEmpty;
    if (restoredResults) {
      _tracks = widget.initialTracks;
    }
    widget.searchController.addListener(_onQueryChanged);
    if (!restoredResults) _onQueryChanged();
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _searchFocusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _playRequestId += 1;
    widget.searchController.removeListener(_onQueryChanged);
    _searchFocusNode.dispose();
    _categoryScrollController.dispose();
    super.dispose();
  }

  // Category widths are laid out with a TextPainter, which is not free, and the
  // inputs only change with the text scale or direction. Recomputing them on
  // every rebuild meant six TextPainter layouts per keystroke.
  List<double>? _cachedCategoryWidths;
  TextScaler? _cachedWidthsTextScaler;
  TextDirection? _cachedWidthsDirection;

  List<double> _categoryWidths(BuildContext context) {
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    final TextDirection direction = Directionality.of(context);
    final List<double>? cached = _cachedCategoryWidths;
    if (cached != null &&
        _cachedWidthsTextScaler == textScaler &&
        _cachedWidthsDirection == direction) {
      return cached;
    }
    final List<double> widths = _categories
        .map((String category) {
          final TextPainter painter = TextPainter(
            text: TextSpan(
              text: category,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            textScaler: textScaler,
            textDirection: direction,
            maxLines: 1,
          )..layout();
          final double width = painter.width + 40;
          // TextPainter holds native resources until disposed.
          painter.dispose();
          return width < 72 ? 72.0 : width;
        })
        .toList(growable: false);
    _cachedCategoryWidths = widths;
    _cachedWidthsTextScaler = textScaler;
    _cachedWidthsDirection = direction;
    return widths;
  }

  double _categoryLeft(List<double> widths, int index) {
    double left = 0;
    for (int current = 0; current < index; current += 1) {
      left += widths[current] + 4;
    }
    return left;
  }

  Widget _buildCategoryBar(BuildContext context) {
    final List<double> widths = _categoryWidths(context);
    final double contentWidth = widths.fold<double>(
      4 * (widths.length - 1),
      (double total, double width) => total + width,
    );
    final double selectedLeft = _categoryLeft(widths, _selectedCategoryIndex);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Container(
        key: const ValueKey<String>('search-category-bar'),
        height: searchCategoryBarHeight,
        decoration: BoxDecoration(
          color: Colors.white.withValues(
            alpha: UIConstants.navBarSelectedOpacity,
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
            width: UIConstants.borderWidth,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SingleChildScrollView(
              controller: _categoryScrollController,
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: SizedBox(
                width: contentWidth,
                height: searchCategoryBarHeight - 4,
                child: Stack(
                  children: <Widget>[
                    AnimatedPositioned(
                      key: const ValueKey<String>('search-category-indicator'),
                      duration: const Duration(milliseconds: 125),
                      curve: Curves.easeInOut,
                      left: selectedLeft,
                      top: 0,
                      bottom: 0,
                      width: widths[_selectedCategoryIndex],
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: _blurAllowed
                            ? BackdropFilter(
                                filter: ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                                child: ColoredBox(
                                  color: Colors.white.withValues(alpha: 0.09),
                                ),
                              )
                            : ColoredBox(
                                color: Colors.white.withValues(alpha: 0.12),
                              ),
                      ),
                    ),
                    Row(
                      children: <Widget>[
                        for (
                          int index = 0;
                          index < _categories.length;
                          index += 1
                        ) ...<Widget>[
                          Semantics(
                            button: true,
                            selected: _selectedCategoryIndex == index,
                            label: 'Категория ${_categories[index]}',
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                if (_selectedCategoryIndex == index) return;
                                setState(() => _selectedCategoryIndex = index);
                              },
                              child: SizedBox(
                                width: widths[index],
                                child: Center(
                                  child: AnimatedDefaultTextStyle(
                                    duration: const Duration(milliseconds: 125),
                                    curve: Curves.easeInOut,
                                    style: TextStyle(
                                      color: _selectedCategoryIndex == index
                                          ? Colors.white
                                          : Colors.white60,
                                      fontSize: 13,
                                      fontWeight:
                                          _selectedCategoryIndex == index
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                    child: Text(_categories[index]),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (index != _categories.length - 1)
                            const SizedBox(width: 4),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showKeyboard() {
    _searchFocusNode.requestFocus();
    if (MediaQuery.viewInsetsOf(context).bottom <= 0) {
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
    }
  }

  void _onQueryChanged() {
    _debounce?.cancel();
    final int requestId = ++_requestId;
    final String query = widget.searchController.text.trim();
    if (query.length < 2) {
      widget.onResultsChanged?.call(query, const <CatalogTrack>[]);
      if (mounted) {
        setState(() {
          _tracks = const <CatalogTrack>[];
          _error = null;
          _isLoading = false;
        });
      }
      return;
    }
    _debounce = Timer(
      const Duration(milliseconds: 380),
      () => _search(query, requestId),
    );
  }

  Future<void> _search(String query, int requestId) async {
    if (!mounted || requestId != _requestId) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final List<CatalogTrack> tracks = await CatalogService.search(query);
      if (!mounted || requestId != _requestId) return;
      await _libraryControllerOrNull()?.rememberCatalogTracks(tracks);
      if (!mounted || requestId != _requestId) return;
      widget.onResultsChanged?.call(query, tracks);
      setState(() => _tracks = tracks);
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _tracks = const <CatalogTrack>[];
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted && requestId == _requestId) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _playCatalogTrack(CatalogTrack selected) async {
    if (_isStartingTrack) return;
    final int playRequestId = ++_playRequestId;
    final List<CatalogTrack> resultSnapshot = List<CatalogTrack>.unmodifiable(
      _tracks,
    );
    final RoomController roomController = context.read<RoomController>();
    final LibraryController libraryController = context
        .read<LibraryController>();
    if (roomController.hasActiveRoom) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Сначала выйдите из комнаты для локального прослушивания',
          ),
        ),
      );
      return;
    }
    setState(() => _isStartingTrack = true);
    try {
      // Keep the discovery order as the active queue. Search results are a
      // preview, so they must not be marked as history until one is started.
      final List<CatalogTrack> orderedResults = resultSnapshot.toList();
      if (!orderedResults.any((CatalogTrack item) => item.id == selected.id)) {
        orderedResults.add(selected);
      }
      final List<Track> remembered = await libraryController
          .rememberCatalogTracks(orderedResults);
      final Track? selectedRemembered = libraryController.trackById(
        selected.id,
      );
      if (selectedRemembered == null) {
        throw StateError('Не удалось сохранить трек в локальную библиотеку');
      }
      final List<Track> queue = remembered
          .map((Track track) => libraryController.trackById(track.id) ?? track)
          .toList(growable: false);
      libraryController.setCurrentPlaylist(queue, selectedRemembered.id);
      await AudioPlayerService.instance.playRememberedTrack(selectedRemembered);
      if (!mounted ||
          playRequestId != _playRequestId ||
          roomController.hasActiveRoom) {
        return;
      }
      await libraryController.markAsPlayed(selectedRemembered.id);
      if (mounted) await _closeOverlay();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.toString().replaceFirst('Exception: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isStartingTrack = false);
    }
  }

  Future<void> _downloadCatalogTrack(CatalogTrack track) async {
    if (_downloadingTrackIds.contains(track.id)) return;
    final LibraryController library = context.read<LibraryController>();
    final String accountId = library.accountId?.trim() ?? '';
    if (accountId.isEmpty) return;

    Track? remembered = library.trackById(track.id);
    if (remembered?.isDownloaded == true &&
        remembered!.filePath.trim().isNotEmpty) {
      if (await File(remembered.filePath).exists()) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Трек уже доступен офлайн')),
        );
        return;
      }
      await library.clearMissingDownloadedCatalogTrack(track.id);
      remembered = library.trackById(track.id);
    }

    setState(() => _downloadingTrackIds.add(track.id));
    try {
      final Future<String?> artworkFuture = remembered?.artworkPath == null
          ? CatalogService.cacheArtwork(track)
          : Future<String?>.value(remembered?.artworkPath);
      final String filePath = await CatalogService.downloadToCache(
        track: track,
        accountId: accountId,
      );
      final String? artworkPath = await artworkFuture;
      await library.rememberDownloadedCatalogTrack(
        track,
        filePath: filePath,
        artworkPath: artworkPath,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Трек сохранён для офлайн-прослушивания')),
      );
    } catch (error) {
      if (!mounted) return;
      final String message = error
          .toString()
          .replaceFirst('Exception: ', '')
          .replaceFirst('Bad state: ', '');
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) {
        setState(() => _downloadingTrackIds.remove(track.id));
      }
    }
  }

  Future<void> _closeOverlay() async {
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final double topPadding = MediaQuery.of(context).padding.top;
    final double appBarHeight = 64 + topPadding;
    final double searchFieldTop =
        topPadding + 9 - 6; // Увеличенное состояние: top 9 + offset -6
    const double searchFieldHeight = searchFieldExpandedHeight;
    final double searchFieldLeft =
        16 + 57; // AppBar padding + left из увеличенного состояния
    final double searchFieldRight =
        16 + 57; // AppBar padding + right из увеличенного состояния

    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // Keep category placeholders anchored while Android shows or hides the
        // IME. Track results provide their own bottom inset for scrolling.
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: <Widget>[
            // Размытие всего экрана КРОМЕ поля поиска
            Positioned.fill(
              // FadeTransition instead of AnimatedBuilder + Opacity: the
              // transition drives opacity in the paint phase, while rebuilding
              // an Opacity widget every frame re-creates the whole subtree's
              // element and forces a new composited layer each time.
              child: FadeTransition(
                opacity: widget.animation,
                child: ClipPath(
                  clipper: SearchFieldClipper(
                    searchFieldTop: searchFieldTop,
                    searchFieldHeight: searchFieldHeight,
                    searchFieldLeft: searchFieldLeft,
                    searchFieldRight: searchFieldRight,
                  ),
                  child: ClipRect(
                    child: _blurAllowed
                        ? BackdropFilter(
                            filter: ImageFilter.blur(
                              sigmaX: UIConstants.blurSigma * 2,
                              sigmaY: UIConstants.blurSigma * 2,
                            ),
                            child: Container(
                              color: Colors.black.withValues(alpha: 0.3),
                            ),
                          )
                        : Container(
                            color: Colors.black.withValues(alpha: 0.55),
                          ),
                  ),
                ),
              ),
            ),
            // A route-wide tap target sits behind every interactive control.
            // It closes search from the app-bar corners and all other empty
            // space while fields, filters and track cards keep their own taps.
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey<String>('search-global-dismiss-area'),
                behavior: HitTestBehavior.opaque,
                onTap: _closeOverlay,
              ),
            ),
            // Контент overlay поверх размытия
            Column(
              children: <Widget>[
                // Пустое место под AppBar (он остаётся на месте с полем поиска)
                SizedBox(height: appBarHeight),
                // Сегментированный контроль (категории)
                FadeTransition(
                  opacity: widget.animation,
                  child: _buildCategoryBar(context),
                ),
                // Результаты поиска
                Expanded(
                  child: FadeTransition(
                    opacity: widget.animation,
                    child: GestureDetector(
                      key: const ValueKey<String>(
                        'search-results-dismiss-area',
                      ),
                      behavior: HitTestBehavior.translucent,
                      onTap: _closeOverlay,
                      child: _buildSearchResults(),
                    ),
                  ),
                ),
              ],
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height:
                  _bottomFadeHeight + MediaQuery.viewPaddingOf(context).bottom,
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: widget.animation,
                  child: const DecoratedBox(
                    key: ValueKey<String>('search-bottom-navigation-fade'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Color(0x00000000),
                          Color(0x18000000),
                          Color(0x70000000),
                          Color(0xE0000000),
                        ],
                        stops: <double>[0, 0.34, 0.72, 1],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // The editable field belongs to this route. Keeping EditableText
            // on the active route is essential on Android: forwarding taps to
            // a TextField on the covered HomeScreen does not reliably reopen
            // the IME after the system Back button hides it.
            Positioned(
              key: const ValueKey<String>('search-overlay-keyboard-target'),
              left: searchFieldLeft,
              right: searchFieldRight,
              top: searchFieldTop,
              height: searchFieldHeight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _showKeyboard,
              ),
            ),
            Positioned(
              // The home pill draws a UIConstants.borderWidth hairline that this
              // absolutely positioned editable does not sit behind. Without it
              // the query shifts by that fraction of a pixel at the hand-off
              // between the two routes.
              left: searchFieldLeft + 40 + UIConstants.borderWidth,
              right: searchFieldRight,
              top: searchFieldTop,
              height: searchFieldHeight,
              child: TextField(
                key: const ValueKey<String>('search-overlay-input'),
                controller: widget.searchController,
                focusNode: _searchFocusNode,
                autofocus: widget.autofocus,
                showCursor: MediaQuery.viewInsetsOf(context).bottom > 0,
                onTap: _showKeyboard,
                onTapAlwaysCalled: true,
                enableInteractiveSelection: true,
                textInputAction: TextInputAction.search,
                textAlignVertical: TextAlignVertical.center,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: const InputDecoration(
                  hintText: 'Поиск',
                  hintStyle: TextStyle(color: Color(0x80FFFFFF), fontSize: 14),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 13),
                  filled: false,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchResults() {
    if (_selectedCategoryIndex != 1) {
      final String message = switch (_selectedCategoryIndex) {
        0 => 'Поиск людей появится позже',
        2 => 'Поиск комнат появится позже',
        3 => 'Поиск плейлистов появится позже',
        4 => 'Поиск исполнителей появится позже',
        5 => 'Поиск альбомов появится позже',
        _ => '',
      };
      return _buildMessage(message);
    }

    if (widget.searchController.text.trim().length < 2) {
      return _buildMessage('Введите хотя бы два символа');
    }
    if (_error != null) return _buildMessage(_error!);
    if (!_isLoading && _tracks.isEmpty) {
      return _buildMessage('Ничего не найдено');
    }

    final EdgeInsets listPadding = EdgeInsets.fromLTRB(
      16,
      16,
      16,
      16 +
          MediaQuery.viewInsetsOf(context).bottom +
          MediaQuery.viewPaddingOf(context).bottom,
    );

    // A pending query has no known result count — it may return nothing at all.
    // Five row-shaped placeholders promised five tracks and then dissolved into
    // "Ничего не найдено", so loading shows one neutral block instead.
    if (_isLoading && _tracks.isEmpty) {
      return ListView(
        padding: listPadding,
        physics: const NeverScrollableScrollPhysics(),
        children: const <Widget>[
          ShimmerLoading(child: ShimmerBox(height: 57, borderRadius: 11)),
        ],
      );
    }

    // ListView.builder rather than ListView(children: …): the latter builds and
    // keeps every result widget alive, including the ones scrolled off screen.
    // A search can return 50 tracks, each with its own artwork and blur.
    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const BouncingScrollPhysics(),
      padding: listPadding,
      itemCount: _tracks.length,
      itemBuilder: (BuildContext context, int index) {
        return _buildTrackResult(_tracks[index]);
      },
    );
  }

  Widget _buildMessage(String message) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final MediaQueryData media = MediaQuery.of(context);
        final double viewportHeight = constraints.maxHeight;
        final double resultsTop = media.size.height - viewportHeight;
        // Anchor service messages to the physical center of the route. Unlike
        // padding/viewInsets, this coordinate does not change when Android
        // shows or hides the IME or swaps the navigation-bar inset.
        final double screenCenter = media.size.height / 2;
        final double targetInsideResults = (screenCenter - resultsTop).clamp(
          0.0,
          viewportHeight,
        );

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Positioned(
              left: 24,
              right: 24,
              top: targetInsideResults,
              child: FractionalTranslation(
                translation: const Offset(0, -0.5),
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.62)),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Physical pixels to decode the 43px result thumbnail at.
  int _artworkDecodeExtent(BuildContext context) =>
      (43 * MediaQuery.devicePixelRatioOf(context)).round();

  Widget _buildTrackResult(CatalogTrack track) {
    final int? playbackCount = track.playbackCount;
    final Track? remembered = _libraryControllerOrNull()?.trackById(track.id);
    final bool downloading = _downloadingTrackIds.contains(track.id);
    final bool downloaded = remembered?.isDownloaded == true;
    return GestureDetector(
      onTap: _isStartingTrack ? null : () => _playCatalogTrack(track),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(
            alpha: UIConstants.navBarSelectedOpacity,
          ),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
            width: UIConstants.borderWidth,
          ),
        ),
        child: ListTile(
          dense: true,
          visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 3,
          ),
          minVerticalPadding: 3,
          horizontalTitleGap: 10,
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: SizedBox.square(
              dimension: 43,
              child: track.artworkUrl == null
                  ? const ColoredBox(
                      color: Color(0x18FFFFFF),
                      child: Icon(
                        Icons.music_note_rounded,
                        color: Colors.white54,
                      ),
                    )
                  : Image.network(
                      track.artworkUrl!,
                      fit: BoxFit.cover,
                      // Provider artwork arrives far larger than this 43px
                      // thumbnail. Without a decode cap every search result
                      // holds a full-resolution bitmap in the raster cache.
                      cacheWidth: _artworkDecodeExtent(context),
                      cacheHeight: _artworkDecodeExtent(context),
                      errorBuilder: (context, error, stackTrace) =>
                          const ColoredBox(
                            color: Color(0x18FFFFFF),
                            child: Icon(
                              Icons.music_note_rounded,
                              color: Colors.white54,
                            ),
                          ),
                    ),
            ),
          ),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ),
              if (playbackCount != null) ...<Widget>[
                const SizedBox(width: 6),
                const Icon(
                  Icons.play_arrow_rounded,
                  size: 13,
                  color: Colors.white54,
                ),
                const SizedBox(width: 3),
                Text(
                  formatPlaybackCount(playbackCount),
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (track.duration != null)
                Text(
                  formatTrackDuration(track.duration!),
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              const SizedBox(width: 4),
              SizedBox.square(
                dimension: 32,
                child: downloading
                    ? const Padding(
                        padding: EdgeInsets.all(8),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : IconButton(
                        tooltip: downloaded
                            ? 'Доступен офлайн'
                            : 'Сохранить офлайн',
                        padding: EdgeInsets.zero,
                        iconSize: 19,
                        onPressed: downloaded
                            ? null
                            : () => _downloadCatalogTrack(track),
                        icon: Icon(
                          downloaded
                              ? Icons.offline_pin_rounded
                              : Icons.download_for_offline_outlined,
                        ),
                      ),
              ),
            ],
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
    final double searchFieldWidth =
        size.width - searchFieldLeft - searchFieldRight;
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
