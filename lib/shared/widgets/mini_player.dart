import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/audio/local_player_controller.dart';
import '../../features/rooms/room_controller.dart';
import 'blurred_container.dart';
import 'full_player_screen.dart';

class MiniPlayer extends StatefulWidget {
  const MiniPlayer({super.key});

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {

  @override
  Widget build(BuildContext context) {
    return Consumer2<RoomController, LocalPlayerController>(
      builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
        // Приоритет: если есть активная комната, показываем room player
        // Иначе показываем local player если есть трек
        final bool showRoomPlayer = roomController.hasActiveRoom;
        final bool showLocalPlayer = !showRoomPlayer && localPlayer.hasTrack;

        if (!showRoomPlayer && !showLocalPlayer) {
          return const SizedBox.shrink();
        }

        final String? artworkPath = showRoomPlayer
            ? roomController.currentTrackArtworkPath
            : localPlayer.currentArtworkPath;

        final String trackName = showRoomPlayer
            ? (roomController.currentTrackTitle ??
               (roomController.currentTrackUrl != null
                ? _trackLabelFromUrl(roomController.currentTrackUrl!)
                : 'Ничего не играет'))
            : (localPlayer.currentTitle ?? 'Ничего не играет');

        final String subtitle = showRoomPlayer
            ? (roomController.currentTrackArtist ?? roomController.activeRoomName ?? '')
            : (localPlayer.currentArtist ?? '');

        return Semantics(
          button: true,
          label: 'Открыть плеер. $trackName${subtitle.isEmpty ? '' : ', $subtitle'}',
          child: GestureDetector(
            onTap: () {
            Navigator.of(context).push(
              PageRouteBuilder<void>(
                pageBuilder: (BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
                  return const FullPlayerScreen();
                },
                transitionsBuilder: (BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
                  const Offset begin = Offset(0.0, 1.0);
                  const Offset end = Offset.zero;
                  const Cubic curve = Curves.easeInOut;

                  final Animatable<Offset> tween = Tween<Offset>(begin: begin, end: end).chain(CurveTween(curve: curve));
                  final Animation<Offset> offsetAnimation = animation.drive(tween);

                  return SlideTransition(
                    position: offsetAnimation,
                    child: child,
                  );
                },
              ),
            );
          },
            child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                border: Border.all(
                  color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
                  width: UIConstants.borderWidth,
                ),
                child: SizedBox(
                  height: 72,
                  child: Stack(
                    children: <Widget>[
                      // Прогресс-бар как фон всего мини-плеера
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: _SmoothProgressBackground(
                            showRoomPlayer: showRoomPlayer,
                            roomController: roomController,
                            localPlayer: localPlayer,
                          ),
                        ),
                      ),
                      // Контент
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        child: Row(
                          children: <Widget>[
                            // Обложка
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                width: 50,
                                height: 50,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.1),
                                ),
                                child: artworkPath != null
                                    ? Image.file(
                                        File(artworkPath),
                                        fit: BoxFit.cover,
                                        width: 50,
                                        height: 50,
                                        errorBuilder: (BuildContext context, Object error, StackTrace? stackTrace) =>
                                            _buildArtworkFallback(context),
                                      )
                                    : _buildArtworkFallback(context),
                              ),
                            ),
                            const SizedBox(width: 12),
                            // Название трека и комнаты
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  _ScrollingTextLine(
                                    text: trackName,
                                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                          fontWeight: FontWeight.w500,
                                          color: Colors.white,
                                        ),
                                  ),
                                  const SizedBox(height: 2),
                                  _ScrollingTextLine(
                                    text: subtitle,
                                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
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
                              tooltip: showRoomPlayer
                                  ? (roomController.isPlaying ? 'Пауза' : 'Воспроизвести')
                                  : (localPlayer.isPlaying ? 'Пауза' : 'Воспроизвести'),
                              icon: Icon(
                                showRoomPlayer
                                    ? (roomController.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded)
                                    : (localPlayer.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                                size: 40,
                              ),
                              onPressed: () async {
                                if (showRoomPlayer) {
                                  if (roomController.isPlaying) {
                                    roomController.pause();
                                  } else if (roomController.currentTrackUrl != null) {
                                    roomController.play(roomController.currentTrackUrl!);
                                  }
                                } else {
                                  if (localPlayer.isPlaying) {
                                    await AudioPlayerService.instance.pause();
                                  } else {
                                    await AudioPlayerService.instance.play();
                                  }
                                }
                              },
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

  String _trackLabelFromUrl(String trackUrl) {
    final Uri uri = Uri.parse(trackUrl);
    if (uri.pathSegments.isEmpty) {
      return 'Ничего не играет';
    }
    final String segment = uri.pathSegments.last.trim();
    if (segment.isEmpty) {
      return 'Ничего не играет';
    }
    return Uri.decodeComponent(segment);
  }
}

class _ScrollingTextLine extends StatefulWidget {
  const _ScrollingTextLine({
    required this.text,
    this.style,
  });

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

class _SmoothProgressBackground extends StatefulWidget {
  const _SmoothProgressBackground({
    required this.showRoomPlayer,
    required this.roomController,
    required this.localPlayer,
  });

  final bool showRoomPlayer;
  final RoomController roomController;
  final LocalPlayerController localPlayer;

  @override
  State<_SmoothProgressBackground> createState() => _SmoothProgressBackgroundState();
}

class _SmoothProgressBackgroundState extends State<_SmoothProgressBackground> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  double _targetProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _animation = Tween<double>(begin: 0.0, end: 0.0).animate(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: AudioPlayerService.instance.player.positionStream,
      builder: (BuildContext context, AsyncSnapshot<Duration> snapshot) {
        final Duration position = snapshot.data ?? Duration.zero;
        final Duration? duration = widget.showRoomPlayer
            ? widget.roomController.currentDuration
            : widget.localPlayer.duration;

        double progress = 0.0;
        if (duration != null && duration.inMilliseconds > 0) {
          progress = position.inMilliseconds / duration.inMilliseconds;
          progress = progress.clamp(0.0, 1.0);
        }

        if ((progress - _targetProgress).abs() > 0.002) {
          _targetProgress = progress;
          _animation = Tween<double>(
            begin: _animation.value,
            end: progress,
          ).animate(CurvedAnimation(
            parent: _controller,
            curve: Curves.linear,
          ));
          // Перезапускаем только если контроллер не в середине анимации.
          if (!_controller.isAnimating) {
            _controller.forward(from: 0.0);
          } else {
            // Уже анимируется — просто обновляем tween, он подхватится.
            _controller.value = 0.0;
            _controller.forward();
          }
        }

        return AnimatedBuilder(
          animation: _animation,
          builder: (BuildContext context, Widget? child) {
            return CustomPaint(
              painter: _ProgressBackgroundPainter(
                progress: _animation.value,
              ),
            );
          },
        );
      },
    );
  }
}

class _ProgressBackgroundPainter extends CustomPainter {
  _ProgressBackgroundPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    // Заполненная часть (прогресс) - используем тот же opacity что и в навбаре
    final Paint progressPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.03)
      ..style = PaintingStyle.fill;

    final double progressWidth = size.width * progress;
    final Rect progressRect = Rect.fromLTWH(0, 0, progressWidth, size.height);

    canvas.drawRect(progressRect, progressPaint);

    // Добавляем border как у selected rectangle в навбаре
    final Paint borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.04)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    canvas.drawRect(progressRect, borderPaint);
  }

  @override
  bool shouldRepaint(_ProgressBackgroundPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}
