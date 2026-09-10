import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/network/proxy_aware_network_image.dart';
import '../../core/utils/artwork_cache_manager.dart';
import '../../core/utils/catalog_service.dart';
import '../../core/utils/performance_mode_service.dart';
import '../../core/utils/track_metadata_parser.dart';
import '../../features/library/library_controller.dart';
import '../../features/library/models/catalog_track.dart';
import '../../features/library/models/track.dart';
import '../../features/rooms/room_controller.dart';
import 'resonanse_toast.dart';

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

/// Everything needed to reopen the search exactly where the user left it: the
/// whole loaded feed (not just the first page), where pagination stopped and
/// how far the list was scrolled.
///
/// The overlay is a route; collapsing it disposes the widget. Before this the
/// host only kept the first page, so reopening showed page one scrolled to the
/// very first track and re-downloaded everything the user had already seen.
@immutable
class SearchFeedSnapshot {
  const SearchFeedSnapshot({
    required this.query,
    required this.tracks,
    required this.nextOffset,
    required this.exhausted,
    required this.loadedPages,
    this.scrollOffset = 0,
  });

  static const SearchFeedSnapshot empty = SearchFeedSnapshot(
    query: '',
    tracks: <CatalogTrack>[],
    nextOffset: null,
    exhausted: false,
    loadedPages: 0,
  );

  final String query;
  final List<CatalogTrack> tracks;

  /// Provider offset of the next page, or null when the feed is exhausted or
  /// nothing has been loaded yet.
  final int? nextOffset;
  final bool exhausted;
  final int loadedPages;

  /// Scroll offset of the results list in logical pixels.
  final double scrollOffset;

  /// True when reopening with this snapshot can show results immediately.
  bool isRestorableFor(String currentQuery) =>
      query.isNotEmpty && query == currentQuery && tracks.isNotEmpty;
}

class SearchOverlay extends StatefulWidget {
  const SearchOverlay({
    required this.animation,
    required this.searchController,
    this.autofocus = true,
    this.initialFeed = SearchFeedSnapshot.empty,
    this.onFeedChanged,
    super.key,
  });

  final Animation<double> animation;
  final TextEditingController searchController;
  final bool autofocus;

  /// Feed to restore when its query matches the controller's current text.
  final SearchFeedSnapshot initialFeed;

  /// Called whenever the loaded feed changes and once more when the overlay
  /// is disposed (with the final scroll offset), so the host can hand the same
  /// snapshot back through [initialFeed] next time.
  final ValueChanged<SearchFeedSnapshot>? onFeedChanged;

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
  late final ScrollController _resultsScrollController;

  /// Last known scroll offset of the results list; falls back to the restored
  /// snapshot's value while the list has not been laid out yet.
  double _lastKnownScrollOffset = 0;

  // Endless search feed. SoundCloud pages results; the overlay keeps fetching
  // pages while the user scrolls, and continues prefetching remaining pages in
  // the background until the provider's cursor is exhausted, so a query shows
  // every matching track rather than an arbitrary first page.
  int? _nextSearchOffset;
  bool _exhausted = false;
  bool _loadingMore = false;
  bool _backgroundFetchActive = false;

  /// Set when the next page failed to load. The feed stays open: the tail row
  /// offers a retry, and scrolling back to the end retries after a short
  /// pause. One flaky request used to end pagination for the whole query.
  bool _pageLoadFailed = false;
  DateTime? _pageLoadFailedAt;
  static const Duration _pageRetryCooldown = Duration(seconds: 3);
  int _searchPageRequestId = 0;
  int _loadedPages = 0;
  static const int _maxBackgroundPages = 40;
  static const Duration _backgroundPageTimeout = Duration(seconds: 20);

  // Display-only metadata derived by [parseTrackMetadata], keyed by track id.
  // The underlying CatalogTrack keeps the ORIGINAL SoundCloud title/artist
  // (playback, library persistence and id-dedupe use those); only the search
  // rows render the cleaned name/artist.
  final Map<String, ParsedTrackMetadata> _parsedDisplays =
      <String, ParsedTrackMetadata>{};

  ParsedTrackMetadata _parseDisplayFor(CatalogTrack track) {
    return _parsedDisplays[track.id] ??= parseTrackMetadata(
      rawTitle: track.title,
      rawArtist: track.artist,
    );
  }

