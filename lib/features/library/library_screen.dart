import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/audio/latest_operation_queue.dart';
import '../../core/audio/local_player_controller.dart';
import 'package:http/http.dart' as http;

import '../../core/utils/artwork_cache_manager.dart';
import '../../core/utils/catalog_service.dart';
import '../../core/utils/yandex_playlist_importer.dart';
import '../../core/utils/error_log_service.dart';
import '../../core/utils/performance_mode_service.dart';
import '../../shared/widgets/artwork_image.dart';
import '../../shared/widgets/blurred_container.dart';
import '../../shared/widgets/glass_dialog.dart';
import '../../shared/widgets/yandex_import_sheet.dart';
import '../../shared/widgets/shimmer_loading.dart';
import '../rooms/room_controller.dart';
import '../rooms/room_track_upload_service.dart';
import 'library_controller.dart';
import 'models/track.dart';
import '../../shared/widgets/resonanse_toast.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

/// Everything the library panels render, reduced to a comparable value.
///
/// The `Selector` around the library content compares consecutive instances
/// with `==`; two signatures are equal exactly when the panels would look the
/// same. Track lists are compared element by element on the fields the rows
/// display (`Track` itself is a mutable class without value equality), so a
/// notification that only touched hidden state costs one O(n) walk instead of
/// a rebuild of every glass panel and preview row.
@immutable
class LibraryViewSignature {
  const LibraryViewSignature({
    required this.isInitialized,
    required this.isLoading,
    required this.lastError,
    required this.scanProgressMessage,
    required this.audioPermissionPermanentlyDenied,
    required this.searchQuery,
    required this.uniqueLibraryTrackCount,
    required this.playlistCount,
    required this.likedTracks,
    required this.recentlyPlayed,
    required this.deviceTracks,
    required this.downloadedTracks,
  });

  factory LibraryViewSignature.of(LibraryController library) {
    return LibraryViewSignature(
      isInitialized: library.isInitialized,
      isLoading: library.isLoading,
      lastError: library.lastError,
      scanProgressMessage: library.scanProgressMessage,
      audioPermissionPermanentlyDenied:
          library.audioPermissionPermanentlyDenied,
      searchQuery: library.searchQuery,
      uniqueLibraryTrackCount: library.uniqueLibraryTrackCount,
      playlistCount: library.playlists.length,
      likedTracks: library.likedTracks,
      recentlyPlayed: library.recentlyPlayed,
      deviceTracks: library.deviceTracks,
      downloadedTracks: library.downloadedTracks,
    );
  }

  final bool isInitialized;
  final bool isLoading;
  final String? lastError;
  final String? scanProgressMessage;
  final bool audioPermissionPermanentlyDenied;
  final String searchQuery;
  final int uniqueLibraryTrackCount;
  final int playlistCount;
  final List<Track> likedTracks;
  final List<Track> recentlyPlayed;
  final List<Track> deviceTracks;
  final List<Track> downloadedTracks;

  /// The fields a preview row or section puts on screen.
  static bool _sameRow(Track a, Track b) =>
      identical(a, b) ||
      (a.id == b.id &&
          a.title == b.title &&
          a.artist == b.artist &&
          a.album == b.album &&
          a.artworkPath == b.artworkPath &&
          a.filePath == b.filePath &&
          a.catalogId == b.catalogId);

  static bool _sameRows(List<Track> a, List<Track> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!_sameRow(a[i], b[i])) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) {
    return other is LibraryViewSignature &&
        other.isInitialized == isInitialized &&
        other.isLoading == isLoading &&
        other.lastError == lastError &&
        other.scanProgressMessage == scanProgressMessage &&
        other.audioPermissionPermanentlyDenied ==
            audioPermissionPermanentlyDenied &&
        other.searchQuery == searchQuery &&
        other.uniqueLibraryTrackCount == uniqueLibraryTrackCount &&
        other.playlistCount == playlistCount &&
        _sameRows(other.likedTracks, likedTracks) &&
        _sameRows(other.recentlyPlayed, recentlyPlayed) &&
        _sameRows(other.deviceTracks, deviceTracks) &&
        _sameRows(other.downloadedTracks, downloadedTracks);
  }

  @override
  int get hashCode => Object.hash(
    isInitialized,
    isLoading,
    lastError,
    scanProgressMessage,
    audioPermissionPermanentlyDenied,
    searchQuery,
    uniqueLibraryTrackCount,
    playlistCount,
    likedTracks.length,
    recentlyPlayed.length,
    deviceTracks.length,
    downloadedTracks.length,
  );
}

