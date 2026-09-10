import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../core/audio/audio_player_service.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/artwork_cache_manager.dart';
import '../../core/utils/audio_file_picker.dart';
import '../../core/utils/audio_metadata_service.dart';
import '../../core/utils/audio_upload_format.dart';
import '../../core/utils/catalog_service.dart';
import '../../core/utils/performance_mode_service.dart';
import '../../core/utils/error_log_service.dart';
import '../../core/utils/url_utils.dart';
import '../../core/utils/user_utils.dart';
import '../../features/library/library_controller.dart';
import '../../features/library/models/catalog_track.dart';
import 'resonanse_toast.dart';
import '../../features/library/models/track.dart';
import '../../features/rooms/room_controller.dart';
import '../../features/rooms/room_track_upload_service.dart';
import 'artwork_image.dart';
import 'blurred_container.dart';

typedef _FullPlayerVisualState = ({
  bool isRoomMode,
  bool roomIsConnecting,
  bool roomConnected,
  String? roomTrackUrl,
  String? roomTrackTitle,
  String? roomTrackArtist,
  String? roomArtworkPath,
  bool roomPlaybackSuppressed,
  bool roomLocallyInSync,
  bool roomDisplayPlaying,
  bool roomLeader,
  String? pendingRoomTrackUrl,
  String? roomOwnerId,
  String? roomOwnerNickname,
  String? localTrackId,
  String? localTrackTitle,
  String? localTrackArtist,
  String? localArtworkPath,
  Duration localDuration,
  bool localPlayWhenReady,
  int playlistRevision,
  int currentTrackIndex,
  bool? currentTrackLiked,
  bool? currentTrackDownloaded,
});

const Duration fullPlayerEnterDuration = Duration(milliseconds: 460);
const Duration fullPlayerExitDuration = Duration(milliseconds: 360);

Route<void> fullPlayerRoute() {
  return PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Colors.transparent,
    transitionDuration: fullPlayerEnterDuration,
    reverseTransitionDuration: fullPlayerExitDuration,
    pageBuilder:
        (
          BuildContext context,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
        ) => const FullPlayerScreen(),
    transitionsBuilder:
        (
          BuildContext context,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
          Widget child,
        ) {
          if (MediaQuery.disableAnimationsOf(context)) return child;
          final Animation<double> curved = CurvedAnimation(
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
  );
}

class FullPlayerScreen extends StatelessWidget {
  const FullPlayerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final bool lowEnd = performanceEffectsDisabled(context);
    final bool animationsDisabled = MediaQuery.disableAnimationsOf(context);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: lowEnd
                ? const ColoredBox(color: Color(0xB8000000))
                : BackdropFilter(
                    filter: ImageFilter.blur(
                      sigmaX: animationsDisabled ? 7 : 14,
                      sigmaY: animationsDisabled ? 7 : 14,
                      tileMode: TileMode.clamp,
                    ),
                    // Без тёмной вуали: яркость фонового шейдера сохраняется.
                    child: const ColoredBox(color: Color(0x03FFFFFF)),
                  ),
          ),
          Selector3<
            RoomController,
            LocalPlayerController,
            LibraryController,
            _FullPlayerVisualState
          >(
            selector:
                (
                  BuildContext context,
                  RoomController roomController,
                  LocalPlayerController localPlayer,
                  LibraryController libraryController,
                ) {
                  final Track? currentTrack = libraryController.trackById(
                    localPlayer.currentTrackId,
                  );
                  // participantsRevision/messagesRevision are deliberately NOT
                  // part of this record: they change on every roster update and
                  // every chat message, while the sections that use them own
                  // their own Selector further down. Including them here
                  // rebuilt the artwork and all five blur panels per message.
                  return (
                    isRoomMode: roomController.hasActiveRoom,
                    roomIsConnecting: roomController.isConnecting,
                    roomConnected: roomController.isConnected,
                    roomTrackUrl: roomController.currentTrackUrl,
                    roomTrackTitle: roomController.currentTrackTitle,
                    roomTrackArtist: roomController.currentTrackArtist,
                    roomArtworkPath: roomController.currentTrackArtworkPath,
                    roomPlaybackSuppressed: roomController.isPlaybackSuppressed,
                    roomLocallyInSync: roomController.isLocallyInSync,
                    roomDisplayPlaying: roomController.displayIsPlaying,
                    roomLeader: roomController.isRoomLeader,
                    pendingRoomTrackUrl: roomController.pendingRoomTrack?.url,
                    roomOwnerId: roomController.ownerId,
                    roomOwnerNickname: roomController.ownerNickname,
                    localTrackId: localPlayer.currentTrackId,
                    localTrackTitle: localPlayer.currentTitle,
                    localTrackArtist: localPlayer.currentArtist,
                    localArtworkPath: localPlayer.currentArtworkPath,
                    localDuration: localPlayer.duration,
                    localPlayWhenReady: localPlayer.playWhenReady,
                    playlistRevision: libraryController.playlistRevision,
                    currentTrackIndex: libraryController.currentTrackIndex,
                    currentTrackLiked: currentTrack?.isLiked,
                    currentTrackDownloaded: currentTrack?.isDownloaded,
                  );
                },
            builder:
                (
                  BuildContext context,
                  _FullPlayerVisualState visualState,
                  Widget? child,
                ) {
                  final RoomController roomController = context
                      .read<RoomController>();
                  final LocalPlayerController localPlayer = context
                      .read<LocalPlayerController>();
                  return _PlayerBody(
                    roomController: roomController,
                    localPlayer: localPlayer,
                    libraryController: context.read<LibraryController>(),
                    isRoomMode: visualState.isRoomMode,
                  );
                },
          ),
        ],
      ),
    );
  }
}

class _PlayerBody extends StatefulWidget {
  const _PlayerBody({
    required this.roomController,
    required this.localPlayer,
    required this.libraryController,
    required this.isRoomMode,
  });

  final RoomController roomController;
  final LocalPlayerController localPlayer;
  final LibraryController libraryController;
  final bool isRoomMode;

  @override
  State<_PlayerBody> createState() => _ReferencePlayerBodyState();
}

// Shared behavioral base. The glass layout below overrides only presentation
// while reusing the hardened upload workflow and room helpers.
class _PlayerBodyState extends State<_PlayerBody> {
  final TextEditingController _chatController = TextEditingController();
  bool _isSeeking = false;
  Duration _seekPosition = Duration.zero;
  bool _isNavigating = false;
  bool _isUploading = false;
  bool _isDownloadingCatalogTrack = false;

  // Swipe-down-to-collapse. The player keeps its BouncingScrollPhysics; this
  // only *observes* the overscroll stretch at the top and turns a deliberate
  // downward drag into a route pop. The bounce itself is untouched.
  double _collapseDragExtent = 0;

  bool _handleCollapseOverscroll(OverscrollNotification notification) {
    if (notification.overscroll < 0) {
      // Only reacts when the content is already at the very top and the user
      // keeps pulling down (negative overscroll = upward boundary stretch).
      _collapseDragExtent -= notification.overscroll;
      if (_collapseDragExtent > 90) {
        _collapseDragExtent = 0;
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      }
    }
    return false;
  }