  /// Collapse neighbouring re-uploads: SoundCloud returns the same recording
  /// under different ids/uploaders; after parsing, identical artist+title
  /// pairs keep only the first (highest-ranked) copy in the feed.
  bool _isRepeatRecording(CatalogTrack track, Set<String> seenRecordings) {
    return !seenRecordings.add(_parseDisplayFor(track).dedupeKey);
  }

  // Identity sets for the currently loaded feed, maintained incrementally.
  //
  // Both used to be rebuilt from the whole accumulated list on every page — and
  // the list itself copied — so 40 background pages over ~800 tracks cost
  // O(n^2) work on the UI isolate. They are re-seeded together with `_tracks`
  // in [_replaceFeed].
  final Set<String> _feedTrackIds = <String>{};
  final Set<String> _feedRecordings = <String>{};

  /// Appends a freshly fetched page, skipping ids and recordings already shown.
  /// Returns the new feed list, or null when the page added nothing.
  List<CatalogTrack>? _appendPage(List<CatalogTrack> pageTracks) {
    final List<CatalogTrack> added = <CatalogTrack>[];
    for (final CatalogTrack track in pageTracks) {
      if (!_feedTrackIds.add(track.id)) continue;
      if (_isRepeatRecording(track, _feedRecordings)) {
        _feedTrackIds.remove(track.id);
        continue;
      }
      added.add(track);
    }
    if (added.isEmpty) return null;
    return <CatalogTrack>[..._tracks, ...added];
  }