class _LibraryScreenState extends State<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();
  final LatestOperationQueue _trackSelections = LatestOperationQueue();
  String? _preparingTrackId;

  @override
  void dispose() {
    _trackSelections.supersede();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Deliberately not Consumer3. This screen reads exactly one bit from each
    // playback controller — whether a mini-player is on screen — but
    // RoomController alone calls notifyListeners from ~38 places: every chat
    // message, every participant update, every sync tick. A Consumer rebuilt
    // the entire library (seven glass panels and every visible track row) on
    // each of them. `select` rebuilds only when the bit itself flips.
    final bool hasMiniPlayer =
        context.select<RoomController, bool>(
          (RoomController room) => room.hasActiveRoom,
        ) ||
        context.select<LocalPlayerController, bool>(
          (LocalPlayerController player) => player.hasTrack,
        );

    return Padding(
      padding: EdgeInsets.only(bottom: hasMiniPlayer ? 18 : 0),
      child: Column(
        children: <Widget>[
          // Keep the provider subscription at the content boundary. Playback
          // chrome/insets above this subtree do not need to be rebuilt when the
          // library reports scan progress or a track mutation.
          Expanded(
            // Not a Consumer: LibraryController notifies for plenty this
            // screen does not show (artwork repairs of rows that are not in a
            // preview, play-count bookkeeping, every scan heartbeat), and a
            // Consumer rebuilt seven glass panels and every preview row for
            // each of them. The selector reduces the controller to exactly
            // what these panels render and rebuilds only when that changes.
            child: Selector<LibraryController, LibraryViewSignature>(
              selector: (BuildContext context, LibraryController library) =>
                  LibraryViewSignature.of(library),
              builder:
                  (
                    BuildContext context,
                    LibraryViewSignature signature,
                    Widget? child,
                  ) => _buildLibraryContent(
                    context,
                    context.read<LibraryController>(),
                    hasMiniPlayer: hasMiniPlayer,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryContent(
    BuildContext context,
    LibraryController library, {
    required bool hasMiniPlayer,
  }) {
    final List<Track> likedTracks = library.likedTracks;
    final List<Track> recentlyPlayed = library.recentlyPlayed;
    final List<Track> deviceTracks = library.deviceTracks;
    final List<Track> downloadedTracks = library.downloadedTracks;

    return SafeArea(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 420),
        reverseDuration: const Duration(milliseconds: 260),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (Widget child, Animation<double> animation) {
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.018),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          );
        },
        child: !library.isInitialized
            ? _buildLibraryLoadingSkeleton(
                bottomPadding: hasMiniPlayer ? 90 : 18,
              )
            : ClipRect(
                key: const ValueKey<String>('library-content-ready'),
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    left: 18,
                    right: 18,
                    top: 18,
                    bottom: hasMiniPlayer ? 90 : 18,
                  ),
                  physics: const AlwaysScrollableScrollPhysics(
                    parent: BouncingScrollPhysics(),
                  ),
                  child: BackdropGroup(
                    // Summary, every section and the import button are
                    // separate glass panels stacked in one column. Each
                    // BackdropFilter would otherwise sample and blur
                    // the backdrop on its own — seven full blur passes
                    // per frame on this screen. They never overlap, so
                    // one shared backdrop is visually identical.
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildLibrarySummary(context, library),
                        const SizedBox(height: 16),
                        _buildSection(
                          context,
                          title: 'Избранное',
                          onTap: likedTracks.isEmpty
                              ? null
                              : () => _openTrackOverlay(
                                  context,
                                  'Избранное',
                                  likedTracks,
                                ),
                          child: likedTracks.isEmpty
                              ? _buildEmptyMessage('Нет избранных треков')
                              : _buildTrackPreview(
                                  context,
                                  likedTracks.take(9).toList(),
                                  queue: likedTracks,
                                ),
                        ),
                        const SizedBox(height: 14),
                        _buildSection(
                          context,
                          title: 'Недавно слушали',
                          onTap: recentlyPlayed.isEmpty
                              ? null
                              : () => _openTrackOverlay(
                                  context,
                                  'Недавно слушали',
                                  recentlyPlayed,
                                ),
                          child: recentlyPlayed.isEmpty
                              ? _buildEmptyMessage('Нет недавно прослушанных')
                              : _buildTrackPreview(
                                  context,
                                  recentlyPlayed.take(9).toList(),
                                  queue: recentlyPlayed,
                                ),
                        ),
                        const SizedBox(height: 14),
                        _buildSection(
                          context,
                          title: 'Плейлисты',
                          child: library.playlists.isEmpty
                              ? _buildEmptyMessage('Нет плейлистов')
                              : _buildPlaylistRow(context, library),
                        ),
                        const SizedBox(height: 14),
                        _buildSection(
                          context,
                          title: 'На устройстве',
                          onTap: deviceTracks.isEmpty
                              ? null
                              : () => _openTrackOverlay(
                                  context,
                                  'На устройстве',
                                  deviceTracks,
                                ),
                          child: library.isLoading
                              ? _buildScanProgress(library)
                              : deviceTracks.isEmpty
                              ? _buildDeviceEmpty(library)
                              : _buildTrackPreview(
                                  context,
                                  deviceTracks.take(9).toList(),
                                  queue: deviceTracks,
                                ),
                        ),
                        const SizedBox(height: 14),
                        _buildSection(
                          context,
                          title: 'Загруженные',
                          onTap: downloadedTracks.isEmpty
                              ? null
                              : () => _openTrackOverlay(
                                  context,
                                  'Загруженные',
                                  downloadedTracks,
                                ),
                          child: downloadedTracks.isEmpty
                              ? _buildEmptyMessage('Нет загруженных треков')
                              : _buildTrackPreview(
                                  context,
                                  downloadedTracks.take(9).toList(),
                                  queue: downloadedTracks,
                                ),
                        ),
                        const SizedBox(height: 18),
                        _buildImportButton(context),
                        const SizedBox(height: 4),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  /// Loading placeholder for the library.
  ///
  /// The skeleton only claims what the loaded screen is guaranteed to contain:
  /// the summary strip, the five sections that always exist, and the import
  /// button. It deliberately does NOT invent row counts. Earlier revisions drew
  /// three track rows per section and three playlist cards, so a user whose
  /// "Избранное" turned out empty watched three tracks dissolve into "Нет
  /// избранных треков" — the skeleton had promised content that never existed.
  /// One neutral block per section promises a panel, which is always true.
  Widget _buildLibraryLoadingSkeleton({required double bottomPadding}) {
    return SingleChildScrollView(
      key: const ValueKey<String>('library-loading-skeleton'),
      padding: EdgeInsets.fromLTRB(18, 18, 18, bottomPadding),
      physics: const NeverScrollableScrollPhysics(),
      child: ShimmerLoading(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildSkeletonSurface(
              child: const Row(
                children: <Widget>[
                  ShimmerBox(width: 74, height: 22, borderRadius: 7),
                  SizedBox(width: 10),
                  ShimmerBox(width: 26, height: 22, borderRadius: 7),
                ],
              ),
            ),
            const SizedBox(height: 16),
            for (
              int index = 0;
              index < _librarySectionCount;
              index++
            ) ...<Widget>[
              _buildLibrarySectionSkeleton(),
              if (index < _librarySectionCount - 1) const SizedBox(height: 14),
            ],
            const SizedBox(height: 18),
            _buildSkeletonSurface(
              child: const Center(
                child: ShimmerBox(width: 168, height: 20, borderRadius: 7),
              ),
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }

  /// Sections rendered by [build]: favourites, recents, playlists, on-device and
  /// downloaded. They are structural, so the skeleton can mirror them exactly.
  static const int _librarySectionCount = 5;

  Widget _buildSkeletonSurface({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
        border: Border.all(
          color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
          width: UIConstants.borderWidth,
        ),
      ),
      child: child,
    );
  }

  Widget _buildLibrarySectionSkeleton() {
    return _buildSkeletonSurface(
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // A title always follows, so a title-shaped bar is honest.
          Align(
            alignment: Alignment.centerLeft,
            child: ShimmerBox(width: 142, height: 20, borderRadius: 7),
          ),
          SizedBox(height: 16),
          // One neutral block: the panel exists, its contents are unknown.
          ShimmerBox(height: 62, borderRadius: 8),
        ],
      ),
    );
  }

  Widget _buildLibrarySummary(BuildContext context, LibraryController library) {
    return BlurredContainer(
      grouped: true,
      sigma: UIConstants.blurSigma,
      opacity: UIConstants.blurOpacity,
      borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
      border: Border.all(
        color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
        width: UIConstants.borderWidth,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: <Widget>[
          const Text(
            'Треки ',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          Text(
            '${library.uniqueLibraryTrackCount}',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImportButton(BuildContext context) {
    return BlurredContainer(
      grouped: true,
      sigma: UIConstants.blurSigma,
      opacity: UIConstants.blurOpacity,
      borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
      border: Border.all(
        color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
        width: UIConstants.borderWidth,
      ),
      padding: const EdgeInsets.all(4),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () => _showImportDialog(context),
          icon: const Icon(Icons.import_export_rounded),
          label: const Text('Перенос из других сервисов'),
          style: OutlinedButton.styleFrom(
            side: BorderSide.none,
            minimumSize: const Size(0, 48),
          ),
        ),
      ),
    );
  }

  Future<void> _showImportDialog(BuildContext context) async {
    final LibraryController library = context.read<LibraryController>();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        return YandexImportSheet(
          onImportTrack: (YandexImportedTrack imported) async {
            // 1. Persist as a catalog track (not yet played).
            await library.rememberCatalogTrack(
              imported.catalog,
              artworkPath: null,
              markPlayed: false,
            );
            // 2. Like it: imports land directly in "Избранные".
            await library.toggleLike(imported.catalog.id);
            // 3. Cache the Yandex cover as the track's artwork so the row
            //    shows art even before any SoundCloud artwork is fetched.
            unawaited(_cacheImportedArtwork(imported));
          },
        );
      },
    );
  }

  /// Stores the Yandex cover (800x800) through the shared artwork disk cache
  /// and attaches it to the remembered track. Best-effort: a missing cover
  /// never fails the import.
  Future<void> _cacheImportedArtwork(YandexImportedTrack imported) async {
    final String? coverUrl = imported.yandex.coverUrl;
    if (coverUrl == null) return;
    // Captured before the first await: this callback outlives the sheet.
    final LibraryController library = context.read<LibraryController>();
    try {
      final http.Client client = http.Client();
      try {
        final http.Response response = await client
            .get(Uri.parse(coverUrl))
            .timeout(const Duration(seconds: 12));
        final String? contentType = response.headers['content-type'];
        if (response.statusCode == 200 &&
            response.bodyBytes.isNotEmpty &&
            (contentType == null || contentType.startsWith('image/'))) {
          final String? path = await ArtworkCacheManager.instance
              .storeCatalogArtwork(imported.catalog.id, response.bodyBytes);
          if (path != null) {
            await library.setTrackArtworkPath(imported.catalog.id, path);
          }
        }
      } finally {
        client.close();
      }
    } catch (_) {
      // Artwork caching is decorative; ignore failures.
    }
  }

  Widget _buildScanProgress(LibraryController library) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      child: Column(
        children: <Widget>[
          // A scan does not know how many tracks it will find — it may find
          // none, so an honest spinner replaces any content-shaped skeleton.
          const SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 16),
          Text(
            library.scanProgressMessage ?? 'Сканирование устройства...',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.center,
          ),
          if (library.searchQuery.isEmpty &&
              !library.audioPermissionPermanentlyDenied) ...<Widget>[
            const SizedBox(height: 8),
            const Text(
              'Автопоиск проверяет только папки Music и Downloads',
              style: TextStyle(color: Colors.white38, fontSize: 12),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: library.cancelScan,
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: const Text('Остановить'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyMessage(String message) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
      child: Center(
        child: Text(
          message,
          style: const TextStyle(
            color: Colors.white54,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  Widget _buildDeviceEmpty(LibraryController library) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      child: Column(
        children: <Widget>[
          Text(
            library.searchQuery.isNotEmpty
                ? 'По запросу ничего не найдено'
                : (library.lastError ?? 'Музыка ещё не просканирована'),
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 10),
          if (library.audioPermissionPermanentlyDenied)
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: () async {
                    await library.openAudioPermissionSettings();
                  },
                  icon: const Icon(Icons.settings_rounded, size: 18),
                  label: const Text('Открыть настройки'),
                ),
                TextButton.icon(
                  onPressed: library.isLoading ? null : library.scanLocalMusic,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Проверить снова'),
                ),
              ],
            )
          else
            TextButton.icon(
              onPressed: library.isLoading ? null : library.scanLocalMusic,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Сканировать музыку'),
            ),
        ],
      ),
    );
  }

  Widget _buildSection(
    BuildContext context, {
    required String title,
    required Widget child,
    VoidCallback? onTap,
  }) {
    return BlurredContainer(
      grouped: true,
      sigma: UIConstants.blurSigma,
      opacity: UIConstants.blurOpacity,
      borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
      border: Border.all(
        color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
        width: UIConstants.borderWidth,
      ),
      child: Column(
        children: <Widget>[
          // Заголовок секции
          Padding(
            padding: const EdgeInsets.fromLTRB(
              18,
              16,
              18,
              8,
            ), // 🎯 PADDING: Отступы заголовка секции
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (onTap != null)
                  IconButton(
                    tooltip: 'Открыть раздел «$title»',
                    icon: const Icon(Icons.arrow_forward_rounded, size: 24),
                    onPressed: onTap,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                  ),
              ],
            ),
          ),
          // Контент
          child,
        ],
      ),
    );
  }

  Widget _buildTrackGrid(
    BuildContext context,
    List<Track> tracks, {
    required List<Track> queue,
  }) {
    return SizedBox(
      height: 208,
      child: GridView.builder(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisExtent: 238,
          crossAxisSpacing: 6,
          mainAxisSpacing: 8,
        ),
        itemCount: tracks.length,
        itemBuilder: (BuildContext context, int index) {
          return _buildTrackListItem(context, tracks[index], queue: queue);
        },
      ),
    );
  }

  Widget _buildTrackPreview(
    BuildContext context,
    List<Track> tracks, {
    required List<Track> queue,
  }) {
    // Six items fill two complete columns. До этого порога обычный список
    // остаётся компактнее и не создаёт пустых ячеек сетки.
    if (tracks.length >= 6) {
      return _buildTrackGrid(context, tracks, queue: queue);
    }
    return _buildTrackList(context, tracks, queue: queue);
  }

  Widget _buildTrackList(
    BuildContext context,
    List<Track> tracks, {
    required List<Track> queue,
  }) {
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      itemCount: tracks.length,
      separatorBuilder: (BuildContext context, int index) =>
          const SizedBox(height: 8),
      itemBuilder: (BuildContext context, int index) {
        return _buildTrackListItem(context, tracks[index], queue: queue);
      },
    );
  }

  Future<void> _openTrackOverlay(
    BuildContext context,
    String title,
    List<Track> tracks,
  ) async {
    if (tracks.isEmpty || !mounted) return;
    final List<Track> queue = List<Track>.unmodifiable(tracks);
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierDismissible: true,
        barrierColor: Colors.black.withValues(alpha: 0.34),
        barrierLabel: 'Закрыть список $title',
        transitionDuration: const Duration(milliseconds: 360),
        reverseTransitionDuration: const Duration(milliseconds: 280),
        pageBuilder:
            (
              BuildContext context,
              Animation<double> animation,
              Animation<double> secondaryAnimation,
            ) {
              return LibraryTrackOverlay(
                title: title,
                tracks: queue,
                onTrackSelected: (Track track) =>
                    _playTrack(context, track, queue),
              );
            },
        transitionsBuilder:
            (
              BuildContext context,
              Animation<double> animation,
              Animation<double> secondaryAnimation,
              Widget child,
            ) {
              final CurvedAnimation curved = CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
                reverseCurve: Curves.easeInCubic,
              );
              return FadeTransition(
                opacity: curved,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.08),
                    end: Offset.zero,
                  ).animate(curved),
                  child: child,
                ),
              );
            },
      ),
    );
  }

  Future<bool> _playTrack(
    BuildContext context,
    Track track,
    List<Track> queue,
  ) async {
    final int generation = _trackSelections.supersede();
    if (mounted) {
      setState(() => _preparingTrackId = track.id);
    }

    var played = false;
    try {
      await _trackSelections.enqueue(generation, () async {
        played = await _runTrackSelection(context, track, queue, generation);
      });
      return played;
    } finally {
      if (mounted && _trackSelections.isCurrent(generation)) {
        setState(() => _preparingTrackId = null);
      }
    }
  }

  Future<bool> _runTrackSelection(
    BuildContext context,
    Track track,
    List<Track> queue,
    int generation,
  ) async {
    final RoomController roomController = context.read<RoomController>();
    final LibraryController library = context.read<LibraryController>();
    if (roomController.hasActiveRoom) {
      if (roomController.isRoomLeader) {
        return _playTrackInRoom(
          context,
          track,
          library,
          roomController,
          generation,
        );
      }
      final bool? shouldLeave = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          return GlassDialog(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text(
                  'Вы в комнате',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Чтобы воспроизвести трек локально, нужно выйти из комнаты. Выйти сейчас?',
                  style: TextStyle(color: Colors.white70, height: 1.4),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 22),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(dialogContext).pop(false),
                        child: const Text('Отмена'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                        child: const Text('Выйти'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
      if (!_trackSelections.isCurrent(generation)) return false;
      if (shouldLeave != true) return false;
      await roomController.leaveRoom();
      if (!_trackSelections.isCurrent(generation)) return false;
    }

    try {
      if (track.catalogId != null) {
        library.setCurrentPlaylist(queue, track.id);
        await AudioPlayerService.instance.playRememberedTrack(track);
        if (!_trackSelections.isCurrent(generation)) return false;
        await library.markAsPlayed(track.id);
        return true;
      }
      final bool fileExists = await File(track.filePath).exists();
      if (!_trackSelections.isCurrent(generation)) return false;
      if (!fileExists) {
        await ErrorLogService.record(
          'LibraryScreen.playLocalTrack',
          'Файл трека не найден: ${track.filePath}',
        );
        if (context.mounted) {
          showResonanseToast(
            context,
            'Файл трека не найден. Скачайте его или пересканируйте библиотеку.',
          );
        }
        return false;
      }

      library.setCurrentPlaylist(queue, track.id);
      await AudioPlayerService.instance.playLocalTrack(
        trackId: track.id,
        filePath: track.filePath,
        title: track.title,
        artist: track.artist,
        album: track.album,
        artworkPath: track.artworkPath,
      );
      if (!_trackSelections.isCurrent(generation)) return false;
      await library.markAsPlayed(track.id);
      return true;
    } catch (error) {
      debugPrint('[LibraryScreen] Error playing track: $error');
      if (context.mounted && _trackSelections.isCurrent(generation)) {
        showResonanseToast(context, 'Ошибка воспроизведения трека');
      }
      return false;
    }
  }

  Future<bool> _playTrackInRoom(
    BuildContext context,
    Track track,
    LibraryController library,
    RoomController roomController,
    int generation,
  ) async {
    try {
      if (!roomController.canControlRoom) {
        throw StateError('Нет подключения к комнате');
      }
      final File localFile = File(track.filePath);
      final bool hasLocalFile =
          track.filePath.trim().isNotEmpty && await localFile.exists();
      if (!_trackSelections.isCurrent(generation)) return false;
      late final String trackUrl;

      if (hasLocalFile) {
        final String filename = localFile.uri.pathSegments.isEmpty
            ? '${track.title}.mp3'
            : localFile.uri.pathSegments.last;
        trackUrl = await RoomTrackUploadService.upload(
          roomController: roomController,
          filePath: track.filePath,
          originalFilename: filename,
        );
        if (!_trackSelections.isCurrent(generation)) return false;
      } else if (track.catalogId != null && track.catalogId!.isNotEmpty) {
        final CatalogPlayback playback =
            await CatalogService.prepareRoomPlayback(track.catalogId!);
        if (!_trackSelections.isCurrent(generation)) return false;
        trackUrl = playback.url;
        await library.rememberCatalogTrack(
          playback.track,
          artworkPath: track.artworkPath,
          markPlayed: false,
        );
        if (!_trackSelections.isCurrent(generation)) return false;
      } else {
        throw const FileSystemException(
          'Файл трека не найден. Пересканируйте библиотеку.',
        );
      }

      final bool published = roomController.publishRoomTrack(
        trackUrl: trackUrl,
        title: track.title,
        artist: track.artist,
        artworkPath: track.artworkPath,
      );
      if (!published) {
        throw StateError(
          'Трек подготовлен, но связь потеряна. Повторите публикацию в плеере после подключения.',
        );
      }
      await library.markAsPlayed(track.id);
      return true;
    } catch (error, stackTrace) {
      debugPrint('[LibraryScreen] Error playing room track: $error');
      await ErrorLogService.record(
        'LibraryScreen.playRoomTrack',
        error,
        stackTrace,
      );
      if (context.mounted && _trackSelections.isCurrent(generation)) {
        final String message = error
            .toString()
            .replaceFirst('Exception: ', '')
            .replaceFirst('Bad state: ', '');
        showResonanseToast(context, message);
      }
      return false;
    }
  }

  Widget _buildTrackListItem(
    BuildContext context,
    Track track, {
    List<Track>? queue,
  }) {
    return Selector<
      LocalPlayerController,
      ({bool isCurrentTrack, bool isPlaying})
    >(
      selector: (BuildContext context, LocalPlayerController localPlayer) {
        final bool isCurrentTrack = localPlayer.currentTrackId == track.id;
        return (
          isCurrentTrack: isCurrentTrack,
          isPlaying: isCurrentTrack && localPlayer.isPlaying,
        );
      },
      builder:
          (
            BuildContext context,
            ({bool isCurrentTrack, bool isPlaying}) playback,
            Widget? child,
          ) {
            final bool isCurrentTrack = playback.isCurrentTrack;
            final bool isPlaying = playback.isPlaying;
            final bool isPreparing = _preparingTrackId == track.id;

            return InkWell(
              onTap: isPreparing
                  ? null
                  : () async {
                      await _playTrack(
                        context,
                        track,
                        queue ?? context.read<LibraryController>().tracks,
                      );
                    },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 6,
                ), // 🎯 PADDING: Вертикальный отступ элемента трека
                child: Row(
                  children: <Widget>[
                    // Миниатюра обложки
                    Stack(
                      children: <Widget>[
                        Container(
                          width: 48, // 🎯 SIZE: Размер обложки трека
                          height: 48, // 🎯 SIZE: Размер обложки трека
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: track.artworkPath != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: ArtworkImage.square(
                                    path: track.artworkPath!,
                                    dimension: 48,
                                  ),
                                )
                              : Icon(
                                  Icons.music_note_rounded,
                                  size: 24,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                        ),
                        // Индикатор воспроизведения поверх обложки
                        if (isPlaying || isPreparing)
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Center(
                              child: isPreparing
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : _WaveformIndicator(),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(
                      width: 14,
                    ), // 🎯 SPACING: Отступ между обложкой и текстом
                    // Название и исполнитель
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            track.title,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: isCurrentTrack
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                                ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            track.artist,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
    );
  }

  Widget _buildPlaylistRow(BuildContext context, LibraryController library) {
    final List<Playlist> playlists = library.playlists;
    return ClipRect(
      child: SizedBox(
        height: 200,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ), // 🎯 PHYSICS: iOS-стиль отскока для горизонтального скролла
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          itemCount: playlists.length,
          itemBuilder: (BuildContext context, int index) {
            final Playlist playlist = playlists[index];
            return Padding(
              padding: EdgeInsets.only(
                right: index < playlists.length - 1 ? 12 : 0,
              ),
              child: _buildPlaylistCard(context, library, playlist),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPlaylistCard(
    BuildContext context,
    LibraryController library,
    Playlist playlist,
  ) {
    final List<Track> playlistTracks = library.tracksForPlaylist(playlist);
    return GestureDetector(
      onTap: playlistTracks.isEmpty
          ? null
          : () => _openTrackOverlay(context, playlist.name, playlistTracks),
      child: SizedBox(
        width: 140,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 140,
              height: 140,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: playlist.coverPath != null
                  ? ArtworkImage.square(
                      path: playlist.coverPath!,
                      dimension: 140,
                      fallback: _playlistFallback(context),
                    )
                  : _playlistFallback(context),
            ),
            const SizedBox(height: 8),
            Text(
              playlist.name,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              '${playlist.trackIds.length} треков',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playlistFallback(BuildContext context) {
    return Icon(
      Icons.queue_music_rounded,
      size: 48,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
  }
}

@visibleForTesting
const int waveformAnimationControllerCountForTesting = 1;

@visibleForTesting
bool waveformAnimationEnabledForTesting(bool effectsDisabled) =>
    !effectsDisabled;

// Анимированный индикатор волн
class _WaveformIndicator extends StatefulWidget {
  @override
  State<_WaveformIndicator> createState() => _WaveformIndicatorState();
}

class _WaveformIndicatorState extends State<_WaveformIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _effectsDisabled = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _effectsDisabled = performanceEffectsDisabledDependency(context);
    if (!waveformAnimationEnabledForTesting(_effectsDisabled)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!waveformAnimationEnabledForTesting(_effectsDisabled)) {
      return RepaintBoundary(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[_waveBar(15), _waveBar(18), _waveBar(13)],
        ),
      );
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            SizedBox(width: 3),
            SizedBox(width: 3),
            SizedBox(width: 3),
          ],
        ),
        builder: (BuildContext context, Widget? child) {
          final double phase = _controller.value;
          return Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              _waveBar(12 + 6 * phase),
              _waveBar(12 + 6 * ((phase + 0.17) % 1.0)),
              _waveBar(12 + 6 * ((phase + 0.34) % 1.0)),
            ],
          );
        },
      ),
    );
  }

  Widget _waveBar(double height) {
    return Container(
      width: 3,
      height: height,
      margin: const EdgeInsets.symmetric(horizontal: 1.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

class LibraryTrackOverlay extends StatelessWidget {
  const LibraryTrackOverlay({
    required this.title,
    required this.tracks,
    required this.onTrackSelected,
    super.key,
  });

  final String title;
  final List<Track> tracks;
  final Future<bool> Function(Track track) onTrackSelected;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: ColoredBox(color: Colors.black.withValues(alpha: 0.78)),
          ),
          SafeArea(
            child: Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 18, 14),
                  child: Row(
                    children: <Widget>[
                      IconButton(
                        tooltip: 'Закрыть',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '${tracks.length} ${_trackCountLabel(tracks.length)}',
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                    physics: const BouncingScrollPhysics(),
                    itemCount: tracks.length,
                    separatorBuilder: (BuildContext context, int index) =>
                        const SizedBox(height: 8),
                    itemBuilder: (BuildContext context, int index) {
                      final Track track = tracks[index];
                      return _LibraryOverlayTrackTile(
                        track: track,
                        onTap: () async {
                          final bool played = await onTrackSelected(track);
                          if (played && context.mounted) {
                            Navigator.of(context).pop();
                          }
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _trackCountLabel(int count) {
  final int mod10 = count % 10;
  final int mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) return 'трек';
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return 'трека';
  }
  return 'треков';
}

class _LibraryOverlayTrackTile extends StatelessWidget {
  const _LibraryOverlayTrackTile({required this.track, required this.onTap});

  final Track track;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.055),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: <Widget>[
              _LibraryArtwork(track: track, size: 52, radius: 10),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.play_arrow_rounded, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }
}

class _LibraryArtwork extends StatelessWidget {
  const _LibraryArtwork({
    required this.track,
    required this.size,
    required this.radius,
  });

  final Track track;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final Widget fallback = ColoredBox(
      color: Colors.white.withValues(alpha: 0.09),
      child: Icon(
        Icons.music_note_rounded,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: track.artworkPath == null
            ? fallback
            : ArtworkImage.square(
                path: track.artworkPath!,
                dimension: size,
                fallback: fallback,
              ),
      ),
    );
  }
}
