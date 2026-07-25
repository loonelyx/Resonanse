import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/error_log_service.dart';
import '../../shared/widgets/blurred_container.dart';
import '../rooms/room_controller.dart';
import 'library_controller.dart';
import 'models/track.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer3<LibraryController, RoomController, LocalPlayerController>(
      builder: (BuildContext context, LibraryController library, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
        final bool hasMiniPlayer = roomController.hasActiveRoom || localPlayer.hasTrack;

        return Padding(
          padding: EdgeInsets.only(bottom: hasMiniPlayer ? 18 : 0),
          child: Column(
            children: <Widget>[
              // Контент
              Expanded(
                child: _buildLibraryContent(context, library),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLibraryContent(BuildContext context, LibraryController library) {
    return Consumer2<RoomController, LocalPlayerController>(
      builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
        final bool hasMiniPlayer = roomController.hasActiveRoom || localPlayer.hasTrack;

        return SafeArea(
          child: ClipRect(
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                left: 18,
                right: 18,
                top: 18,
                bottom: hasMiniPlayer ? 90 : 18,
              ),
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
        // Треки count в контейнере
        BlurredContainer(
          sigma: UIConstants.blurSigma,
          opacity: UIConstants.blurOpacity,
          borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
          border: Border.all(
            color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
            width: UIConstants.borderWidth,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12), // 🎯 PADDING: Внутренний отступ счётчика треков
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Треки ',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '${library.tracks.length}',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18), // 🎯 SPACING: Отступ между счётчиком и секциями
        // Лайкнутые треки (приоритет 1)
        _buildSection(
          context,
          title: 'Избранное',
          hasContent: library.likedTracks.isNotEmpty,
          onTap: library.likedTracks.isNotEmpty
              ? () {
                  // TODO: Navigate to liked tracks
                }
              : null,
          child: library.likedTracks.isNotEmpty
              ? _buildTrackList(context, library.likedTracks.take(9).toList())
              : _buildEmptyMessage('Нет избранных треков'),
        ),
        const SizedBox(height: 14), // 🎯 SPACING: Отступ между секциями
        // Недавно слушали (приоритет 2 если есть контент)
        if (library.recentlyPlayed.isNotEmpty) ...<Widget>[
          _buildSection(
            context,
            title: 'Недавно слушали',
            hasContent: true,
            onTap: () {
              // TODO: Navigate to recently played
            },
            child: _buildTrackList(context, library.recentlyPlayed.take(9).toList()),
          ),
          const SizedBox(height: 14), // 🎯 SPACING: Отступ между секциями
        ],
        // Плейлисты (приоритет 3)
        _buildSection(
          context,
          title: 'Плейлисты',
          hasContent: library.playlists.isNotEmpty,
          child: library.playlists.isNotEmpty
              ? _buildPlaylistRow(context, library.playlists)
              : _buildEmptyMessage('Нет плейлистов'),
        ),
        const SizedBox(height: 14), // 🎯 SPACING: Отступ между секциями
        // Недавно слушали (если пусто, показываем после плейлистов)
        if (library.recentlyPlayed.isEmpty) ...<Widget>[
          _buildSection(
            context,
            title: 'Недавно слушали',
            hasContent: false,
            onTap: null,
            child: _buildEmptyMessage('Нет недавно прослушанных'),
          ),
          const SizedBox(height: 14), // 🎯 SPACING: Отступ между секциями
        ],
        // На устройстве (приоритет 4)
        _buildSection(
          context,
          title: 'На устройстве',
          hasContent: library.filteredTracks.isNotEmpty,
          onTap: () {
            if (library.tracks.isEmpty) {
              // Запрашиваем разрешение и сканируем
              library.scanLocalMusic();
            } else {
              // TODO: Navigate to all tracks
            }
          },
          child: library.isLoading
              ? _buildScanProgress(library)
              : library.filteredTracks.isNotEmpty
                  ? _buildTrackList(context, library.filteredTracks.take(9).toList())
                  : library.searchQuery.isNotEmpty
                      ? _buildEmptyMessage('Ничего не найдено')
                      : _buildEmptyMessage(library.lastError ?? 'Нажмите для сканирования устройства'),
        ),
        const SizedBox(height: 14), // 🎯 SPACING: Отступ между секциями
        // Загруженные (оффлайн) - всегда в конце
        _buildSection(
          context,
          title: 'Загруженные',
          hasContent: false,
          onTap: null,
          child: _buildEmptyMessage('Нет загруженных треков'),
        ),
        const SizedBox(height: 20), // 🎯 SPACING: Отступ перед кнопкой переноса
        // Кнопка переноса
        BlurredContainer(
          sigma: UIConstants.blurSigma,
          opacity: UIConstants.blurOpacity,
          borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
          border: Border.all(
            color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
            width: UIConstants.borderWidth,
          ),
          padding: const EdgeInsets.all(4), // 🎯 PADDING: Внутренний отступ кнопки переноса
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () {
                // TODO: Import from other services
              },
              icon: const Icon(Icons.import_export),
              label: const Text('Перенос из других сервисов'),
              style: OutlinedButton.styleFrom(
                side: BorderSide.none,
              ),
            ),
          ),
        ),
        // Динамический отступ в зависимости от наличия мини-плеера
        Consumer2<RoomController, LocalPlayerController>(
          builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
            final bool hasMiniPlayer = roomController.hasActiveRoom || localPlayer.hasTrack;
            return SizedBox(height: hasMiniPlayer ? 0 : 4); // 🎯 SPACING: Отступ снизу контента (больше если есть мини-плеер)
          },
        ),
      ],
    ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildScanProgress(LibraryController library) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 22),
      child: Column(
        children: <Widget>[
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 12),
          Text(
            library.scanProgressMessage ?? 'Сканирование устройства...',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.center,
          ),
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
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 28), // 🎯 PADDING: Отступы пустого сообщения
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

  Widget _buildSection(
    BuildContext context, {
    required String title,
    required Widget child,
    VoidCallback? onTap,
    bool hasContent = true,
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
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 8), // 🎯 PADDING: Отступы заголовка секции
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (onTap != null)
                  IconButton(
                    icon: const Icon(Icons.arrow_forward_rounded, size: 24),
                    onPressed: onTap,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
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

  Widget _buildTrackList(BuildContext context, List<Track> tracks) {
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14), // 🎯 PADDING: Отступы списка треков
      itemCount: tracks.length,
      separatorBuilder: (BuildContext context, int index) => const SizedBox(height: 8), // 🎯 SPACING: Отступ между треками
      itemBuilder: (BuildContext context, int index) {
        return _buildTrackListItem(context, tracks[index]);
      },
    );
  }

  Widget _buildTrackListItem(BuildContext context, Track track) {
    return Consumer2<LocalPlayerController, RoomController>(
      builder: (BuildContext context, LocalPlayerController localPlayer, RoomController roomController, Widget? child) {
        final bool isCurrentTrack = localPlayer.currentTrackId == track.id;
        final bool isPlaying = isCurrentTrack && localPlayer.isPlaying;

        return InkWell(
          onTap: () async {
            final LibraryController library = context.read<LibraryController>();
            // Проверяем, находится ли пользователь в комнате
            if (roomController.hasActiveRoom) {
              final bool? shouldLeave = await showDialog<bool>(
                context: context,
                barrierColor: Colors.black.withValues(alpha: 0.7),
                builder: (BuildContext context) {
                  return Dialog(
                    backgroundColor: Colors.transparent,
                    child: BlurredContainer(
                      sigma: UIConstants.blurSigma,
                      opacity: UIConstants.blurOpacity,
                      borderRadius: BorderRadius.circular(UIConstants.borderRadiusLarge),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
                        width: UIConstants.borderWidth,
                      ),
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Text(
                            'Вы в комнате',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'Чтобы воспроизвести трек локально, нужно выйти из комнаты. Выйти сейчас?',
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.4,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 24),
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () => Navigator.of(context).pop(false),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 48),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  child: const Text('Отмена'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: FilledButton(
                                  onPressed: () => Navigator.of(context).pop(true),
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(0, 48),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  child: const Text('Выйти'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );

              if (shouldLeave != true) return;

              // Выходим из комнаты
              await roomController.leaveRoom();
            }

            // Воспроизводим трек локально через AudioPlayerService
            try {
              final bool fileExists = await File(track.filePath).exists();
              if (!fileExists) {
                await ErrorLogService.record(
                  'LibraryScreen.playLocalTrack',
                  'Файл трека не найден: ${track.filePath}',
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Файл трека не найден. Пересканируйте библиотеку.')),
                  );
                }
                return;
              }

              // Устанавливаем текущий плейлист
              // Используем все треки библиотеки как плейлист
              library.setCurrentPlaylist(library.tracks, track.id);

              await AudioPlayerService.instance.playLocalTrack(
                trackId: track.id,
                filePath: track.filePath,
                title: track.title,
                artist: track.artist,
                album: track.album,
                artworkPath: track.artworkPath,
              );
              await library.markAsPlayed(track.id);
            } catch (e) {
              debugPrint('[LibraryScreen] Error playing track: $e');
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Ошибка воспроизведения трека')),
                );
              }
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6), // 🎯 PADDING: Вертикальный отступ элемента трека
            child: Row(
              children: <Widget>[
                // Миниатюра обложки
                Stack(
                  children: <Widget>[
                    Container(
                      width: 48, // 🎯 SIZE: Размер обложки трека
                      height: 48, // 🎯 SIZE: Размер обложки трека
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surfaceContainerHighest,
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
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                    ),
                    // Индикатор воспроизведения поверх обложки
                    if (isPlaying)
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Center(
                          child: _WaveformIndicator(),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 14), // 🎯 SPACING: Отступ между обложкой и текстом
                // Название и исполнитель
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        track.title,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                              color: isCurrentTrack ? Theme.of(context).colorScheme.primary : null,
                            ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        track.artist,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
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

  Widget _buildPlaylistRow(BuildContext context, List<Playlist> playlists) {
    return ClipRect(
      child: SizedBox(
        height: 200,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()), // 🎯 PHYSICS: iOS-стиль отскока для горизонтального скролла
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          itemCount: playlists.length,
          itemBuilder: (BuildContext context, int index) {
            final Playlist playlist = playlists[index];
            return Padding(
              padding: EdgeInsets.only(right: index < playlists.length - 1 ? 12 : 0),
              child: _buildPlaylistCard(context, playlist),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPlaylistCard(BuildContext context, Playlist playlist) {
    return GestureDetector(
      onTap: () {
        // TODO: Open playlist
      },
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
              child: Icon(
                Icons.queue_music_rounded,
                size: 48,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              playlist.name,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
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
}

// Анимированный индикатор волн
class _WaveformIndicator extends StatefulWidget {
  @override
  State<_WaveformIndicator> createState() => _WaveformIndicatorState();
}

class _WaveformIndicatorState extends State<_WaveformIndicator> with TickerProviderStateMixin {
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