  /// Replaces the feed wholesale (first page, restore, reset) and re-seeds the
  /// identity sets from it.
  void _replaceFeed(List<CatalogTrack> tracks) {
    _tracks = tracks;
    _feedTrackIds
      ..clear()
      ..addAll(tracks.map((CatalogTrack track) => track.id));
    _feedRecordings
      ..clear()
      ..addAll(
        tracks.map((CatalogTrack track) => _parseDisplayFor(track).dedupeKey),
      );
  }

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
    final SearchFeedSnapshot feed = widget.initialFeed;
    final bool restoredResults = feed.isRestorableFor(query);
    if (restoredResults) {
      // The whole feed comes back, including where pagination stopped, so the
      // list continues from the same place instead of re-fetching page one.
      _replaceFeed(feed.tracks);
      _nextSearchOffset = feed.nextOffset;
      _exhausted = feed.exhausted;
      _loadedPages = feed.loadedPages;
      _lastKnownScrollOffset = feed.scrollOffset;
    }
    _resultsScrollController = ScrollController(
      initialScrollOffset: restoredResults ? feed.scrollOffset : 0,
    );
    widget.searchController.addListener(_onQueryChanged);
    _resultsScrollController.addListener(_onResultsScrolled);
    // A restored feed is shown as it was; nothing is re-fetched until the user
    // scrolls towards its end. Reopening the search must not start the
    // provider round-trips again.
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
    _searchPageRequestId += 1;
    // Collapsing the overlay is the moment the host needs the final state:
    // the scroll offset is only known here.
    _publishFeed();
    widget.searchController.removeListener(_onQueryChanged);
    _searchFocusNode.dispose();
    _categoryScrollController.dispose();
    _resultsScrollController.dispose();
    super.dispose();
  }

  double get _currentScrollOffset {
    if (_resultsScrollController.hasClients) {
      _lastKnownScrollOffset = _resultsScrollController.position.pixels;
    }
    return _lastKnownScrollOffset;
  }

  /// Hands the current feed to the host (see [SearchOverlay.onFeedChanged]).
  void _publishFeed() {
    final ValueChanged<SearchFeedSnapshot>? listener = widget.onFeedChanged;
    if (listener == null) return;
    listener(
      SearchFeedSnapshot(
        query: widget.searchController.text.trim(),
        tracks: List<CatalogTrack>.unmodifiable(_tracks),
        nextOffset: _nextSearchOffset,
        exhausted: _exhausted,
        loadedPages: _loadedPages,
        scrollOffset: _currentScrollOffset,
      ),
    );
  }

  /// Loads the next page while the user is still ~600 logical px from the end
  /// of the list, so results keep appearing without a visible pause.
  void _onResultsScrolled() {
    if (!_resultsScrollController.hasClients) return;
    final ScrollPosition position = _resultsScrollController.position;
    // Tracked continuously: by the time this state is disposed the list's
    // scroll position is already gone, and the host needs the last value.
    _lastKnownScrollOffset = position.pixels;
    if (_exhausted || _loadingMore || _isLoading || _error != null) return;
    if (position.maxScrollExtent - position.pixels > 600) return;
    if (_pageLoadFailed) {
      final DateTime? failedAt = _pageLoadFailedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _pageRetryCooldown) {
        return;
      }
    }
    _loadMoreResults();
  }

  void _retryLoadMore() {
    if (!_pageLoadFailed) return;
    setState(() {
      _pageLoadFailed = false;
      _pageLoadFailedAt = null;
    });
    _loadMoreResults();
  }

  Future<void> _loadMoreResults() async {
    final int? nextOffset = _nextSearchOffset;
    if (_loadingMore || _exhausted || _isLoading || nextOffset == null) return;
    final String query = widget.searchController.text.trim();
    if (query.length < 2) return;

    final int requestId = ++_searchPageRequestId;
    setState(() {
      _loadingMore = true;
      _pageLoadFailed = false;
    });
    try {
      final CatalogSearchPage page = await CatalogService.searchPage(
        query,
        offset: nextOffset,
      );
      if (!mounted || requestId != _searchPageRequestId) return;
      final List<CatalogTrack>? merged = _appendPage(page.tracks);
      setState(() {
        if (merged != null) _tracks = merged;
        _nextSearchOffset = page.nextOffset;
        _exhausted = page.nextOffset == null;
        _loadedPages += 1;
      });
      _publishFeed();
      unawaited(_rememberDiscoveredTracks(page.tracks));
      _scheduleBackgroundPrefetch();
    } catch (error) {
      if (!mounted || requestId != _searchPageRequestId) return;
      // Keep what is already on screen and keep the feed open: the tail row
      // turns into a retry and scrolling back to the end retries by itself.
      setState(() {
        _pageLoadFailed = true;
        _pageLoadFailedAt = DateTime.now();
      });
    } finally {
      if (mounted && requestId == _searchPageRequestId) {
        setState(() => _loadingMore = false);
      }
    }
  }

  /// Keeps fetching remaining pages after the first two, off the critical
  /// scroll path, until SoundCloud's cursor runs out. This is what makes the
  /// results list contain *every* match, not just the first screens.
  void _scheduleBackgroundPrefetch() {
    if (_backgroundFetchActive || _exhausted || _nextSearchOffset == null) {
      return;
    }
    if (_loadedPages < 2) return;
    unawaited(_runBackgroundPrefetch());
  }

  Future<void> _runBackgroundPrefetch() async {
    if (_backgroundFetchActive) return;
    _backgroundFetchActive = true;
    try {
      while (mounted &&
          !_exhausted &&
          _nextSearchOffset != null &&
          _loadedPages < _maxBackgroundPages) {
        final String query = widget.searchController.text.trim();
        if (query.length < 2) return;
        final int requestId = _searchPageRequestId;
        final int offset = _nextSearchOffset!;
        final CatalogSearchPage page = await CatalogService.searchPage(
          query,
          offset: offset,
        ).timeout(_backgroundPageTimeout);
        if (!mounted || requestId != _searchPageRequestId) return;
        final List<CatalogTrack>? merged = _appendPage(page.tracks);
        setState(() {
          if (merged != null) _tracks = merged;
          _nextSearchOffset = page.nextOffset;
          _exhausted = page.nextOffset == null;
          _loadedPages += 1;
        });
        _publishFeed();
        unawaited(_rememberDiscoveredTracks(page.tracks));
        if (page.tracks.isEmpty) return;
        // Small gap between pages keeps the provider and the UI calm.
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    } catch (_) {
      // A failed prefetch page leaves the already-loaded results untouched.
    } finally {
      _backgroundFetchActive = false;
    }
  }

  /// Persists discovery results without marking them played; runs after the
  /// list is already on screen so paging never blocks the UI.
  Future<void> _rememberDiscoveredTracks(List<CatalogTrack> tracks) async {
    if (tracks.isEmpty) return;
    final LibraryController? library = _libraryControllerOrNull();
    if (library == null) return;
    try {
      await library.rememberCatalogTracks(tracks);
    } catch (_) {
      // Discovery persistence is best-effort and never blocks the feed.
    }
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
    _searchPageRequestId += 1;
    final String query = widget.searchController.text.trim();
    if (query.length < 2) {
      _resetFeed();
      if (mounted) {
        setState(() {
          _replaceFeed(const <CatalogTrack>[]);
          _error = null;
          _isLoading = false;
        });
      }
      _publishFeed();
      return;
    }
    _debounce = Timer(
      const Duration(milliseconds: 380),
      () => _search(query, requestId),
    );
  }

  void _resetFeed() {
    _nextSearchOffset = null;
    _exhausted = false;
    _loadingMore = false;
    _loadedPages = 0;
    _pageLoadFailed = false;
    _pageLoadFailedAt = null;
  }

  /// Re-runs the current query after a failed first page, without the user
  /// having to edit the text to trigger the debounce.
  void _retrySearch() {
    final String query = widget.searchController.text.trim();
    if (query.length < 2) return;
    _debounce?.cancel();
    final int requestId = ++_requestId;
    _searchPageRequestId += 1;
    unawaited(_search(query, requestId));
  }

  Future<void> _search(String query, int requestId) async {
    if (!mounted || requestId != _requestId) return;
    _resetFeed();
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final CatalogSearchPage page = await CatalogService.searchPage(query);
      if (!mounted || requestId != _requestId) return;
      await _libraryControllerOrNull()?.rememberCatalogTracks(page.tracks);
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _replaceFeed(page.tracks);
        _nextSearchOffset = page.nextOffset;
        _exhausted = page.nextOffset == null;
        _loadedPages = page.tracks.isEmpty ? 0 : 1;
      });
      // A new query starts a new feed: the list goes back to the top so the
      // first results are visible, whatever the previous query's scroll was.
      if (_resultsScrollController.hasClients &&
          _resultsScrollController.position.pixels > 0) {
        _resultsScrollController.jumpTo(0);
      }
      _lastKnownScrollOffset = 0;
      _publishFeed();
      _scheduleBackgroundPrefetch();
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _replaceFeed(const <CatalogTrack>[]);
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
      showResonanseToast(
        context,
        'Сначала выйдите из комнаты для локального прослушивания',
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
        showResonanseToast(
          context,
          error.toString().replaceFirst('Exception: ', ''),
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
      // No success snackbar: the row's download icon already flips to the
      // saved state, which is the feedback the listener needs.
    } catch (error) {
      if (!mounted) return;
      final String message = error
          .toString()
          .replaceFirst('Exception: ', '')
          .replaceFirst('Bad state: ', '');
      showResonanseToast(context, message);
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
    if (_error != null) {
      return _buildMessage(_error!, onRetry: _isLoading ? null : _retrySearch);
    }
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

    // A pending query has no known result count — it may return nothing at
    // all, so an honest spinner replaces any row-shaped skeleton.
    if (_isLoading && _tracks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 42),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: const <Widget>[
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(height: 14),
              Text(
                'Ищу треки…',
                style: TextStyle(color: Colors.white54, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }

    // ListView.builder rather than ListView(children: …): the latter builds and
    // keeps every result widget alive, including the ones scrolled off screen.
    // The endless feed can hold hundreds of tracks, each with artwork.
    final bool moreExpected = !_exhausted;
    return ListView.builder(
      controller: _resultsScrollController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const BouncingScrollPhysics(),
      padding: listPadding,
      itemCount: _tracks.length + (moreExpected ? 1 : 0),
      itemBuilder: (BuildContext context, int index) {
        if (index >= _tracks.length) {
          if (_pageLoadFailed && !_loadingMore) {
            // The page did not arrive; say so and offer to try again rather
            // than spinning forever or silently ending the list.
            return Semantics(
              button: true,
              label: 'Повторить загрузку результатов',
              child: GestureDetector(
                key: const ValueKey<String>('search-load-more-retry'),
                behavior: HitTestBehavior.opaque,
                onTap: _retryLoadMore,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.refresh_rounded,
                        size: 18,
                        color: Colors.white.withValues(alpha: 0.7),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Не удалось загрузить ещё · Повторить',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          // Neutral tail: promises only that pagination is still working, not
          // a specific number of results.
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return _buildTrackResult(_tracks[index]);
      },
    );
  }

  Widget _buildMessage(String message, {VoidCallback? onRetry}) {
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.62),
                      ),
                    ),
                    if (onRetry != null) ...<Widget>[
                      const SizedBox(height: 10),
                      TextButton.icon(
                        key: const ValueKey<String>('search-retry'),
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Повторить'),
                      ),
                    ],
                  ],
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
    // Display names come from the client-side parser; the track underneath
    // keeps its original SoundCloud fields, so tapping plays exactly what
    // SoundCloud returned.
    final ParsedTrackMetadata display = _parseDisplayFor(track);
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
                  ? const _ArtworkFallbackIcon()
                  : _CatalogArtworkThumb(
                      track: track,
                      decodeExtent: _artworkDecodeExtent(context),
                    ),
            ),
          ),
          title: Text(
            display.title,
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
                  display.artist,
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

/// Neutral placeholder shown while (or instead of) a search-result thumbnail.
class _ArtworkFallbackIcon extends StatelessWidget {
  const _ArtworkFallbackIcon();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0x18FFFFFF),
      child: Icon(Icons.music_note_rounded, color: Colors.white54),
    );
  }
}

