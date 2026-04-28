import 'dart:io';

import 'package:flutter/material.dart';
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

        debugPrint('[MiniPlayer] showRoomPlayer: $showRoomPlayer, showLocalPlayer: $showLocalPlayer, hasTrack: ${localPlayer.hasTrack}');

        if (!showRoomPlayer && !showLocalPlayer) {
          return const SizedBox.shrink();
        }

        final String trackName = showRoomPlayer
            ? (roomController.currentTrackTitle ??
               (roomController.currentTrackUrl != null
                ? _trackLabelFromUrl(roomController.currentTrackUrl!)
                : 'Ничего не играет'))
            : (localPlayer.currentTitle ?? 'Ничего не играет');

        final String subtitle = showRoomPlayer
            ? (roomController.currentTrackArtist ?? roomController.activeRoomName ?? '')
            : (localPlayer.currentArtist ?? '');

        return GestureDetector(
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
                  color: Colors.white.withOpacity(UIConstants.borderOpacity),
                  width: UIConstants.borderWidth,
                ),
                child: SizedBox(
                  height: 72,
                  child: Stack(
                    children: <Widget>[
                        // Прогресс-бар вверху
                        Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: ClipRRect(
                          borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(12),
                            topRight: Radius.circular(12),
                          ),
                          child: _SmoothProgressBar(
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
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.1),
                                ),
                                child: (showLocalPlayer && localPlayer.currentArtworkPath != null) ||
                                       (showRoomPlayer && roomController.currentTrackArtworkPath != null)
                                    ? Image.file(
                                        File(showRoomPlayer
                                            ? roomController.currentTrackArtworkPath!
                                            : localPlayer.currentArtworkPath!),
                                        fit: BoxFit.cover,
                                        width: 48,
                                        height: 48,
                                      )
                                    : Icon(
                                        Icons.music_note_rounded,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                        size: 24,
                                      ),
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
                                        ),
                                  ),
                                  const SizedBox(height: 2),
                                  _ScrollingTextLine(
                                    text: subtitle,
                                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                                          fontSize: 14,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            // Play/Pause кнопка
                            IconButton(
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
        );
      },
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

class _SmoothProgressBar extends StatefulWidget {
  const _SmoothProgressBar({
    required this.showRoomPlayer,
    required this.roomController,
    required this.localPlayer,
  });

  final bool showRoomPlayer;
  final RoomController roomController;
  final LocalPlayerController localPlayer;

  @override
  State<_SmoothProgressBar> createState() => _SmoothProgressBarState();
}

class _SmoothProgressBarState extends State<_SmoothProgressBar> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  double _lastProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1111),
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

        if (progress != _lastProgress) {
          _animation = Tween<double>(
            begin: _lastProgress,
            end: progress,
          ).animate(CurvedAnimation(
            parent: _controller,
            curve: Curves.linear,
          ));
          _controller.forward(from: 0.0);
          _lastProgress = progress;
        }

        return AnimatedBuilder(
          animation: _animation,
          builder: (BuildContext context, Widget? child) {
            return LinearProgressIndicator(
              value: _animation.value,
              minHeight: 2,
              backgroundColor: Colors.white.withOpacity(0.1),
              valueColor: AlwaysStoppedAnimation<Color>(
                Theme.of(context).colorScheme.primary,
              ),
            );
          },
        );
      },
    );
  }
}