  bool _onPlayerScrollNotification(ScrollNotification notification) {
    if (notification is OverscrollNotification) {
      return _handleCollapseOverscroll(notification);
    }
    if (notification is ScrollEndNotification) {
      _resetCollapseDrag();
    }
    return false;
  }

  void _resetCollapseDrag() {
    _collapseDragExtent = 0;
  }

  /// Header drag: pulling the whole header down collapses the player, like
  /// the arrow button. Buttons inside the header still win taps; only a
  /// deliberate vertical drag triggers this.
  void _onHeaderVerticalDrag(DragEndDetails details) {
    _resetCollapseDrag();
    if (details.primaryVelocity == null) return;
    if (details.primaryVelocity! > 420 &&
        mounted &&
        Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _togglePlayback() async {
    if (widget.isRoomMode) {
      widget.roomController.togglePlayback();
    } else {
      await AudioPlayerService.instance.toggleLocalPlayback();
    }
  }

  @override
  void dispose() {
    _chatController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Take one snapshot for the whole build. Room metadata may be cleared by a
    // WebSocket event while this widget is rebuilding, so reading the nullable
    // controller field once for the check and again with `!` is unsafe.
    final String? artworkPath = widget.isRoomMode
        ? widget.roomController.currentTrackArtworkPath
        : widget.localPlayer.currentArtworkPath;
    final String trackName = widget.isRoomMode
        ? (widget.roomController.currentTrackTitle ??
              (widget.roomController.currentTrackUrl != null
                  ? trackLabelFromUrl(widget.roomController.currentTrackUrl!)
                  : 'Ничего не играет'))
        : (widget.localPlayer.currentTitle ?? 'Ничего не играет');

    final String artistName = widget.isRoomMode
        ? (widget.roomController.currentTrackArtist ?? '')
        : (widget.localPlayer.currentArtist ?? '');

    final bool isPlaying = widget.isRoomMode
        ? widget.roomController.displayIsPlaying
        : widget.localPlayer.playWhenReady;

    return SafeArea(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints viewport) {
          final double horizontalPadding = viewport.maxWidth < 380 ? 16 : 24;
          final double artworkSize = (viewport.maxWidth - horizontalPadding * 2)
              .clamp(180.0, 330.0);
          return NotificationListener<ScrollNotification>(
            onNotification: _onPlayerScrollNotification,
            child: Column(
              children: <Widget>[
                Expanded(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    padding: EdgeInsets.all(horizontalPadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        // Обложка трека
                        Center(
                          child: Container(
                            width: artworkSize,
                            height: artworkSize,
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(
                                14,
                              ), // 🎯 RADIUS: Скругление обложки
                            ),
                            child: artworkPath != null
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(
                                      14,
                                    ), // 🎯 RADIUS: Скругление обложки
                                    child: ArtworkImage.square(
                                      path: artworkPath,
                                      dimension: artworkSize,
                                      fallback: _buildArtworkFallback(
                                        context,
                                        null,
                                        null,
                                      ),
                                    ),
                                  )
                                : _buildArtworkFallback(context, null, null),
                          ),
                        ),
                        SizedBox(height: viewport.maxHeight < 700 ? 24 : 40),
                        // Название трека
                        Text(
                          trackName,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w600),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (artistName.isNotEmpty) ...<Widget>[
                          const SizedBox(
                            height: 8,
                          ), // 🎯 SPACING: Отступ между названием и исполнителем
                          Text(
                            artistName,
                            style: Theme.of(context).textTheme.bodyLarge
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        const SizedBox(
                          height: 30,
                        ), // 🎯 SPACING: Отступ между исполнителем и прогресс-баром
                        // Прогресс бар
                        StreamBuilder<Duration>(
                          stream: AudioPlayerService.instance.uiPositionStream,
                          builder: (BuildContext context, AsyncSnapshot<Duration> snapshot) {
                            final Duration position = _isSeeking
                                ? _seekPosition
                                : (snapshot.data ?? Duration.zero);
                            final Duration? duration = widget.isRoomMode
                                ? widget.roomController.currentDuration
                                : widget.localPlayer.duration;
                            final bool canSeek =
                                !widget.isRoomMode ||
                                widget.roomController.isRoomLeader;

                            return Column(
                              children: <Widget>[
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight:
                                        3, // 🎯 SIZE: Высота трека прогресс-бара
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 5,
                                    ), // 🎯 SIZE: Радиус ползунка
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 8,
                                    ), // 🎯 SIZE: Радиус области нажатия
                                  ),
                                  child: Slider(
                                    value:
                                        duration != null &&
                                            duration.inMilliseconds > 0
                                        ? (position.inMilliseconds /
                                                  duration.inMilliseconds)
                                              .clamp(0.0, 1.0)
                                        : 0.0,
                                    onChanged: canSeek
                                        ? (double value) {
                                            if (duration != null) {
                                              setState(() {
                                                _isSeeking = true;
                                                _seekPosition = Duration(
                                                  milliseconds:
                                                      (value *
                                                              duration
                                                                  .inMilliseconds)
                                                          .round(),
                                                );
                                              });
                                            }
                                          }
                                        : null,
                                    onChangeEnd: canSeek
                                        ? (double value) async {
                                            if (duration != null) {
                                              final Duration
                                              newPosition = Duration(
                                                milliseconds:
                                                    (value *
                                                            duration
                                                                .inMilliseconds)
                                                        .round(),
                                              );
                                              if (widget.isRoomMode) {
                                                widget.roomController.seekRoom(
                                                  newPosition,
                                                );
                                              } else {
                                                await AudioPlayerService
                                                    .instance
                                                    .seek(newPosition);
                                              }
                                              setState(() {
                                                _isSeeking = false;
                                              });
                                            }
                                          }
                                        : null,
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ), // 🎯 PADDING: Отступы времени от краёв
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: <Widget>[
                                      Text(
                                        _formatDuration(position),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                      Text(
                                        _formatDuration(
                                          duration ?? Duration.zero,
                                        ),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(
                          height: 14,
                        ), // 🎯 SPACING: Отступ между прогресс-баром и кнопками
                        // Кнопки управления
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            // Previous
                            IconButton(
                              icon: const Icon(
                                Icons.skip_previous_rounded,
                                size: 52,
                              ), // 🎯 SIZE: Размер иконки prev
                              onPressed: widget.isRoomMode || _isNavigating
                                  ? null
                                  : () async {
                                      if (_isNavigating) return;
                                      setState(() => _isNavigating = true);
                                      try {
                                        await AudioPlayerService.instance
                                            .skipToPrevious();
                                      } finally {
                                        await Future<void>.delayed(
                                          const Duration(milliseconds: 500),
                                        );
                                        if (mounted) {
                                          setState(() => _isNavigating = false);
                                        }
                                      }
                                    },
                            ),
                            const SizedBox(
                              width: 14,
                            ), // 🎯 SPACING: Отступ между кнопками prev и play
                            // Play/Pause
                            IconButton(
                              icon: Icon(
                                isPlaying
                                    ? Icons.pause_circle_filled_rounded
                                    : Icons.play_circle_filled_rounded,
                                size: 72, // 🎯 SIZE: Размер иконки play/pause
                              ),
                              tooltip:
                                  widget.isRoomMode &&
                                      !widget.roomController.isRoomLeader
                                  ? 'Управляет лидер комнаты'
                                  : (isPlaying ? 'Пауза' : 'Воспроизвести'),
                              onPressed:
                                  widget.isRoomMode &&
                                      (!widget.roomController.isConnected ||
                                          !widget.roomController.isRoomLeader)
                                  ? null
                                  : _togglePlayback,
                            ),
                            const SizedBox(
                              width: 14,
                            ), // 🎯 SPACING: Отступ между кнопками play и next
                            // Next
                            IconButton(
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                size: 52,
                              ), // 🎯 SIZE: Размер иконки next
                              onPressed: widget.isRoomMode || _isNavigating
                                  ? null
                                  : () async {
                                      if (_isNavigating) return;
                                      setState(() => _isNavigating = true);
                                      try {
                                        await AudioPlayerService.instance
                                            .skipToNext();
                                      } finally {
                                        await Future<void>.delayed(
                                          const Duration(milliseconds: 500),
                                        );
                                        if (mounted) {
                                          setState(() => _isNavigating = false);
                                        }
                                      }
                                    },
                            ),
                          ],
                        ),
                        const SizedBox(
                          height: 32,
                        ), // 🎯 SPACING: Отступ между кнопками и дополнительным контентом
                        // Кнопка загрузки трека (только для комнат)
                        if (widget.isRoomMode) ...<Widget>[
                          ElevatedButton.icon(
                            onPressed:
                                widget.roomController.canControlRoom &&
                                    !_isUploading
                                ? widget.roomController.pendingRoomTrack != null
                                      ? _retryPendingRoomTrack
                                      : _pickAndUploadTrack
                                : null,
                            icon: _isUploading
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.upload_file_rounded,
                                    size: 20,
                                  ),
                            label: Text(
                              _isUploading
                                  ? 'Подготовка трека...'
                                  : widget.roomController.pendingRoomTrack !=
                                        null
                                  ? 'Повторить публикацию'
                                  : 'Загрузить трек',
                            ),
                          ),
                          const SizedBox(height: 8),
                          // Кнопка синхронизации
                          if ((!widget.roomController.isLocallyInSync ||
                                  widget.roomController.isPlaybackSuppressed) &&
                              widget.roomController.participants.length > 1)
                            ElevatedButton(
                              onPressed: () =>
                                  widget.roomController.resumeRoomPlayback(),
                              child: const Text('Вернуться к потоку'),
                            ),
                          const SizedBox(height: 12),
                          // Чат
                          Text(
                            'Чат',
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: (viewport.maxHeight * 0.28).clamp(
                              160.0,
                              280.0,
                            ),
                            child: ListView.builder(
                              physics: const BouncingScrollPhysics(),
                              itemCount: widget.roomController.messages.length,
                              itemBuilder: (BuildContext context, int index) {
                                final ChatMessage message =
                                    widget.roomController.messages[index];
                                final String authorLabel =
                                    message.userId.toLowerCase() == 'system'
                                    ? 'Сервер'
                                    : message.nickname ??
                                          formatUsername(
                                            message.username ?? message.userId,
                                          );

                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 4,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        authorLabel,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelMedium
                                            ?.copyWith(
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.primary,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        message.text,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodyMedium,
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                // Поле ввода сообщения (только для комнат)
                if (widget.isRoomMode)
                  Container(
                    padding: EdgeInsets.only(
                      left: 16,
                      right: 16,
                      top: 8,
                      bottom: 8 + MediaQuery.of(context).viewInsets.bottom,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      border: Border(
                        top: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant,
                          width: 1,
                        ),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _chatController,
                            maxLength: 1000,
                            maxLines: 3,
                            minLines: 1,
                            decoration: const InputDecoration(
                              hintText: 'Написать сообщение...',
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              counterText: '',
                            ),
                            onSubmitted: (String text) => _sendMessage(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.send_rounded),
                          onPressed: _sendMessage,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildArtworkFallback(
    BuildContext context,
    Object? error,
    StackTrace? stackTrace,
  ) {
    return Center(
      child: SvgPicture.asset(
        'assets/icon/Note.svg',
        width: 80,
        height: 80,
        colorFilter: ColorFilter.mode(
          Theme.of(context).colorScheme.onSurfaceVariant,
          BlendMode.srcIn,
        ),
      ),
    );
  }

  void _sendMessage() {
    final String text = _chatController.text.trim();
    if (text.isEmpty) return;

    final bool sent = widget.roomController.sendMessage(text);
    if (sent) {
      _chatController.clear();
      return;
    }
    if (!mounted) return;
    showResonanseToast(
      context,
      'Нет подключения к комнате. Черновик сохранён.',
    );
  }

  Future<void> _pickAndUploadTrack() async {
    if (_isUploading) return;
    if (!widget.roomController.canControlRoom) {
      _showUploadUnavailable();
      return;
    }
    setState(() => _isUploading = true);
    PickedAudioFile? pickedFile;
    try {
      pickedFile = await AudioFilePicker.pick();
      if (pickedFile == null) {
        debugPrint('[Upload] No file selected');
        return;
      }

      const int maxUploadBytes = 50 * 1024 * 1024;
      if (pickedFile.size <= 0) {
        throw const FileSystemException('Выбранный файл пуст');
      }
      if (pickedFile.size > maxUploadBytes) {
        throw const FileSystemException('Максимальный размер трека — 50 МиБ');
      }

      final File uploadFile = File(pickedFile.path);
      if (!await uploadFile.exists()) {
        throw const FileSystemException('Выбранный файл недоступен');
      }
      final AudioUploadFormat? uploadFormat = await AudioUploadFormat.detect(
        uploadFile,
      );
      if (uploadFormat == null) {
        throw const FormatException('Поддерживаются MP3, WAV, OGG, M4A и FLAC');
      }
      final String uploadFilename = uploadFormat.normalizeFilename(
        pickedFile.name,
      );

      final String fileNameWithoutExtension = uploadFilename.replaceAll(
        RegExp(r'\.[^.]+$'),
        '',
      );
      String trackTitle = fileNameWithoutExtension;
      String trackArtist = 'Неизвестный исполнитель';
      String? artworkPath;
      List<int>? artworkBytes;

      try {
        final AudioMetadata metadata = await AudioMetadataService.readFile(
          pickedFile.path,
        ).timeout(const Duration(seconds: 8));
        trackTitle = metadata.title?.isNotEmpty == true
            ? metadata.title!
            : fileNameWithoutExtension;
        trackArtist = metadata.artist?.isNotEmpty == true
            ? metadata.artist!
            : 'Неизвестный исполнитель';

        final List<int>? picture = metadata.picture;
        if (picture != null && picture.isNotEmpty) {
          artworkBytes = picture;
        }
      } catch (error, stackTrace) {
        await ErrorLogService.record(
          'FullPlayerScreen.uploadMetadata',
          error,
          stackTrace,
        );
        final List<String> parts = fileNameWithoutExtension.split(' - ');
        if (parts.length > 1) {
          trackArtist = parts.first.trim();
          trackTitle = parts.sublist(1).join(' - ').trim();
        }
      }

      final String trackUrl = await RoomTrackUploadService.upload(
        roomController: widget.roomController,
        filePath: pickedFile.path,
        originalFilename: uploadFilename,
        format: uploadFormat,
      );

      if (artworkBytes != null) {
        try {
          artworkPath = await ArtworkCacheManager.instance.storeRoomArtwork(
            artworkBytes,
          );
        } catch (error, stackTrace) {
          await ErrorLogService.record(
            'FullPlayerScreen.cacheRoomArtwork',
            error,
            stackTrace,
          );
        }
      }
      final bool published = widget.roomController.publishRoomTrack(
        trackUrl: trackUrl,
        title: trackTitle,
        artist: trackArtist,
        artworkPath: artworkPath,
      );
      if (!published && mounted) _showPendingUpload();
    } catch (error, stackTrace) {
      debugPrint('[Upload] Error: $error');
      await ErrorLogService.record(
        'FullPlayerScreen.pickAndUploadTrack',
        error,
        stackTrace,
      );
      if (mounted) {
        final String message = error is PlatformException
            ? (error.code == 'file_too_large'
                  ? 'Максимальный размер трека — 50 МиБ'
                  : error.message ?? 'Не удалось открыть аудиофайл')
            : error
                  .toString()
                  .replaceFirst('Exception: ', '')
                  .replaceFirst('Bad state: ', '');
        showResonanseToast(context, 'Ошибка загрузки: $message');
      }
    } finally {
      if (pickedFile?.isTemporary == true) {
        try {
          final File temporaryFile = File(pickedFile!.path);
          if (await temporaryFile.exists()) await temporaryFile.delete();
        } catch (error, stackTrace) {
          await ErrorLogService.record(
            'FullPlayerScreen.deleteUploadCache',
            error,
            stackTrace,
          );
        }
      }
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _downloadCurrentCatalogTrack() async {
    if (_isDownloadingCatalogTrack || widget.isRoomMode) return;
    Track? current = widget.libraryController.trackById(
      widget.localPlayer.currentTrackId,
    );
    final String catalogId = current?.catalogId?.trim() ?? '';
    final String accountId = widget.libraryController.accountId?.trim() ?? '';
    if (current == null || catalogId.isEmpty || accountId.isEmpty) return;

    if (current.isDownloaded && current.filePath.trim().isNotEmpty) {
      if (await File(current.filePath).exists()) {
        return;
      }
      await widget.libraryController.clearMissingDownloadedCatalogTrack(
        current.id,
      );
      current = widget.libraryController.trackById(current.id) ?? current;
    }

    setState(() => _isDownloadingCatalogTrack = true);
    try {
      final CatalogTrack catalogTrack = CatalogTrack(
        id: catalogId,
        provider: 'soundcloud',
        title: current.title,
        artist: current.artist,
        storageState: current.isStoredOnServer ? 'stored' : 'remote',
        sourceUrl: current.sourceUrl,
        artworkUrl: current.artworkUrl,
        duration: current.duration,
      );
      final Future<String?> artworkFuture = current.artworkPath == null
          ? CatalogService.cacheArtwork(catalogTrack)
          : Future<String?>.value(current.artworkPath);
      final String filePath = await CatalogService.downloadToCache(
        track: catalogTrack,
        accountId: accountId,
      );
      final String? artworkPath = await artworkFuture;
      await widget.libraryController.rememberDownloadedCatalogTrack(
        catalogTrack,
        filePath: filePath,
        artworkPath: artworkPath,
      );
      // No success snackbar: the download icon already shows the saved state.
    } catch (error, stackTrace) {
      await ErrorLogService.record(
        'FullPlayerScreen.downloadCatalogTrack',
        error,
        stackTrace,
      );
      if (!mounted) return;
      final String message = error
          .toString()
          .replaceFirst('Exception: ', '')
          .replaceFirst('Bad state: ', '');
      showResonanseToast(context, message);
    } finally {
      if (mounted) setState(() => _isDownloadingCatalogTrack = false);
    }
  }

  void _retryPendingRoomTrack() {
    final bool published = widget.roomController.retryPendingRoomTrack();
    if (!mounted) return;
    showResonanseToast(
      context,
      published
          ? 'Трек опубликован в комнате.'
          : 'Нет подключения или вы больше не лидер. Трек сохранён для повтора.',
    );
  }

  void _showUploadUnavailable() {
    if (!mounted) return;
    showResonanseToast(
      context,
      'Загрузка доступна только лидеру при активном подключении к комнате.',
    );
  }

  void _showPendingUpload() {
    showResonanseToast(
      context,
      'Трек загружен, но связь потеряна. Он сохранён для публикации после подключения.',
      actionLabel: 'Повторить',
      onAction: _retryPendingRoomTrack,
    );
  }

  String _formatDuration(Duration duration) {
    final int minutes = duration.inMinutes;
    final int seconds = duration.inSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
}

enum _RoomPrimaryControl { pause, play, sync }

class _ReferencePlayerBodyState extends _PlayerBodyState {
  Timer? _syncRevealTimer;
  bool _roomPauseGraceActive = false;
  String? _seekTrackKey;
  late String _lastTrackKey;

  static const Duration _syncRevealDelay = Duration(seconds: 3);

  @override
  void initState() {
    super.initState();
    _lastTrackKey = _currentTrackKey;
  }

  @override
  void didUpdateWidget(_PlayerBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String newTrackKey = _trackKey(widget);
    if (_lastTrackKey != newTrackKey) {
      _isSeeking = false;
      _seekPosition = Duration.zero;
      _seekTrackKey = null;
      _lastTrackKey = newTrackKey;
    }
    if (widget.isRoomMode &&
        !widget.roomController.isPlaybackSuppressed &&
        widget.roomController.isLocallyInSync) {
      _syncRevealTimer?.cancel();
      _roomPauseGraceActive = false;
    }
  }

  @override
  void dispose() {
    _syncRevealTimer?.cancel();
    super.dispose();
  }

  String _trackKey(_PlayerBody source) => source.isRoomMode
      ? source.roomController.currentTrackUrl ?? 'room:none'
      : source.localPlayer.currentTrackId ?? 'local:none';

  String get _currentTrackKey => _trackKey(widget);

  String? get _artworkPath => widget.isRoomMode
      ? widget.roomController.currentTrackArtworkPath
      : widget.localPlayer.currentArtworkPath;

  String get _trackName => widget.isRoomMode
      ? (widget.roomController.currentTrackTitle ??
            (widget.roomController.currentTrackUrl != null
                ? trackLabelFromUrl(widget.roomController.currentTrackUrl!)
                : 'Ничего не играет'))
      : (widget.localPlayer.currentTitle ?? 'Ничего не играет');

  String get _artistName => widget.isRoomMode
      ? (widget.roomController.currentTrackArtist ?? '')
      : (widget.localPlayer.currentArtist ?? '');

  Track? get _currentLibraryTrack => widget.isRoomMode
      ? null
      : widget.libraryController.trackById(widget.localPlayer.currentTrackId);

  Future<void> _leaveRoom() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Выйти из комнаты?'),
        content: const Text(
          'Синхронное воспроизведение будет остановлено на этом устройстве.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Выйти'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.roomController.leaveRoom();
    if (mounted) Navigator.of(context).pop();
  }

  void _showRoomOptions() {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) => BlurredContainer(
        sigma: 8,
        opacity: performanceEffectsDisabled(sheetContext) ? 0.88 : 0.48,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white30,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Комната',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.upload_file_rounded),
                title: Text(
                  widget.roomController.pendingRoomTrack == null
                      ? 'Загрузить трек'
                      : 'Повторить публикацию',
                ),
                subtitle: Text(
                  !widget.roomController.isConnected
                      ? 'Нет подключения к комнате'
                      : !widget.roomController.isRoomLeader
                      ? 'Доступно лидеру комнаты'
                      : widget.roomController.pendingRoomTrack != null
                      ? 'Опубликовать уже загруженный трек без повторной загрузки'
                      : 'Добавить новый трек в поток',
                ),
                enabled: widget.roomController.canControlRoom && !_isUploading,
                onTap: widget.roomController.canControlRoom && !_isUploading
                    ? () {
                        Navigator.of(sheetContext).pop();
                        if (widget.roomController.pendingRoomTrack != null) {
                          _retryPendingRoomTrack();
                        } else {
                          unawaited(_pickAndUploadTrack());
                        }
                      }
                    : null,
              ),
              ListTile(
                leading: const Icon(Icons.sync_rounded),
                title: const Text('Синхронизироваться'),
                subtitle: const Text('Вернуться к текущей позиции комнаты'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  widget.roomController.resumeRoomPlayback();
                },
              ),
              ListTile(
                leading: const Icon(Icons.logout_rounded),
                title: const Text('Выйти из комнаты'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_leaveRoom());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  _RoomPrimaryControl get _roomPrimaryControl {
    final RoomController room = widget.roomController;
    if (room.isPlaybackSuppressed || !room.isLocallyInSync) {
      return _roomPauseGraceActive
          ? _RoomPrimaryControl.play
          : _RoomPrimaryControl.sync;
    }
    return room.displayIsPlaying
        ? _RoomPrimaryControl.pause
        : _RoomPrimaryControl.play;
  }

  Future<void> _onPrimaryControl() async {
    if (!widget.isRoomMode) {
      await AudioPlayerService.instance.toggleLocalPlayback();
      return;
    }

    // The leader controls the canonical room state. Local suppression is only
    // a listener feature; using it for the leader left every other device
    // playing while the leader UI showed a pause.
    if (widget.roomController.isRoomLeader) {
      _syncRevealTimer?.cancel();
      if (mounted) setState(() => _roomPauseGraceActive = false);
      widget.roomController.togglePlayback();
      return;
    }

    switch (_roomPrimaryControl) {
      case _RoomPrimaryControl.pause:
        await widget.roomController.pauseRoomPlaybackLocally();
        if (!mounted) return;
        setState(() => _roomPauseGraceActive = true);
        _syncRevealTimer?.cancel();
        _syncRevealTimer = Timer(_syncRevealDelay, () {
          if (!mounted || !widget.roomController.isPlaybackSuppressed) return;
          setState(() => _roomPauseGraceActive = false);
        });
        break;
      case _RoomPrimaryControl.play:
      case _RoomPrimaryControl.sync:
        _syncRevealTimer?.cancel();
        setState(() => _roomPauseGraceActive = false);
        widget.roomController.resumeRoomPlayback();
        break;
    }
  }

  Future<void> _navigateLocal({required bool next}) async {
    if (_isNavigating || widget.isRoomMode) return;
    setState(() => _isNavigating = true);
    try {
      if (next) {
        await AudioPlayerService.instance.skipToNext();
      } else {
        await AudioPlayerService.instance.skipToPrevious();
      }
    } finally {
      if (mounted) setState(() => _isNavigating = false);
    }
  }

  Future<void> _playQueueTrack(Track track) async {
    if (widget.isRoomMode || track.id == widget.localPlayer.currentTrackId) {
      return;
    }
    widget.libraryController.setCurrentPlaylist(
      widget.libraryController.currentPlaylist,
      track.id,
    );
    if (track.catalogId != null) {
      await AudioPlayerService.instance.playRememberedTrack(track);
    } else {
      await AudioPlayerService.instance.playLocalTrack(
        trackId: track.id,
        filePath: track.filePath,
        title: track.title,
        artist: track.artist,
        album: track.album,
        artworkPath: track.artworkPath,
      );
    }
    await widget.libraryController.markAsPlayed(track.id);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.roomController.isConnecting) {
      return const SafeArea(child: Center(child: CircularProgressIndicator()));
    }

    return SafeArea(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints viewport) {
          final bool compact = viewport.maxWidth < 380;
          final double horizontalPadding = compact ? 14 : 20;
          return NotificationListener<ScrollNotification>(
            onNotification: _onPlayerScrollNotification,
            // All glass panels below live in one non-overlapping column, so the
            // engine blurs the shared backdrop once for the whole group instead
            // of once per panel. The full-screen scrim behind this subtree is
            // deliberately outside the group: it sits under everything and must
            // keep its own (stronger) blur.
            child: BackdropGroup(
              child: CustomScrollView(
                key: const ValueKey<String>('full-player-scroll'),
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: <Widget>[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      10,
                      horizontalPadding,
                      28 + MediaQuery.of(context).viewInsets.bottom,
                    ),
                    sliver: SliverList.list(
                      children: <Widget>[
                        _buildHeader(compact),
                        const SizedBox(height: 10),
                        _buildNowPlayingCard(viewport, compact),
                        const SizedBox(height: 18),
                        _buildQueueSection(compact),
                        if (widget.isRoomMode) ...<Widget>[
                          const SizedBox(height: 18),
                          // Participants and chat are the only parts of the
                          // player that react to room roster/message traffic.
                          // Scoping them to their own revisions keeps a chat
                          // message from rebuilding the artwork and every blur
                          // panel above.
                          Selector<RoomController, int>(
                            selector:
                                (
                                  BuildContext context,
                                  RoomController controller,
                                ) => controller.participantsRevision,
                            builder:
                                (
                                  BuildContext context,
                                  int revision,
                                  Widget? child,
                                ) => _buildParticipantsSection(),
                          ),
                          const SizedBox(height: 18),
                          Selector<RoomController, (int, int)>(
                            selector:
                                (
                                  BuildContext context,
                                  RoomController controller,
                                ) => (
                                  controller.messagesRevision,
                                  controller.participantsRevision,
                                ),
                            builder:
                                (
                                  BuildContext context,
                                  (int, int) revisions,
                                  Widget? child,
                                ) => _buildChatSection(),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader(bool compact) {
    final String? owner = widget.roomController.ownerNickname;
    return GestureDetector(
      // Swipe the header down to collapse the player — same as the arrow.
      // The header is not a scrollable, so this never fights the bounce.
      onVerticalDragEnd: _onHeaderVerticalDrag,
      behavior: HitTestBehavior.opaque,
      child: _GlassSurface(
        radius: 30,
        opacity: 0.13,
        blur: 7,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 62),
          child: Row(
            children: <Widget>[
              _GlassIconButton(
                tooltip: 'Свернуть',
                icon: Icons.keyboard_arrow_down_rounded,
                iconSize: 38,
                onPressed: () => Navigator.of(context).pop(),
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      widget.isRoomMode ? 'Комната' : 'Локальный плеер',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.1,
                      ),
                    ),
                    if (widget.isRoomMode && owner != null && owner.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          owner.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: Colors.white70,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 3,
                              ),
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.isRoomMode)
                _GlassIconButton(
                  tooltip: 'Настройки комнаты',
                  icon: Icons.settings_rounded,
                  onPressed: _showRoomOptions,
                )
              else
                const SizedBox(width: 48),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNowPlayingCard(BoxConstraints viewport, bool compact) {
    final double artworkSize = (viewport.maxWidth - (compact ? 58 : 76)).clamp(
      220.0,
      340.0,
    );
    return _GlassSurface(
      radius: 36,
      opacity: 0.18,
      blur: 9,
      padding: EdgeInsets.fromLTRB(
        compact ? 14 : 20,
        compact ? 18 : 24,
        compact ? 14 : 20,
        compact ? 22 : 28,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Center(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 520),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: SizedBox.square(
                key: ValueKey<String>(_currentTrackKey),
                dimension: artworkSize,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(28),
                  child: _artworkPath == null
                      ? _ArtworkFallback(size: artworkSize * 0.26)
                      : ArtworkImage.square(
                          path: _artworkPath!,
                          dimension: artworkSize,
                          fallback: _ArtworkFallback(size: artworkSize * 0.26),
                          maxDecodePixels:
                              ArtworkImage.fullPlayerMaxDecodePixels,
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Text(
                  _trackName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _artistName.isEmpty ? 'Неизвестный исполнитель' : _artistName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Colors.white70,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          _buildProgress(),
          const SizedBox(height: 8),
          _buildPrimaryControls(),
          const SizedBox(height: 12),
          _buildSecondaryControls(),
        ],
      ),
    );
  }

  Widget _buildProgress() {
    final Duration? initialDuration = widget.isRoomMode
        ? widget.roomController.currentDuration
        : widget.localPlayer.duration;
    // The progress row rebuilds on every position event, several times a second,
    // while sitting on a full-screen blurred surface. Its own layer keeps that
    // repaint off the artwork and controls around it.
    return RepaintBoundary(
      child: StreamBuilder<Duration?>(
        key: ValueKey<String>('duration:$_currentTrackKey'),
        stream: AudioPlayerService.instance.player.durationStream,
        initialData: initialDuration,
        builder: (BuildContext context, AsyncSnapshot<Duration?> snapshot) {
          final Duration duration =
              snapshot.data ?? initialDuration ?? Duration.zero;
          return _buildProgressWithDuration(duration);
        },
      ),
    );
  }

  /// Label style of the position/duration row; shared by both texts.
  static const TextStyle _progressLabelStyle = TextStyle(
    color: Colors.white60,
    fontSize: 12,
  );

  Widget _buildProgressWithDuration(Duration duration) {
    // Resolved once per progress widget rather than on every position event:
    // SliderTheme.of(context).copyWith allocated a fresh SliderThemeData per
    // tick for values that never change while the player is open.
    final SliderThemeData sliderTheme = SliderTheme.of(context).copyWith(
      trackHeight: 3,
      activeTrackColor: Colors.white,
      inactiveTrackColor: Colors.white30,
      thumbColor: Colors.white,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
    );
    return StreamBuilder<Duration>(
      key: ValueKey<String>('progress:$_currentTrackKey'),
      // Throttled to ~5 Hz (AudioPlayerService.uiPositionPeriod).
      stream: AudioPlayerService.instance.uiPositionStream,
      initialData: widget.isRoomMode
          ? widget.roomController.currentPosition
          : widget.localPlayer.position,
      builder: (BuildContext context, AsyncSnapshot<Duration> snapshot) {
        final Duration rawPosition =
            _isSeeking && _seekTrackKey == _currentTrackKey
            ? _seekPosition
            : snapshot.data ?? Duration.zero;
        final int durationMs = duration.inMilliseconds;
        final int positionMs = durationMs <= 0
            ? 0
            : rawPosition.inMilliseconds.clamp(0, durationMs);
        final double progress = durationMs <= 0
            ? 0
            : (positionMs / durationMs).clamp(0.0, 1.0);
        final bool canSeek =
            !widget.isRoomMode ||
            (widget.roomController.isConnected &&
                widget.roomController.isRoomLeader);
        return Column(
          children: <Widget>[
            SliderTheme(
              data: sliderTheme,
              child: Slider(
                value: progress,
                onChanged: canSeek && durationMs > 0
                    ? (double value) {
                        setState(() {
                          _isSeeking = true;
                          _seekTrackKey = _currentTrackKey;
                          _seekPosition = Duration(
                            milliseconds: (durationMs * value).round(),
                          );
                        });
                      }
                    : null,
                onChangeEnd: canSeek && durationMs > 0
                    ? (double value) async {
                        final Duration target = Duration(
                          milliseconds: (durationMs * value).round(),
                        );
                        if (widget.isRoomMode) {
                          widget.roomController.seekRoom(target);
                        } else {
                          await AudioPlayerService.instance.seek(target);
                        }
                        if (mounted) setState(() => _isSeeking = false);
                      }
                    : null,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Text(
                    _formatDuration(Duration(milliseconds: positionMs)),
                    maxLines: 1,
                    textScaler: MediaQuery.textScalerOf(
                      context,
                    ).clamp(maxScaleFactor: 1.5),
                    style: _progressLabelStyle,
                  ),
                  Text(
                    _formatDuration(duration),
                    maxLines: 1,
                    textScaler: MediaQuery.textScalerOf(
                      context,
                    ).clamp(maxScaleFactor: 1.5),
                    style: _progressLabelStyle,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPrimaryControls() {
    final bool localPlaying = widget.localPlayer.playWhenReady;
    final _RoomPrimaryControl? roomControl = widget.isRoomMode
        ? _roomPrimaryControl
        : null;
    final bool isRoomLeader =
        widget.isRoomMode && widget.roomController.isRoomLeader;
    final String primaryLabel = switch (roomControl) {
      _RoomPrimaryControl.pause when isRoomLeader => 'Пауза в комнате',
      _RoomPrimaryControl.play when isRoomLeader => 'Воспроизвести в комнате',
      _RoomPrimaryControl.pause => 'Приостановить локально',
      _RoomPrimaryControl.play => 'Вернуться к потоку',
      _RoomPrimaryControl.sync => 'Синхронизироваться',
      null => localPlaying ? 'Пауза' : 'Воспроизвести',
    };
    final IconData primaryIcon = switch (roomControl) {
      _RoomPrimaryControl.pause => Icons.pause_rounded,
      _RoomPrimaryControl.play => Icons.play_arrow_rounded,
      _RoomPrimaryControl.sync => Icons.sync_rounded,
      null => localPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
    };
    final Widget primaryButton = roomControl == _RoomPrimaryControl.sync
        ? _SyncRButton(
            key: const ValueKey<String>('room-sync-r'),
            tooltip: primaryLabel,
            onPressed: _onPrimaryControl,
          )
        : _ControlButton(
            key: ValueKey<IconData>(primaryIcon),
            icon: primaryIcon,
            iconSize: 58,
            tooltip: primaryLabel,
            onPressed: _onPrimaryControl,
          );

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        _ControlButton(
          icon: Icons.skip_previous_rounded,
          iconSize: 48,
          tooltip: 'Предыдущий трек',
          onPressed: widget.isRoomMode || _isNavigating
              ? null
              : () => _navigateLocal(next: false),
        ),
        Semantics(
          button: true,
          label: primaryLabel,
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 360),
            transitionBuilder: (Widget child, Animation<double> animation) =>
                FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(scale: animation, child: child),
                ),
            child: primaryButton,
          ),
        ),
        _ControlButton(
          icon: Icons.skip_next_rounded,
          iconSize: 48,
          tooltip: 'Следующий трек',
          onPressed: widget.isRoomMode || _isNavigating
              ? null
              : () => _navigateLocal(next: true),
        ),
      ],
    );
  }

  Widget _buildSecondaryControls() {
    final Track? current = _currentLibraryTrack;
    final bool canDownloadCatalog =
        !widget.isRoomMode &&
        current?.catalogId?.trim().isNotEmpty == true &&
        !current!.isDownloaded;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: <Widget>[
        _ControlButton(
          icon: Icons.shuffle_rounded,
          tooltip: 'Перемешивание появится позже',
          onPressed: null,
          small: true,
        ),
        _ControlButton(
          icon: widget.isRoomMode
              ? Icons.file_upload_outlined
              : (canDownloadCatalog
                    ? Icons.download_for_offline_rounded
                    : Icons.download_done_rounded),
          tooltip: widget.isRoomMode
              ? 'Загрузить трек'
              : canDownloadCatalog
              ? 'Сохранить для офлайн-прослушивания'
              : 'Трек уже доступен офлайн',
          onPressed: widget.isRoomMode
              ? widget.roomController.isRoomLeader && !_isUploading
                    ? _pickAndUploadTrack
                    : null
              : canDownloadCatalog && !_isDownloadingCatalogTrack
              ? _downloadCurrentCatalogTrack
              : null,
          small: true,
        ),
        _ControlButton(
          icon: widget.isRoomMode || current?.isLiked != true
              ? Icons.favorite_border_rounded
              : Icons.favorite_rounded,
          tooltip: 'Избранное',
          onPressed: widget.isRoomMode || current == null
              ? null
              : () => widget.libraryController.toggleLike(current.id),
          small: true,
        ),
        _ControlButton(
          icon: Icons.repeat_rounded,
          tooltip: 'Повтор появится позже',
          onPressed: null,
          small: true,
        ),
      ],
    );
  }

  Widget _buildQueueSection(bool compact) {
    final List<Track> playlist = widget.libraryController.currentPlaylist;
    return _GlassSurface(
      radius: 28,
      opacity: 0.13,
      blur: 5,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _SectionPill(
            title: 'Текущий плейлист',
            subtitle: widget.isRoomMode
                ? 'Текущий поток комнаты'
                : '${playlist.length} треков',
          ),
          const SizedBox(height: 10),
          if (widget.isRoomMode)
            _QueueRow(
              index: 1,
              title: _trackName,
              artist: _artistName,
              artworkPath: _artworkPath,
              selected: true,
            )
          else if (playlist.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Text(
                'Запусти трек из библиотеки — здесь появится очередь.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60),
              ),
            )
          else
            SizedBox(
              height: (playlist.length * 62.0).clamp(62.0, 320.0),
              child: ListView.builder(
                primary: false,
                padding: EdgeInsets.zero,
                physics: playlist.length <= 5
                    ? const NeverScrollableScrollPhysics()
                    : const BouncingScrollPhysics(),
                // The enclosing SizedBox already sizes the viewport at 62px per
                // row, so the extent is known. Declaring it lets the sliver skip
                // per-child layout probing while scrolling a long queue.
                itemExtent: 62,
                itemCount: playlist.length,
                itemBuilder: (BuildContext context, int index) {
                  final Track track = playlist[index];
                  return _QueueRow(
                    index: index + 1,
                    title: track.title,
                    artist: track.artist,
                    artworkPath: track.artworkPath,
                    selected: track.id == widget.localPlayer.currentTrackId,
                    onTap: () => _playQueueTrack(track),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _confirmLeadershipTransfer(RoomParticipant participant) async {
    final RoomController room = widget.roomController;
    if (!room.isConnected ||
        !room.isRoomLeader ||
        participant.userId == room.leaderId) {
      return;
    }
    final bool confirmed =
        await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: const Text('Передать лидерство?'),
            content: Text(
              '${participant.displayName} сможет управлять треками, паузой и перемоткой.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Передать'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    room.transferLeadership(participant.userId);
  }

  Future<void> _reportParticipant(
    RoomParticipant participant, {
    ChatMessage? message,
  }) async {
    const Map<String, String> categories = <String, String>{
      'spam': 'Спам',
      'harassment': 'Оскорбления или травля',
      'hate': 'Разжигание ненависти',
      'sexual_content': 'Сексуальный контент',
      'violence': 'Угрозы или насилие',
      'illegal_content': 'Незаконный контент',
      'copyright': 'Нарушение авторских прав',
      'other': 'Другое нарушение',
    };
    final String? category = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => SimpleDialog(
        title: const Text('Причина жалобы'),
        children: categories.entries
            .map(
              (MapEntry<String, String> entry) => SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(entry.key),
                child: Text(entry.value),
              ),
            )
            .toList(),
      ),
    );
    if (category == null || !mounted) return;
    final bool reported = await widget.roomController.reportParticipant(
      participant.userId,
      category: category,
      message: message,
    );
    if (!mounted) return;
    showResonanseToast(
      context,
      reported
          ? 'Жалоба отправлена на проверку'
          : widget.roomController.lastError ?? 'Не удалось отправить жалобу',
    );
  }

  Future<void> _blockParticipant(RoomParticipant participant) async {
    final bool confirmed =
        await showDialog<bool>(
          context: context,
          builder: (BuildContext dialogContext) => AlertDialog(
            title: Text('Заблокировать ${participant.displayName}?'),
            content: const Text(
              'Его сообщения исчезнут у вас, включая историю чата. '
              'Синхронизация музыки и состав комнаты не изменятся.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Заблокировать'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    final bool blocked = await widget.roomController.blockParticipant(
      participant.userId,
    );
    if (!mounted) return;
    // The block confirmation already explained the consequence; an "Отменить"
    // action would need a persistent bar, so a plain toast suffices here.
    showResonanseToast(
      context,
      blocked
          ? '${participant.displayName} заблокирован'
          : widget.roomController.lastError ??
                'Не удалось заблокировать пользователя',
    );
  }

  Future<void> _showParticipantSafetyActions(
    RoomParticipant participant, {
    ChatMessage? message,
  }) async {
    if (participant.userId == widget.roomController.currentUserId) return;
    final String? action = await showModalBottomSheet<String>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: Wrap(
          children: <Widget>[
            ListTile(
              leading: const Icon(Icons.flag_outlined),
              title: const Text('Пожаловаться'),
              subtitle: Text(participant.displayName),
              onTap: () => Navigator.of(sheetContext).pop('report'),
            ),
            ListTile(
              leading: const Icon(Icons.block_rounded),
              title: const Text('Заблокировать'),
              subtitle: const Text('Скрыть сообщения этого пользователя'),
              onTap: () => Navigator.of(sheetContext).pop('block'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'report') {
      await _reportParticipant(participant, message: message);
    } else if (action == 'block') {
      await _blockParticipant(participant);
    }
  }

  Widget _buildParticipantCard(RoomParticipant participant) {
    final RoomController room = widget.roomController;
    final bool isLeader = participant.userId == room.leaderId;
    final bool isOwner = participant.userId == room.ownerId;
    final bool isSelf = participant.userId == room.currentUserId;
    final bool canTransfer = room.isConnected && room.isRoomLeader && !isLeader;
    final Widget card = SizedBox(
      width: 68,
      child: Column(
        children: <Widget>[
          Container(
            width: 50,
            height: 50,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withValues(alpha: 0.13),
              border: Border.all(
                color: isLeader
                    ? Colors.amberAccent
                    : isOwner
                    ? Colors.white70
                    : Colors.white24,
                width: isLeader ? 2 : 1,
              ),
            ),
            child: Text(
              participant.initials,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            participant.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
          if (isLeader)
            const Text(
              'Лидер',
              style: TextStyle(color: Colors.amberAccent, fontSize: 9),
            ),
        ],
      ),
    );
    return Tooltip(
      message: canTransfer
          ? 'Передать лидерство: ${participant.displayName}'
          : isLeader
          ? 'Лидер комнаты'
          : isOwner
          ? 'Создатель комнаты'
          : participant.displayName,
      child: Semantics(
        button: canTransfer || !isSelf,
        onTapHint: canTransfer ? 'Передать лидерство' : null,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: canTransfer
              ? () => _confirmLeadershipTransfer(participant)
              : null,
          onLongPress: isSelf
              ? null
              : () => _showParticipantSafetyActions(participant),
          child: card,
        ),
      ),
    );
  }

  Widget _buildParticipantsSection() {
    final List<RoomParticipant> profiles =
        widget.roomController.participantProfiles;
    return _GlassSurface(
      radius: 28,
      opacity: 0.13,
      blur: 5,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _SectionPill(
            title: 'Участники',
            subtitle: '${profiles.length} в комнате',
          ),
          const SizedBox(height: 14),
          if (profiles.isEmpty)
            const Text(
              'Участники загружаются…',
              style: TextStyle(color: Colors.white60),
              textAlign: TextAlign.center,
            )
          else
            Wrap(
              spacing: 12,
              runSpacing: 14,
              children: profiles.map(_buildParticipantCard).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildChatSection() {
    final List<ChatMessage> messages = widget.roomController.messages;
    final Map<String, RoomParticipant> participantsById =
        <String, RoomParticipant>{
          for (final RoomParticipant participant
              in widget.roomController.participantProfiles)
            participant.userId: participant,
        };
    return _GlassSurface(
      radius: 28,
      opacity: 0.13,
      blur: 5,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _SectionPill(title: 'Чат', subtitle: '${messages.length} сообщений'),
          const SizedBox(height: 12),
          if (messages.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text(
                'Здесь пока тихо.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60),
              ),
            )
          else
            ...messages.takeLast(12).map((ChatMessage message) {
              final String author = message.userId.toLowerCase() == 'system'
                  ? 'Сервер'
                  : message.nickname ??
                        formatUsername(message.username ?? message.userId);
              final RoomParticipant? participant =
                  participantsById[message.userId];
              final bool canModerate =
                  participant != null &&
                  participant.userId != widget.roomController.currentUserId &&
                  message.userId.toLowerCase() != 'system';
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onLongPress: canModerate
                    ? () => _showParticipantSafetyActions(
                        participant,
                        message: message,
                      )
                    : null,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        author,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        message.text,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _chatController,
                  maxLength: 1000,
                  minLines: 1,
                  maxLines: 4,
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: 'Написать сообщение…',
                    filled: true,
                    fillColor: Colors.black.withValues(alpha: 0.13),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => _sendMessage(),
                ),
              ),
              const SizedBox(width: 8),
              _GlassIconButton(
                tooltip: 'Отправить',
                icon: Icons.arrow_upward_rounded,
                onPressed: _sendMessage,
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  void _sendMessage() {
    final String text = _chatController.text.trim();
    if (text.isEmpty) return;
    final bool sent = widget.roomController.sendMessage(text);
    if (sent) {
      _chatController.clear();
      return;
    }
    if (!mounted) return;
    showResonanseToast(
      context,
      'Нет подключения к комнате. Черновик сохранён.',
    );
  }

  @override
  String _formatDuration(Duration duration) {
    final int minutes = duration.inMinutes;
    final int seconds = duration.inSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
}

class _GlassSurface extends StatelessWidget {
  const _GlassSurface({
    required this.child,
    this.radius = 28,
    this.opacity = 0.14,
    this.blur = 6,
    this.padding,
  });

  final Widget child;
  final double radius;
  final double opacity;
  final double blur;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return BlurredContainer(
      sigma: blur,
      opacity: opacity,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
      padding: padding,
      // The player's panels are stacked in one column and never overlap, so the
      // engine may blur the shared backdrop once instead of once per panel. In
      // room mode that turned 6 full-screen blur passes per frame into 2 (the
      // grouped panels plus the full-screen scrim, which is outside the group).
      grouped: true,
      child: child,
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.iconSize = 25,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      icon: Icon(icon, size: iconSize, color: Colors.white),
    );
  }
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.iconSize = 32,
    this.small = false,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double iconSize;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: BoxConstraints.tightFor(
        width: small ? 48 : 64,
        height: small ? 48 : 64,
      ),
      icon: Icon(
        icon,
        size: iconSize,
        color: onPressed == null ? Colors.white30 : Colors.white,
      ),
    );
  }
}

class _SyncRButton extends StatelessWidget {
  const _SyncRButton({
    required this.tooltip,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: 34,
        child: const SizedBox.square(
          dimension: 64,
          child: Center(
            child: Text(
              'R',
              style: TextStyle(
                color: Colors.white,
                fontSize: 52,
                fontWeight: FontWeight.w800,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionPill extends StatelessWidget {
  const _SectionPill({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Text(
            subtitle,
            style: const TextStyle(color: Colors.white60, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.index,
    required this.title,
    required this.artist,
    required this.artworkPath,
    required this.selected,
    this.onTap,
  });

  final int index;
  final String title;
  final String artist;
  final String? artworkPath;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 300),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 28,
              child: Text(
                '$index',
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white54,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(
                dimension: 46,
                child: artworkPath == null
                    ? const _ArtworkFallback(size: 20)
                    : ArtworkImage.square(
                        path: artworkPath!,
                        dimension: 46,
                        fallback: const _ArtworkFallback(size: 20),
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    artist.isEmpty ? 'Неизвестный исполнитель' : artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArtworkFallback extends StatelessWidget {
  const _ArtworkFallback({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF25252B),
      child: Center(
        child: SvgPicture.asset(
          'assets/icon/Note.svg',
          width: size,
          height: size,
          colorFilter: const ColorFilter.mode(Colors.white54, BlendMode.srcIn),
        ),
      ),
    );
  }
}

extension<T> on Iterable<T> {
  Iterable<T> takeLast(int count) {
    if (length <= count) return this;
    return skip(length - count);
  }
}
