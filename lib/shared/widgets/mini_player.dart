import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/url_utils.dart';
import '../../features/rooms/room_controller.dart';
import 'artwork_image.dart';
import 'blurred_container.dart';

typedef _MiniPlayerVisualState = ({
  bool showRoomPlayer,
  bool showLocalPlayer,
  String? artworkPath,
  String trackName,
  String subtitle,
  bool roomLeader,
  bool roomConnected,
  bool roomDisplayPlaying,
  bool localPlayWhenReady,
  String progressSourceKey,
});

class MiniPlayer extends StatefulWidget {
  const MiniPlayer({required this.onOpenFullPlayer, super.key});

  final VoidCallback onOpenFullPlayer;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  Future<void> _togglePlayback({
    required bool showRoomPlayer,
    required RoomController roomController,
    required LocalPlayerController localPlayer,
  }) async {
    if (showRoomPlayer) {
      roomController.togglePlayback();
    } else {
      await AudioPlayerService.instance.toggleLocalPlayback();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Selector2<
      RoomController,
      LocalPlayerController,
      _MiniPlayerVisualState
    >(
      selector:
          (
            BuildContext context,
            RoomController roomController,
            LocalPlayerController localPlayer,
          ) {
            final bool showRoomPlayer = roomController.hasActiveRoom;
            final bool showLocalPlayer =
                !showRoomPlayer && localPlayer.hasTrack;
            final String? roomTrackUrl = roomController.currentTrackUrl;
            return (
              showRoomPlayer: showRoomPlayer,
              showLocalPlayer: showLocalPlayer,
              artworkPath: showRoomPlayer
                  ? roomController.currentTrackArtworkPath
                  : localPlayer.currentArtworkPath,
              trackName: showRoomPlayer
                  ? (roomController.currentTrackTitle ??
                        (roomTrackUrl != null
                            ? trackLabelFromUrl(roomTrackUrl)
                            : 'Ничего не играет'))
                  : (localPlayer.currentTitle ?? 'Ничего не играет'),
              subtitle: showRoomPlayer
                  ? (roomController.currentTrackArtist ??
                        roomController.activeRoomName ??
                        '')
                  : (localPlayer.currentArtist ?? ''),
              roomLeader: roomController.isRoomLeader,
              roomConnected: roomController.isConnected,
              roomDisplayPlaying: roomController.displayIsPlaying,
              localPlayWhenReady: localPlayer.playWhenReady,
              progressSourceKey: showRoomPlayer
                  ? 'room:${roomTrackUrl ?? 'none'}'
                  : 'local:${localPlayer.currentTrackId ?? 'none'}',
            );
          },
      builder:
          (
            BuildContext context,
            _MiniPlayerVisualState visualState,
            Widget? child,
          ) {
            if (!visualState.showRoomPlayer && !visualState.showLocalPlayer) {
              return const SizedBox.shrink();
            }

            final RoomController roomController = context
                .read<RoomController>();
            final LocalPlayerController localPlayer = context
                .read<LocalPlayerController>();
            final bool playbackControlEnabled =
                !visualState.showRoomPlayer ||
                (visualState.roomConnected && visualState.roomLeader);

            return Semantics(
              button: true,
              label:
                  'Открыть плеер. ${visualState.trackName}'
                  '${visualState.subtitle.isEmpty ? '' : ', ${visualState.subtitle}'}',
              child: GestureDetector(
                onTap: widget.onOpenFullPlayer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: DecoratedBox(
                    key: const ValueKey<String>('mini-player-elevation'),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        UIConstants.borderRadiusMedium,
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.14),
                          blurRadius: 14,
                          spreadRadius: -4,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        UIConstants.borderRadiusMedium,
                      ),
                      child: BlurredContainer(
                        grouped: true,
                        sigma: UIConstants.blurSigma,
                        opacity: UIConstants.blurOpacity,
                        borderRadius: BorderRadius.circular(
                          UIConstants.borderRadiusMedium,
                        ),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.05),
                          width: UIConstants.borderWidth,
                        ),
                        child: SizedBox(
                          height: 72,
                          child: Stack(
                            children: <Widget>[
                              // Лёгкая нижняя тень отделяет стекло от шейдера.
                              const Positioned.fill(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    key: ValueKey<String>(
                                      'mini-player-bottom-shade',
                                    ),
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: <Color>[
                                          Color(0x00000000),
                                          Color(0x03000000),
                                          Color(0x0C000000),
                                        ],
                                        stops: <double>[0, 0.68, 1],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              // Прогресс-бар как фон всего мини-плеера.
                              Positioned.fill(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  // The progress background repaints on every
                                  // position event (several times a second).
                                  // Its own layer keeps that repaint from
                                  // dragging the artwork, the marquee title and
                                  // the buttons along with it.
                                  child: RepaintBoundary(
                                    child: _SmoothProgressBackground(
                                      showRoomPlayer:
                                          visualState.showRoomPlayer,
                                      sourceKey: visualState.progressSourceKey,
                                      roomController: roomController,
                                      localPlayer: localPlayer,
                                    ),
                                  ),
                                ),
                              ),
                              // Контент
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  12,
                                  10,
                                ),
                                child: Row(
                                  children: <Widget>[
                                    // Обложка
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: Container(
                                        width: 50,
                                        height: 50,
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(
                                            alpha: 0.1,
                                          ),
                                        ),
                                        child: visualState.artworkPath != null
                                            ? ArtworkImage.square(
                                                path: visualState.artworkPath!,
                                                dimension: 50,
                                                fallback: _buildArtworkFallback(
                                                  context,
                                                ),
                                              )
                                            : _buildArtworkFallback(context),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    // Название трека и комнаты
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          _ScrollingTextLine(
                                            text: visualState.trackName,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodyMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w500,
                                                  color: Colors.white,
                                                ),
                                          ),
                                          const SizedBox(height: 2),
                                          _ScrollingTextLine(
                                            text: visualState.subtitle,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(
                                                  color: Colors.white60,
                                                  fontSize: 12,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    // Play/Pause кнопка
                                    IconButton(
                                      tooltip:
                                          visualState.showRoomPlayer &&
                                              !visualState.roomLeader
                                          ? 'Управляет лидер комнаты'
                                          : (visualState.showRoomPlayer
                                                ? (visualState
                                                          .roomDisplayPlaying
                                                      ? 'Пауза'
                                                      : 'Воспроизвести')
                                                : (visualState
                                                          .localPlayWhenReady
                                                      ? 'Пауза'
                                                      : 'Воспроизвести')),
                                      icon: Icon(
                                        visualState.showRoomPlayer
                                            ? (visualState.roomDisplayPlaying
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded)
                                            : (visualState.localPlayWhenReady
                                                  ? Icons.pause_rounded
                                                  : Icons.play_arrow_rounded),
                                        size: 40,
                                      ),
                                      // Material's inherited IconButton color is
                                      // intentionally muted in this theme. The
                                      // primary playback action uses the same
                                      // clean white accent as the rest of the
                                      // player controls.
                                      style: IconButton.styleFrom(
                                        foregroundColor: Colors.white,
                                        disabledForegroundColor: Colors.white38,
                                      ),
                                      onPressed: !playbackControlEnabled
                                          ? null
                                          : () => _togglePlayback(
                                              showRoomPlayer:
                                                  visualState.showRoomPlayer,
                                              roomController: roomController,
                                              localPlayer: localPlayer,
                                            ),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 50,
                                        minHeight: 50,
                                      ),
                                    ),
                                  ],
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
            );
          },
    );
  }

  Widget _buildArtworkFallback(BuildContext context) {
    return Center(
      child: SvgPicture.asset(
        'assets/icon/Note.svg',
        width: 14,
        height: 14,
        colorFilter: ColorFilter.mode(
          Theme.of(context).colorScheme.onSurfaceVariant,
          BlendMode.srcIn,
        ),
      ),
    );
  }
}

class _ScrollingTextLine extends StatefulWidget {
  const _ScrollingTextLine({required this.text, this.style});

  final String text;
  final TextStyle? style;

  @override
  State<_ScrollingTextLine> createState() => _ScrollingTextLineState();
}

class _ScrollingTextLineState extends State<_ScrollingTextLine> {
  @override
  Widget build(BuildContext context) {
    return Text(
      widget.text,
      style: widget.style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _SmoothProgressBackground extends StatelessWidget {
  const _SmoothProgressBackground({
    required this.showRoomPlayer,
    required this.sourceKey,
    required this.roomController,
    required this.localPlayer,
  });

  final bool showRoomPlayer;
  final String sourceKey;
  final RoomController roomController;
  final LocalPlayerController localPlayer;

  @override
  Widget build(BuildContext context) {
    final Duration initialPosition = showRoomPlayer
        ? roomController.currentPosition
        : localPlayer.position;
    final Duration? initialDuration = showRoomPlayer
        ? roomController.currentDuration
        : localPlayer.duration;

    return StreamBuilder<Duration?>(
      key: ValueKey<String>('duration:$sourceKey'),
      stream: AudioPlayerService.instance.player.durationStream,
      initialData: initialDuration,
      builder: (BuildContext context, AsyncSnapshot<Duration?> durationState) {
        return StreamBuilder<Duration>(
          key: ValueKey<String>('position:$sourceKey'),
          stream: AudioPlayerService.instance.player.positionStream,
          initialData: initialPosition,
          builder:
              (BuildContext context, AsyncSnapshot<Duration> positionState) {
                final Duration position = positionState.data ?? initialPosition;
                final Duration? duration =
                    durationState.data ?? initialDuration;
                final double progress = miniPlayerProgress(position, duration);

                // Both streams matter here: on some Android devices duration is
                // reported after the first position event. Listening only to
                // position left the background stuck at zero for that track.
                return TweenAnimationBuilder<double>(
                  key: ValueKey<String>(sourceKey),
                  tween: Tween<double>(end: progress),
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.linear,
                  builder:
                      (
                        BuildContext context,
                        double animatedProgress,
                        Widget? child,
                      ) {
                        return CustomPaint(
                          painter: _ProgressBackgroundPainter(
                            progress: animatedProgress,
                          ),
                        );
                      },
                );
              },
        );
      },
    );
  }
}

@visibleForTesting
double miniPlayerProgress(Duration position, Duration? duration) {
  if (duration == null || duration.inMicroseconds <= 0) return 0;
  return (position.inMicroseconds / duration.inMicroseconds).clamp(0.0, 1.0);
}

class _ProgressBackgroundPainter extends CustomPainter {
  _ProgressBackgroundPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    // Сдержанный стеклянный слой постепенно заполняет весь мини-плеер.
    final Paint progressPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.05)
      ..style = PaintingStyle.fill;

    final double progressWidth = size.width * progress;
    final Rect progressRect = Rect.fromLTWH(0, 0, progressWidth, size.height);

    canvas.drawRect(progressRect, progressPaint);
  }

  @override
  bool shouldRepaint(_ProgressBackgroundPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}
