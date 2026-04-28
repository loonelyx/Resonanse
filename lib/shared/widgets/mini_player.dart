import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/audio_player_service.dart';
import '../../core/audio/local_player_controller.dart';
import '../../features/rooms/room_controller.dart';
import 'blurred_container.dart';
import 'full_player_screen.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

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
            ? (roomController.currentTrackUrl != null
                ? _trackLabelFromUrl(roomController.currentTrackUrl!)
                : 'Ничего не играет')
            : (localPlayer.currentTitle ?? 'Ничего не играет');

        final String subtitle = showRoomPlayer
            ? (roomController.activeRoomName ?? '')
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
                          child: StreamBuilder<Duration>(
                            stream: AudioPlayerService.instance.player.positionStream,
                            builder: (BuildContext context, AsyncSnapshot<Duration> snapshot) {
                              final Duration position = snapshot.data ?? Duration.zero;
                              final Duration? duration = showRoomPlayer
                                  ? roomController.currentDuration
                                  : localPlayer.duration;

                              double progress = 0.0;
                              if (duration != null && duration.inMilliseconds > 0) {
                                progress = position.inMilliseconds / duration.inMilliseconds;
                                progress = progress.clamp(0.0, 1.0);
                              }

                              return LinearProgressIndicator(
                                value: progress,
                                minHeight: 2,
                                backgroundColor: Colors.white.withOpacity(0.1),
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Theme.of(context).colorScheme.primary,
                                ),
                              );
                            },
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
                                child: showLocalPlayer && localPlayer.currentArtworkPath != null
                                    ? Image.file(
                                        File(localPlayer.currentArtworkPath!),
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
                                  Text(
                                    trackName,
                                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                          fontWeight: FontWeight.w500,
                                        ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    subtitle,
                                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                                          fontSize: 14,
                                        ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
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
                                size: 32,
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
                                minWidth: 40,
                                minHeight: 40,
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