/// Prevents persistence work from being started repeatedly during rebuilds.
/// A new artwork identity is allowed to start a new attempt.
@visibleForTesting
class ArtworkPersistenceGate {
  String? _startedIdentity;

  bool tryStart(String identity) {
    final String normalized = identity.trim();
    if (normalized.isEmpty || normalized == _startedIdentity) return false;
    _startedIdentity = normalized;
    return true;
  }
}

/// Search-result thumbnail that never re-downloads an artwork the app has
/// already seen.
///
/// The first appearance uses the in-memory image cache exactly like the old
/// `Image.network` (decode capped at [decodeExtent] physical pixels). In the
/// background the cover is persisted through the shared artwork disk cache,
/// so a later search for the same track — or the same session reopened — shows
/// the cover instantly and keeps working with no network at all.
class _CatalogArtworkThumb extends StatefulWidget {
  const _CatalogArtworkThumb({required this.track, required this.decodeExtent});

  final CatalogTrack track;
  final int decodeExtent;

  @override
  State<_CatalogArtworkThumb> createState() => _CatalogArtworkThumbState();
}

class _CatalogArtworkThumbState extends State<_CatalogArtworkThumb> {
  String? _diskPath;
  final ArtworkPersistenceGate _persistenceGate = ArtworkPersistenceGate();

