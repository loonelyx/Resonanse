import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
import 'package:metadata_god/metadata_god.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/audio/audio_player_service.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/api_config.dart';
import '../../core/utils/resonanse_api_client.dart';
import '../../core/utils/user_utils.dart';
import '../../features/rooms/room_controller.dart';

class FullPlayerScreen extends StatelessWidget {
  const FullPlayerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer2<RoomController, LocalPlayerController>(
      builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
        // Показываем индикатор загрузки при подключении
        if (roomController.isConnecting) {
          return Scaffold(
            backgroundColor: Theme.of(context).colorScheme.surface,
            body: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    'Подключение к комнате...',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ],
              ),
            ),
          );
        }

        final bool isRoomMode = roomController.hasActiveRoom;
        final String? artworkPath = !isRoomMode
            ? localPlayer.currentArtworkPath
            : roomController.currentTrackArtworkPath;

        return Stack(
          children: <Widget>[
            // Фоновое изображение с блюром (за всем)
            if (artworkPath != null) ...<Widget>[
              Positioned.fill(
                child: Image.file(
                  File(artworkPath),
                  fit: BoxFit.cover,
                ),
              ),
              Positioned.fill(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 48, sigmaY: 48, tileMode: TileMode.clamp),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.4),
                  ),
                ),
              ),
            ] else if (isRoomMode) ...<Widget>[
              // Для комнатного режима - градиентный фон с блюром
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: <Color>[
                        Colors.deepPurple.shade900.withValues(alpha: 0.3),
                        Colors.black.withValues(alpha: 0.7),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.3),
                  ),
                ),
              ),
            ],
            // Scaffold поверх фона
            Scaffold(
              backgroundColor: Colors.transparent,
              extendBodyBehindAppBar: true,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                centerTitle: true,
                title: Text(isRoomMode ? (roomController.activeRoomName ?? 'Комната') : 'Локальный плеер'),
                leading: IconButton(
                  icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 36),
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Свернуть',
                ),
              ),
              body: _PlayerBody(
                roomController: roomController,
                localPlayer: localPlayer,
                isRoomMode: isRoomMode,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PlayerBody extends StatefulWidget {
  const _PlayerBody({
    required this.roomController,
    required this.localPlayer,
    required this.isRoomMode,
  });

  final RoomController roomController;
  final LocalPlayerController localPlayer;
  final bool isRoomMode;

  @override
  State<_PlayerBody> createState() => _PlayerBodyState();
}

class _PlayerBodyState extends State<_PlayerBody> {
  final TextEditingController _chatController = TextEditingController();
  bool _isSeeking = false;
  Duration _seekPosition = Duration.zero;
  bool _isNavigating = false;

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
            ? _trackLabelFromUrl(widget.roomController.currentTrackUrl!)
            : 'Ничего не играет'))
        : (widget.localPlayer.currentTitle ?? 'Ничего не играет');

    final String artistName = widget.isRoomMode
        ? (widget.roomController.currentTrackArtist ?? '')
        : (widget.localPlayer.currentArtist ?? '');

    final bool isPlaying = widget.isRoomMode
        ? widget.roomController.isPlaying
        : widget.localPlayer.isPlaying;

    return SafeArea(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints viewport) {
          final double horizontalPadding = viewport.maxWidth < 380 ? 16 : 24;
          final double artworkSize = (viewport.maxWidth - horizontalPadding * 2)
              .clamp(180.0, 330.0);
          return Column(
            children: <Widget>[
        Expanded(
          child: SingleChildScrollView(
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
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14), // 🎯 RADIUS: Скругление обложки
                    ),
                    child: artworkPath != null
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(14), // 🎯 RADIUS: Скругление обложки
                            child: Image.file(
                              File(artworkPath),
                              fit: BoxFit.cover,
                              errorBuilder: _buildArtworkFallback,
                            ),
                          )
                        : _buildArtworkFallback(context, null, null),
                  ),
                ),
                SizedBox(height: viewport.maxHeight < 700 ? 24 : 40),
                // Название трека
                Text(
                  trackName,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (artistName.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8), // 🎯 SPACING: Отступ между названием и исполнителем
                  Text(
                    artistName,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 30), // 🎯 SPACING: Отступ между исполнителем и прогресс-баром
                // Прогресс бар
                StreamBuilder<Duration>(
                  stream: AudioPlayerService.instance.player.positionStream,
                  builder: (BuildContext context, AsyncSnapshot<Duration> snapshot) {
                    final Duration position = _isSeeking ? _seekPosition : (snapshot.data ?? Duration.zero);
                    final Duration? duration = widget.isRoomMode
                        ? widget.roomController.currentDuration
                        : widget.localPlayer.duration;
                    final bool canSeek = !widget.isRoomMode || widget.roomController.isRoomLeader;

                    return Column(
                      children: <Widget>[
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3, // 🎯 SIZE: Высота трека прогресс-бара
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5), // 🎯 SIZE: Радиус ползунка
                            overlayShape: const RoundSliderOverlayShape(overlayRadius: 8), // 🎯 SIZE: Радиус области нажатия
                          ),
                          child: Slider(
                            value: duration != null && duration.inMilliseconds > 0
                                ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
                                : 0.0,
                            onChanged: canSeek ? (double value) {
                              if (duration != null) {
                                setState(() {
                                  _isSeeking = true;
                                  _seekPosition = Duration(milliseconds: (value * duration.inMilliseconds).round());
                                });
                              }
                            } : null,
                            onChangeEnd: canSeek ? (double value) async {
                              if (duration != null) {
                                final Duration newPosition = Duration(milliseconds: (value * duration.inMilliseconds).round());
                                if (widget.isRoomMode) {
                                  widget.roomController.seekRoom(newPosition);
                                } else {
                                  await AudioPlayerService.instance.seek(newPosition);
                                }
                                setState(() {
                                  _isSeeking = false;
                                });
                              }
                            } : null,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14), // 🎯 PADDING: Отступы времени от краёв
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: <Widget>[
                              Text(
                                _formatDuration(position),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              Text(
                                _formatDuration(duration ?? Duration.zero),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14), // 🎯 SPACING: Отступ между прогресс-баром и кнопками
                // Кнопки управления
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    // Previous
                    IconButton(
                      icon: const Icon(Icons.skip_previous_rounded, size: 52), // 🎯 SIZE: Размер иконки prev
                      onPressed: widget.isRoomMode || _isNavigating ? null : () async {
                        if (_isNavigating) return;
                        setState(() => _isNavigating = true);
                        try {
                          await AudioPlayerService.instance.skipToPrevious();
                        } finally {
                          await Future<void>.delayed(const Duration(milliseconds: 500));
                          if (mounted) {
                            setState(() => _isNavigating = false);
                          }
                        }
                      },
                    ),
                    const SizedBox(width: 14), // 🎯 SPACING: Отступ между кнопками prev и play
                    // Play/Pause
                    IconButton(
                      icon: Icon(
                        isPlaying ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded,
                        size: 72, // 🎯 SIZE: Размер иконки play/pause
                      ),
                      onPressed: () async {
                        if (widget.isRoomMode) {
                          if (widget.roomController.isPlaying) {
                            widget.roomController.pause();
                          } else if (widget.roomController.currentTrackUrl != null) {
                            widget.roomController.play(widget.roomController.currentTrackUrl!);
                          }
                        } else {
                          if (widget.localPlayer.isPlaying) {
                            await AudioPlayerService.instance.pause();
                          } else {
                            await AudioPlayerService.instance.play();
                          }
                        }
                      },
                    ),
                    const SizedBox(width: 14), // 🎯 SPACING: Отступ между кнопками play и next
                    // Next
                    IconButton(
                      icon: const Icon(Icons.skip_next_rounded, size: 52), // 🎯 SIZE: Размер иконки next
                      onPressed: widget.isRoomMode || _isNavigating ? null : () async {
                        if (_isNavigating) return;
                        setState(() => _isNavigating = true);
                        try {
                          await AudioPlayerService.instance.skipToNext();
                        } finally {
                          await Future<void>.delayed(const Duration(milliseconds: 500));
                          if (mounted) {
                            setState(() => _isNavigating = false);
                          }
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 32), // 🎯 SPACING: Отступ между кнопками и дополнительным контентом
                // Кнопка загрузки трека (только для комнат)
                if (widget.isRoomMode) ...<Widget>[
                  ElevatedButton.icon(
                    onPressed: widget.roomController.isRoomLeader ? _pickAndUploadTrack : null,
                    icon: const Icon(Icons.upload_file_rounded, size: 20),
                    label: const Text('Загрузить трек'),
                  ),
                  const SizedBox(height: 8),
                  // Кнопка синхронизации
                  if (!widget.roomController.isLocallyInSync && widget.roomController.participants.length > 1)
                    ElevatedButton(
                      onPressed: () => widget.roomController.requestSync(),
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
                    height: (viewport.maxHeight * 0.28).clamp(160.0, 280.0),
                    child: ListView.builder(
                      itemCount: widget.roomController.messages.length,
                      itemBuilder: (BuildContext context, int index) {
                        final ChatMessage message = widget.roomController.messages[index];
                        final String authorLabel = message.userId.toLowerCase() == 'system'
                            ? 'Сервер'
                            : message.nickname ?? formatUsername(message.username ?? message.userId);

                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                authorLabel,
                                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                                      color: Theme.of(context).colorScheme.primary,
                                    ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                message.text,
                                style: Theme.of(context).textTheme.bodyMedium,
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
                    contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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

    widget.roomController.sendMessage(text);
    _chatController.clear();
  }

  Future<void> _pickAndUploadTrack() async {
    const XTypeGroup typeGroup = XTypeGroup(
      label: 'audio',
      extensions: <String>['mp3', 'wav', 'ogg', 'm4a'],
    );

    final XFile? file = await openFile(acceptedTypeGroups: <XTypeGroup>[typeGroup]);
    if (file == null) {
      debugPrint('[Upload] No file selected');
      return;
    }

    if (!mounted) return;

    // Извлекаем метаданные из файла
    String trackTitle = file.name;
    String trackArtist = 'Неизвестный исполнитель';
    String? artworkPath;

    try {
      final Metadata metadata = await MetadataGod.readMetadata(file: file.path);

      trackTitle = metadata.title?.isNotEmpty == true ? metadata.title! : file.name;
      trackArtist = metadata.artist?.isNotEmpty == true
          ? metadata.artist!
          : 'Неизвестный исполнитель';

      // Сохраняем обложку во временную директорию
      final Picture? picture = metadata.picture;
      if (picture != null && picture.data.isNotEmpty) {
        final Directory appDir = await getApplicationDocumentsDirectory();
        final Directory artworkDir = Directory('${appDir.path}/room_artworks');
        if (!artworkDir.existsSync()) {
          artworkDir.createSync(recursive: true);
        }

        final String artworkFileName = '${DateTime.now().millisecondsSinceEpoch}.jpg';
        final File artworkFile = File('${artworkDir.path}/$artworkFileName');
        await artworkFile.writeAsBytes(picture.data);
        artworkPath = artworkFile.path;
      }
    } catch (e) {
      debugPrint('[Upload] Error extracting metadata: $e');
      // Пытаемся распарсить имя файла
      final String fileName = file.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      final List<String> parts = fileName.split(' - ');
      if (parts.length > 1) {
        trackArtist = parts[0];
        trackTitle = parts[1];
      }
    }

    if (!mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) => const Center(
        child: CircularProgressIndicator(),
      ),
    );

    try {
      final String endpoint = uploadEndpoint;

      final String? uploadToken = widget.roomController.uploadToken;
      if (uploadToken == null || uploadToken.isEmpty) {
        throw Exception('Нет прав на загрузку трека в эту комнату');
      }

      final http.MultipartRequest request = ResonanseApiClient.multipartPost(
        endpoint,
        headers: <String, String>{'x-upload-token': uploadToken},
      );
      request.files.add(await http.MultipartFile.fromPath('file', file.path));

      final http.StreamedResponse response = await request.send().timeout(
        const Duration(minutes: 2),
      );
      final String responseBody = await response.stream
          .bytesToString()
          .timeout(const Duration(seconds: 30));

      debugPrint('[Upload] Response status: ${response.statusCode}');

      if (!mounted) return;
      Navigator.of(context).pop();

      if (response.statusCode == 200 || response.statusCode == 201) {
        final Map<String, dynamic> json = jsonDecode(responseBody) as Map<String, dynamic>;
        final String? trackUrl = json['url'] as String?;
        if (trackUrl != null) {
          // Устанавливаем метаданные в RoomController
          widget.roomController.setTrackMetadata(
            title: trackTitle,
            artist: trackArtist,
            artworkPath: artworkPath,
          );

          widget.roomController.play(trackUrl);
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Ошибка загрузки: ${response.statusCode}')),
          );
        }
      }
    } catch (e) {
      debugPrint('[Upload] Error: $e');
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка загрузки: $e')),
      );
    }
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

  String _formatDuration(Duration duration) {
    final int minutes = duration.inMinutes;
    final int seconds = duration.inSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
}
