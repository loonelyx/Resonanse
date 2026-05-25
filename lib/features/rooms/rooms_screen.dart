import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/resonanse_api_client.dart';
import '../../core/utils/user_utils.dart';
import '../../shared/widgets/blurred_container.dart';
import '../../shared/widgets/full_player_screen.dart';
import 'room_controller.dart';

class RoomsScreen extends StatefulWidget {
  const RoomsScreen({super.key});

  @override
  State<RoomsScreen> createState() => RoomsScreenState();
}

class RoomsScreenState extends State<RoomsScreen> {
  List<RoomSummary> _rooms = <RoomSummary>[];
  String? _error;
  String? _userId;
  String? _username;
  String? _nickname;
  Timer? _autoRefreshTimer;

  void showCreateRoomDialog() {
    _showCreateRoomDialog();
  }

  @override
  void initState() {
    super.initState();
    _initUser();
    // Автообновление комнат каждую минуту
    _autoRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) {
        _loadRooms(silent: true);
      }
    });
  }

  Future<void> _initUser() async {
    _userId = await getUserId();
    _username = await getUsername();
    _nickname = await getNickname();
    if (mounted) {
      _loadRooms();
    }
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    super.dispose();
  }

  String _userFriendlyError(Object error) {
    final String raw = error.toString();
    final String text = raw.toLowerCase();
    final bool looksLikeNetworkFailure = text.contains('socketexception') ||
        text.contains('connection refused') ||
        text.contains('failed host lookup') ||
        text.contains('network is unreachable') ||
        text.contains('timed out') ||
        text.contains('clientexception');
    if (looksLikeNetworkFailure) {
      return '';
    }
    if (raw.startsWith('Exception: ')) {
      return raw.substring('Exception: '.length);
    }
    return raw;
  }

  String _participantsLabel(int count) {
    final int mod10 = count % 10;
    final int mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) {
      return 'участник';
    }
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
      return 'участника';
    }
    return 'участников';
  }

  static const String _kDefaultTrackLabel = 'Ничего не играет';

  Future<void> _loadRooms({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _error = null;
      });
    }
    try {
      final http.Response response = await ResonanseApiClient.get('/rooms');
      if (response.statusCode != 200) {
        throw Exception('Не удалось загрузить комнаты: ${response.statusCode}');
      }
      final dynamic decoded = jsonDecode(response.body);
      final List<dynamic> roomsJson = decoded['rooms'] as List<dynamic>? ?? <dynamic>[];
      if (!mounted) return;
      setState(() {
        final Map<String, RoomSummary> previousById = <String, RoomSummary>{
          for (final RoomSummary room in _rooms) room.id: room,
        };
        final List<RoomSummary> newRooms = roomsJson.map(RoomSummary.fromJson).map((RoomSummary room) {
          final RoomSummary? previous = previousById[room.id];
          final bool roomHasDefaultTrack = room.trackLabel == _kDefaultTrackLabel;
          final bool previousHasKnownTrack = previous != null && previous.trackLabel != _kDefaultTrackLabel;
          if (roomHasDefaultTrack && previousHasKnownTrack) {
            return room.copyWith(trackLabel: previous.trackLabel);
          }
          return room;
        }).toList();

        if (silent) {
          final Set<String> serverIds = newRooms.map((RoomSummary r) => r.id).toSet();
          final Set<String> existingIds = _rooms.map((RoomSummary r) => r.id).toSet();
          _rooms = _rooms.where((RoomSummary r) => serverIds.contains(r.id)).toList();
          final List<RoomSummary> toAdd = newRooms.where((RoomSummary r) => !existingIds.contains(r.id)).toList();
          _rooms = <RoomSummary>[..._rooms, ...toAdd];
        } else {
          _rooms = newRooms;
        }
      });
    } catch (e) {
      if (!silent && mounted) {
        setState(() {
          _error = _userFriendlyError(e);
        });
      }
    } finally {
      if (mounted && !silent) {
        setState(() {});
      }
    }
  }

  Future<void> _createRoom({
    required bool isPrivate,
    required String name,
    String? password,
    required int slowModeSeconds,
  }) async {
    if (_userId == null) {
      setState(() {
        _error = 'Ошибка: userId не инициализирован';
      });
      return;
    }
    final String roomName = name.trim().isEmpty ? 'Новая комната' : name.trim();
    setState(() {
      _error = null;
    });
    try {
      final http.Response response = await ResonanseApiClient.postJson(
        '/rooms',
        <String, dynamic>{
          'ownerId': _userId,
          'name': roomName,
          'isPrivate': isPrivate,
          'password': isPrivate ? (password ?? '') : null,
          'slowModeSeconds': slowModeSeconds,
        },
      );
      if (response.statusCode == 409) {
        final dynamic conflict = jsonDecode(response.body);
        final String existingRoomId = conflict['roomId']?.toString() ?? '';
        throw Exception(
          existingRoomId.isEmpty
              ? 'У вас уже есть активная комната'
              : 'У вас уже есть активная комната: $existingRoomId',
        );
      }
      if (response.statusCode != 201) {
        throw Exception('Не удалось создать комнату: ${response.statusCode}');
      }
      final dynamic decoded = jsonDecode(response.body);
      final String roomId = decoded['roomId'].toString();
      final String serverName = decoded['name']?.toString() ?? '';
      // Если сервер вернул ID вместо названия, используем локальное название
      final String createdName = serverName.isEmpty || serverName.startsWith('room_')
          ? roomName
          : serverName;
      if (!mounted) return;
      setState(() {
        final bool alreadyExists = _rooms.any((RoomSummary room) => room.id == roomId);
        if (!alreadyExists) {
          _rooms.insert(
            0,
            RoomSummary(
              id: roomId,
              name: createdName,
              participantsCount: 1,
              maxParticipants: 4,
              isPrivate: isPrivate,
              trackLabel: 'Ничего не играет',
            ),
          );
        }
      });
      final RoomController controller = context.read<RoomController>();
      await controller.joinRoom(
        roomId: roomId,
        roomName: createdName,
        userId: _userId!,
        username: _username!,
        nickname: _nickname!,
        password: isPrivate ? password : null,
      );

      if (!mounted) return;
      if (!controller.hasActiveRoom) {
        _showRoomError(controller.lastError ?? 'Не удалось войти в комнату');
        return;
      }

      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => const FullPlayerScreen(),
        ),
      );
    } catch (e) {
      setState(() {
        _error = _userFriendlyError(e);
      });
    } finally {
      if (mounted) {
        setState(() {});
      }
    }
  }

  Future<void> _showCreateRoomDialog() async {
    bool isPrivate = false;
    String roomName = '';
    String password = '';
    final List<int> slowModePresets = <int>[5, 10, 30];
    int slowModeSeconds = 10;
    double slowModeSliderValue = 1.0;
    bool slowModeEnabled = false;

    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.5),
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setLocalState) {
            return Dialog(
              backgroundColor: Colors.transparent,
              child: BlurredContainer(
                sigma: UIConstants.blurSigma,
                opacity: UIConstants.blurOpacity,
                borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                border: Border.all(
                  color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
                  width: UIConstants.borderWidth,
                ),
                padding: const EdgeInsets.all(18), // 🎯 PADDING: Внутренний отступ диалога создания комнаты
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        'Создать комнату',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'Режим комнаты',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                      const SizedBox(height: 12),
                      SegmentedButton<bool>(
                        showSelectedIcon: false,
                        segments: const <ButtonSegment<bool>>[
                          ButtonSegment<bool>(
                            value: false,
                            icon: Icon(Icons.public_rounded, size: 18),
                            label: Text('Публичная'),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            icon: Icon(Icons.lock_rounded, size: 18),
                            label: Text('Приватная'),
                          ),
                        ],
                        selected: <bool>{isPrivate},
                        onSelectionChanged: (Set<bool> values) {
                          setLocalState(() {
                            isPrivate = values.first;
                          });
                        },
                      ),
                      const SizedBox(height: 24),
                      TextField(
                        autofocus: true,
                        onChanged: (String value) => roomName = value,
                        decoration: const InputDecoration(
                          labelText: 'Название комнаты',
                          hintText: 'Введите название',
                        ),
                      ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (Widget child, Animation<double> animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: SizeTransition(
                              sizeFactor: animation,
                              axisAlignment: -1,
                              child: child,
                            ),
                          );
                        },
                        child: isPrivate
                            ? Padding(
                                key: const ValueKey<String>('password-visible'),
                                padding: const EdgeInsets.only(top: 20),
                                child: TextField(
                                  onChanged: (String value) => password = value,
                                  obscureText: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Пароль',
                                    hintText: 'Введите пароль',
                                  ),
                                ),
                              )
                            : const SizedBox(key: ValueKey<String>('password-hidden')),
                      ),
                      const SizedBox(height: 24),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              'Медленный режим',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          Switch(
                            value: slowModeEnabled,
                            onChanged: (bool value) {
                              setLocalState(() {
                                slowModeEnabled = value;
                              });
                            },
                          ),
                        ],
                      ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (Widget child, Animation<double> animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: SizeTransition(
                              sizeFactor: animation,
                              axisAlignment: -1,
                              child: child,
                            ),
                          );
                        },
                        child: slowModeEnabled
                            ? Padding(
                                key: const ValueKey<String>('slow-mode-visible'),
                                padding: const EdgeInsets.only(top: 12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: Theme.of(context).colorScheme.outlineVariant,
                                      width: 1,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Row(
                                        children: slowModePresets.map((int seconds) {
                                          final bool isSelected = slowModeSeconds == seconds;
                                          return Expanded(
                                            child: Center(
                                              child: Text(
                                                '$secondsс',
                                                style: TextStyle(
                                                  color: isSelected ? Colors.white : Colors.white54,
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                      const SizedBox(height: 8),
                                      SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          trackHeight: 2,
                                          activeTrackColor: const Color(0xFF6A6A6A),
                                          inactiveTrackColor: const Color(0xFF3A3A3A),
                                          thumbColor: Colors.white70,
                                          overlayColor: Colors.white.withValues(alpha: 0.12),
                                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                          overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
                                          tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 3),
                                          activeTickMarkColor: Colors.white70,
                                          inactiveTickMarkColor: const Color(0xFF8A8A8A),
                                        ),
                                        child: Slider(
                                          min: 0,
                                          max: 2,
                                          divisions: 2,
                                          value: slowModeSliderValue,
                                          onChanged: (double value) {
                                            setLocalState(() {
                                              slowModeSliderValue = value;
                                              slowModeSeconds = slowModePresets[value.round()];
                                            });
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : const SizedBox(key: ValueKey<String>('slow-mode-hidden')),
                      ),
                      const SizedBox(height: 24),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: TextButton(
                              onPressed: () => Navigator.of(context).pop(),
                              child: const Text('Отмена'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FilledButton(
                              onPressed: () async {
                                Navigator.of(context).pop();
                                await _createRoom(
                                  isPrivate: isPrivate,
                                  name: roomName,
                                  password: password,
                                  slowModeSeconds: slowModeEnabled ? slowModeSeconds : 0,
                                );
                              },
                              child: const Text('Создать'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<String?> _askPrivateRoomPassword(RoomSummary room) async {
    String password = '';
    return showDialog<String?>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.5),
      builder: (BuildContext context) {
        return Dialog(
          backgroundColor: Colors.transparent,
          child: BlurredContainer(
            sigma: UIConstants.blurSigma,
            opacity: UIConstants.blurOpacity,
            borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
            border: Border.all(
              color: Colors.white.withOpacity(UIConstants.borderOpacity),
              width: UIConstants.borderWidth,
            ),
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  'Приватная комната',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  room.name,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 18),
                TextField(
                  autofocus: true,
                  obscureText: true,
                  onChanged: (String value) => password = value,
                  decoration: const InputDecoration(
                    labelText: 'Пароль',
                    hintText: 'Введите пароль комнаты',
                  ),
                  onSubmitted: (_) => Navigator.of(context).pop(password),
                ),
                const SizedBox(height: 18),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextButton(
                        onPressed: () => Navigator.of(context).pop(null),
                        child: const Text('Отмена'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.of(context).pop(password),
                        child: const Text('Войти'),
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
  }

  void _showRoomError(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _openRoom(RoomSummary room) async {
    final RoomController controller = context.read<RoomController>();
    final String? password = room.isPrivate ? await _askPrivateRoomPassword(room) : null;
    if (room.isPrivate && (password == null || password.isEmpty)) {
      return;
    }

    await controller.joinRoom(
      roomId: room.id,
      roomName: room.name,
      userId: _userId!,
      username: _username!,
      nickname: _nickname!,
      password: password,
    );

    if (!mounted) return;
    if (!controller.hasActiveRoom) {
      _showRoomError(controller.lastError ?? 'Не удалось войти в комнату');
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const FullPlayerScreen(),
      ),
    );

    if (mounted) {
      await _loadRooms();
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<RoomSummary> visibleRooms = _rooms;

    return Consumer2<RoomController, LocalPlayerController>(
      builder: (BuildContext context, RoomController roomController, LocalPlayerController localPlayer, Widget? child) {
        final bool hasMiniPlayer = roomController.hasActiveRoom || localPlayer.hasTrack;
        final bool shouldApplyPadding = visibleRooms.isNotEmpty && hasMiniPlayer;

        return Padding(
          padding: EdgeInsets.only(
            left: 14,
            right: 14,
            top: 14,
            bottom: shouldApplyPadding ? 78 : 14,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              const SizedBox(height: 8),
              Expanded(
                child: Stack(
                  children: <Widget>[
                    if (visibleRooms.isEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Center(
                            child: Text(
                              'Список комнат пуст.\nПроверьте подключение к интернету\nили отключите VPN',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                    color: Colors.white60,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                  ),
                            ),
                          ),
                        ),
                      ),
                    if (visibleRooms.isNotEmpty)
                      Positioned.fill(
                        child: RefreshIndicator(
                          onRefresh: _loadRooms,
                          child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()), // 🎯 PHYSICS: iOS-стиль отскока для вертикального скролла
                      itemCount: visibleRooms.length,
                      itemBuilder: (BuildContext context, int index) {
                        final RoomSummary room = visibleRooms[index];
                        final bool isActive = roomController.activeRoomId == room.id;

                        // Если это активная комната, используем метаданные из RoomController
                        final String displayTrackLabel = isActive && roomController.currentTrackTitle != null
                            ? '${roomController.currentTrackArtist ?? ''} ${roomController.currentTrackArtist != null ? '- ' : ''}${roomController.currentTrackTitle}'.trim()
                            : room.trackLabel;

                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12), // 🎯 SPACING: Отступ снизу карточки комнаты
                          child: BlurredContainer(
                            sigma: UIConstants.blurSigma,
                            opacity: isActive ? UIConstants.blurOpacity * 2 : UIConstants.blurOpacity,
                            borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                            border: isActive
                                ? Border.all(
                                    color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
                                    width: UIConstants.borderWidth,
                                  )
                                : Border.all(
                                    color: Colors.white.withValues(alpha: UIConstants.borderOpacity),
                                    width: UIConstants.borderWidth,
                                  ),
                            child: InkWell(
                              onTap: () => _openRoom(room),
                              borderRadius: BorderRadius.circular(UIConstants.borderRadiusMedium),
                              child: Padding(
                                padding: const EdgeInsets.all(18), // 🎯 PADDING: Внутренний отступ карточки комнаты
                                child: Row(
                                  children: <Widget>[
                                    Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Icon(
                                        room.isPrivate ? Icons.lock_rounded : Icons.public_rounded,
                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                        size: 24,
                                      ),
                                    ),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          Text(
                                            room.name,
                                            style: Theme.of(context).textTheme.titleMedium,
                                          ),
                                          const SizedBox(height: 6),
                                          Row(
                                            children: <Widget>[
                                              Icon(
                                                Icons.music_note_rounded,
                                                size: 16,
                                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  displayTrackLabel,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          Row(
                                            children: <Widget>[
                                              Icon(
                                                Icons.person_rounded,
                                                size: 16,
                                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                '${room.participantsCount} ${_participantsLabel(room.participantsCount)}',
                                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                                    ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
      },
    );
  }
}

class RoomSummary {
  RoomSummary({
    required this.id,
    required this.name,
    required this.participantsCount,
    required this.maxParticipants,
    required this.isPrivate,
    required this.trackLabel,
  });

  final String id;
  final String name;
  final int participantsCount;
  final int maxParticipants;
  final bool isPrivate;
  final String trackLabel;

  RoomSummary copyWith({
    String? id,
    String? name,
    int? participantsCount,
    int? maxParticipants,
    bool? isPrivate,
    String? trackLabel,
  }) {
    return RoomSummary(
      id: id ?? this.id,
      name: name ?? this.name,
      participantsCount: participantsCount ?? this.participantsCount,
      maxParticipants: maxParticipants ?? this.maxParticipants,
      isPrivate: isPrivate ?? this.isPrivate,
      trackLabel: trackLabel ?? this.trackLabel,
    );
  }

  static String _coerceTrackText(dynamic value) {
    if (value == null) {
      return '';
    }
    final String text = value.toString().trim();
    return text;
  }

  static RoomSummary fromJson(dynamic raw) {
    if (raw is String) {
      return RoomSummary(
        id: raw,
        name: raw,
        participantsCount: 0,
        maxParticipants: 4,
        isPrivate: false,
        trackLabel: 'Ничего не играет',
      );
    }
    if (raw is Map<String, dynamic>) {
      final String id = raw['id']?.toString() ?? '';
      final String name = raw['name']?.toString() ?? id;
      final String artist = _coerceTrackText(raw['artist']);
      final String trackTitle = _coerceTrackText(raw['trackTitle']);
      final String nowPlaying = _coerceTrackText(raw['nowPlaying']);
      final String currentTrack = _coerceTrackText(raw['currentTrack']);
      final String currentTrackTitle = _coerceTrackText(raw['currentTrackTitle']);
      final String lastTrack = _coerceTrackText(raw['lastTrack']);
      final String lastPlayedTrack = _coerceTrackText(raw['lastPlayedTrack']);
      final String genericTrack = _coerceTrackText(raw['track']);
      final String combinedArtistTitle = artist.isNotEmpty && trackTitle.isNotEmpty ? '$artist - $trackTitle' : '';
      final String resolvedTrack = <String>[
        nowPlaying,
        currentTrack,
        currentTrackTitle,
        combinedArtistTitle,
        lastTrack,
        lastPlayedTrack,
        genericTrack,
      ].firstWhere(
        (String value) => value.isNotEmpty,
        orElse: () => 'Ничего не играет',
      );
      return RoomSummary(
        id: id,
        name: name,
        participantsCount: raw['participantsCount'] as int? ?? 0,
        maxParticipants: raw['maxParticipants'] as int? ?? 4,
        isPrivate: raw['isPrivate'] as bool? ?? false,
        trackLabel: resolvedTrack,
      );
    }
    final String fallback = raw.toString();
    return RoomSummary(
      id: fallback,
      name: fallback,
      participantsCount: 0,
      maxParticipants: 4,
      isPrivate: false,
      trackLabel: 'Ничего не играет',
    );
  }
}