  @override
  void initState() {
    super.initState();
    _hydrateFromDisk();
    _schedulePersistence();
  }

  @override
  void didUpdateWidget(covariant _CatalogArtworkThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.id != widget.track.id ||
        oldWidget.track.artworkUrl != widget.track.artworkUrl) {
      _diskPath = null;
      _hydrateFromDisk();
      _schedulePersistence();
    }
  }

  Future<void> _hydrateFromDisk() async {
    final String? path = await ArtworkCacheManager.instance.findCatalogArtwork(
      widget.track.id,
    );
    if (!mounted || path == null || path == _diskPath) return;
    setState(() => _diskPath = path);
  }

  @override
  Widget build(BuildContext context) {
    final String? diskPath = _diskPath;
    if (diskPath != null) {
      return Image.file(
        File(diskPath),
        fit: BoxFit.cover,
        width: 43,
        height: 43,
        cacheWidth: widget.decodeExtent,
        cacheHeight: widget.decodeExtent,
        gaplessPlayback: true,
        errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
            _buildNetwork(),
      );
    }
    return _buildNetwork();
  }

  Widget _buildNetwork() {
    final String? artworkUrl = widget.track.artworkUrl;
    if (artworkUrl == null) return const _ArtworkFallbackIcon();
    return Image(
      image: ResizeImage(
        ProxyAwareNetworkImage(artworkUrl),
        width: widget.decodeExtent,
        height: widget.decodeExtent,
        policy: ResizeImagePolicy.exact,
      ),
      fit: BoxFit.cover,
      // Decode is capped by ResizeImage above (the artwork factory may be
      // proxied, so Image.network's convenience cap cannot be used).
      errorBuilder:
          (BuildContext context, Object error, StackTrace? stackTrace) =>
              const _ArtworkFallbackIcon(),
    );
  }

  void _schedulePersistence() {
    final String identity =
        '${widget.track.id}|${widget.track.artworkUrl ?? ''}';
    if (!_persistenceGate.tryStart(identity)) return;
    unawaited(_persistToDisk());
  }

  Future<void> _persistToDisk() async {
    try {
      await CatalogService.cacheArtwork(widget.track);
      if (!mounted) return;
      await _hydrateFromDisk();
    } catch (_) {
      // Network-path artwork stays visible; disk persistence is best-effort.
    }
  }
}
