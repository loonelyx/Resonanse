import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/audio/latest_operation_queue.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/catalog_service.dart';
import '../../core/utils/error_log_service.dart';
import '../../shared/widgets/blurred_container.dart';
import '../../shared/widgets/glass_dialog.dart';
import '../../shared/widgets/shimmer_loading.dart';
import '../rooms/room_controller.dart';
import '../rooms/room_track_upload_service.dart';
import 'library_controller.dart';
import 'models/track.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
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
    return Consumer3<LibraryController, RoomController, LocalPlayerController>(
      builder:
          (
            BuildContext context,
            LibraryController library,
            RoomController roomController,
            LocalPlayerController localPlayer,
            Widget? child,
          ) {
            final bool hasMiniPlayer =
                roomController.hasActiveRoom || localPlayer.hasTrack;

            return Padding(
              padding: EdgeInsets.only(bottom: hasMiniPlayer ? 18 : 0),
              child: Column(
                children: <Widget>[
                  // Контент
                  Expanded(child: _buildLibraryContent(context, library)),
                ],
              ),
            );
          },
    );
  }

  Widget _buildLibraryContent(BuildContext context, LibraryController library) {
    return Consumer2<RoomController, LocalPlayerController>(
      builder:
          (
            BuildContext context,
            RoomController roomController,
            LocalPlayerController localPlayer,
            Widget? child,
          ) {
            final bool hasMiniPlayer =
                roomController.hasActiveRoom || localPlayer.hasTrack;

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
                                    ? _buildEmptyMessage(
                                        'Нет недавно прослушанных',
                                      )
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
                                    ? _buildEmptyMessage(
                                        'Нет загруженных треков',
                                      )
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
            );
          },
    );
  }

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
            _buildLibrarySectionSkeleton(rows: 3),
            const SizedBox(height: 14),
            _buildLibrarySectionSkeleton(rows: 3),
            const SizedBox(height: 14),
            _buildPlaylistSectionSkeleton(),
            const SizedBox(height: 14),
            _buildLibrarySectionSkeleton(rows: 3),
          ],
        ),
      ),
    );
  }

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

  Widget _buildLibrarySectionSkeleton({required int rows}) {
    return _buildSkeletonSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const ShimmerBox(width: 142, height: 20, borderRadius: 7),
          const SizedBox(height: 18),
          for (int index = 0; index < rows; index++) ...<Widget>[
            const Row(
              children: <Widget>[
                ShimmerBox(width: 48, height: 48, borderRadius: 6),
                SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      FractionallySizedBox(
                        widthFactor: 0.72,
                        child: ShimmerBox(height: 13, borderRadius: 5),
                      ),
                      SizedBox(height: 9),
                      FractionallySizedBox(
                        widthFactor: 0.46,
                        child: ShimmerBox(height: 10, borderRadius: 5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (index < rows - 1) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _buildPlaylistSectionSkeleton() {
    return _buildSkeletonSurface(
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ShimmerBox(width: 110, height: 20, borderRadius: 7),
          SizedBox(height: 18),
          Row(
            children: <Widget>[
              Expanded(child: ShimmerBox(height: 122, borderRadius: 12)),
              SizedBox(width: 12),
              Expanded(child: ShimmerBox(height: 122, borderRadius: 12)),
              SizedBox(width: 12),
              Expanded(child: ShimmerBox(height: 122, borderRadius: 12)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLibrarySummary(BuildContext context, LibraryController library) {
    return BlurredContainer(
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
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return GlassDialog(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                'Перенос из других сервисов',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              const Text(
                'Импорт из VK Музыки, Яндекс Музыки и Spotify появится в следующем этапе.',
                style: TextStyle(color: Colors.white70, height: 1.4),
              ),
              const SizedBox(height: 22),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Понятно'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildScanProgress(LibraryController library) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      child: Column(
        children: <Widget>[
          ShimmerLoading(
            child: Column(
              children: <Widget>[
                for (int index = 0; index < 3; index++) ...<Widget>[
                  const Row(
                    children: <Widget>[
                      ShimmerBox(width: 48, height: 48, borderRadius: 6),
                      SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            FractionallySizedBox(
                              widthFactor: 0.74,
                              child: ShimmerBox(height: 13, borderRadius: 5),
                            ),
                            SizedBox(height: 9),
                            FractionallySizedBox(
                              widthFactor: 0.44,
                              child: ShimmerBox(height: 10, borderRadius: 5),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (index < 2) const SizedBox(height: 10),
                ],
              ],
            ),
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
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Файл трека не найден. Скачайте его или пересканируйте библиотеку.',
              ),
            ),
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
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Ошибка воспроизведения трека')),
        );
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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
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
                                  child: Image.file(
                                    File(track.artworkPath!),
                                    fit: BoxFit.cover,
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
                  ? Image.file(
                      File(playlist.coverPath!),
                      fit: BoxFit.cover,
                      errorBuilder:
                          (
                            BuildContext context,
                            Object error,
                            StackTrace? stackTrace,
                          ) => _playlistFallback(context),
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

// Анимированный индикатор волн
class _WaveformIndicator extends StatefulWidget {
  @override
  State<_WaveformIndicator> createState() => _WaveformIndicatorState();
}

class _WaveformIndicatorState extends State<_WaveformIndicator>
    with TickerProviderStateMixin {
  late List<AnimationController> _controllers;

  @override
  void initState() {
    super.initState();
    _controllers = List.generate(3, (int index) {
      final AnimationController controller = AnimationController(
        vsync: this,
        duration: Duration(milliseconds: 400 + (index * 100)),
      );
      controller.repeat(reverse: true);
      return controller;
    });
  }

  @override
  void dispose() {
    for (final AnimationController controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: List.generate(3, (int index) {
        return AnimatedBuilder(
          animation: _controllers[index],
          builder: (BuildContext context, Widget? child) {
            return Container(
              width: 3,
              height: 12 + (6 * _controllers[index].value),
              margin: EdgeInsets.symmetric(horizontal: 1.5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(2),
              ),
            );
          },
        );
      }),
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
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.78)),
            ),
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
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: track.artworkPath == null
            ? ColoredBox(
                color: Colors.white.withValues(alpha: 0.09),
                child: Icon(
                  Icons.music_note_rounded,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              )
            : Image.file(
                File(track.artworkPath!),
                fit: BoxFit.cover,
                errorBuilder:
                    (
                      BuildContext context,
                      Object error,
                      StackTrace? stackTrace,
                    ) => ColoredBox(
                      color: Colors.white.withValues(alpha: 0.09),
                      child: Icon(
                        Icons.music_note_rounded,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
              ),
      ),
    );
  }
}
