import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/audio/audio_player_service.dart';
import '../../core/utils/api_config.dart';
import '../../core/utils/auth_service.dart';
import '../../core/utils/resonanse_api_client.dart';
import '../../core/utils/url_utils.dart';
import '../../core/utils/user_utils.dart';

class ChatMessage {
  ChatMessage({
    required this.userId,
    required this.text,
    required this.timestamp,
    this.username,
    this.nickname,
    this.messageId,
  });

  final String userId;
  final String text;
  final DateTime timestamp;
  final String? username;
  final String? nickname;
  final int? messageId;

  /// Stable de-duplication key, computed once per message.
  ///
  /// Every incoming chat frame re-sorts, de-duplicates and then diffs the whole
  /// bounded history, so this value used to be re-derived hundreds of times per
  /// message — and for a message without a server id that meant a `jsonEncode`
  /// each time. Caching it on the instance keeps the identity semantics
  /// identical while making the hot path allocation-free.
  late final String identity = messageId != null
      ? 'id:$messageId'
      : jsonEncode(<Object?>[
          userId,
          username,
          nickname,
          text,
          timestamp.toUtc().microsecondsSinceEpoch,
        ]);
}

class PendingRoomTrack {
  const PendingRoomTrack({
    required this.url,
    required this.title,
    required this.artist,
    this.artworkPath,
  });

  final String url;
  final String title;
  final String artist;
  final String? artworkPath;
}

class RoomParticipant {
  const RoomParticipant({required this.userId, this.username, this.nickname});

  final String userId;
  final String? username;
  final String? nickname;

  String get displayName {
    final String trimmedNickname = nickname?.trim() ?? '';
    if (trimmedNickname.isNotEmpty) return trimmedNickname;
    final String trimmedUsername = username?.trim() ?? '';
    if (trimmedUsername.isNotEmpty) return formatUsername(trimmedUsername);
    return formatUsername(userId);
  }

  String get initials {
    final List<String> words = displayName
        .trim()
        .split(RegExp(r'\s+'))
        .where((String word) => word.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) {
      final String word = words.first.startsWith('@')
          ? words.first.substring(1)
          : words.first;
      final List<int> runes = word.runes.take(2).toList();
      return String.fromCharCodes(runes).toUpperCase();
    }
    return '${words.first[0]}${words.last[0]}'.toUpperCase();
  }
}

typedef RoomPlaybackProgress = ({Duration position, Duration? duration});

@visibleForTesting
MediaItem roomMediaItem({required int revision, required String title}) =>
    MediaItem(id: 'resonanse-room-track-$revision', title: title);

@visibleForTesting
Duration reconnectDelaySecondsForTesting({
  required int attempt,
  required double jitter,
}) {
  final int baseSeconds = attempt.clamp(1, 6);
  final double multiplier = 0.8 + jitter.clamp(0.0, 1.0) * 0.4;
  return Duration(milliseconds: (baseSeconds * 1000 * multiplier).round());
}

class RoomController extends ChangeNotifier {
  static const int maxChatMessages = 100;

  // Состояние комнаты
  String? activeRoomId;
  String? activeRoomName;
  String? _userId;
  String? _username;
  String? _nickname;
  String? _roomPassword;
  String? lastError;

  // WebSocket
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSubscription;
  Future<void> _messageQueue = Future<void>.value();
  Future<void>? _leaveFuture;
  Future<void>? _shutdownFuture;
  int _connectionGeneration = 0;
  Completer<bool>? _joinCompleter;
  Completer<String>? _uploadTokenCompleter;
  int _joinRunId = 0;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  bool _isLeavingRoom = false;
  bool _lifecycleClosed = false;
  bool _isDisposed = false;
  bool _suppressionListenerAttached = true;
  bool _playbackProgressDisposed = false;
  bool isConnected = false;
  bool isConnecting = false;

  // Плеер
  final AudioPlayer _audioPlayer = AudioPlayerService.instance.player;
  final Future<void> Function() _enterRoomMode;
  final Future<void> Function() _leaveRoomMode;
  final Future<bool> Function()? _connectWebSocketOverride;
  final double Function()? _reconnectJitter;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  bool isPlaying = false;
  bool _awaitingRequestedSync = false;
  bool? _pendingPlaybackTarget;
  Timer? _playbackCommandTimer;
  bool _playlistEndSent = false;
  String? currentTrackUrl;
  String? _loadedRoomTrackUrl;
  int _roomMediaItemRevision = 0;
  Duration currentPosition = Duration.zero;
  Duration? currentDuration;
  final ValueNotifier<RoomPlaybackProgress> _playbackProgress =
      ValueNotifier<RoomPlaybackProgress>((
        position: Duration.zero,
        duration: null,
      ));

  // Метаданные текущего трека
  String? currentTrackTitle;
  String? currentTrackArtist;
  String? currentTrackArtworkPath;
  String? uploadToken;
  PendingRoomTrack? pendingRoomTrack;

  // Чат
  List<ChatMessage> messages = [];
  int _messagesRevision = 0;

  int _lastStateVersion = -1;
  int _lastTrackVersion = -1;
  int _lastPlaybackVersion = -1;

  // Состояние комнаты
  List<String> participants = [];
  List<RoomParticipant> participantProfiles = <RoomParticipant>[];
  int _participantsRevision = 0;
  String? leaderId;
  String? ownerId;
  String? ownerNickname;
  bool isLocallyInSync = true;

  // Heartbeat
  Timer? _heartbeatWatchdog;

  bool get hasActiveRoom => activeRoomId != null;
  ValueListenable<RoomPlaybackProgress> get playbackProgress =>
      _playbackProgress;
  int get messagesRevision => _messagesRevision;
  int get participantsRevision => _participantsRevision;
  String? get currentUserId => _userId;
  bool get displayIsPlaying => _pendingPlaybackTarget ?? isPlaying;
  bool get isPlaybackSuppressed =>
      AudioPlayerService.instance.roomPlaybackSuppressed;
  bool get hasPlaybackIntent =>
      hasActiveRoom &&
      currentTrackUrl != null &&
      displayIsPlaying &&
      !isPlaybackSuppressed;
  bool get isAudiblyPlaying =>
      hasActiveRoom &&
      isPlaying &&
      _audioPlayer.playing &&
      !isPlaybackSuppressed;
  bool get canControlRoom => hasActiveRoom && isConnected && isRoomLeader;
  bool get isRoomLeader {
    if (leaderId != null && leaderId!.isNotEmpty) {
      return leaderId == _userId;
    }
    if (participants.isNotEmpty) {
      return participants.first == _userId;
    }
    return true;
  }

  RoomController({
    Future<void> Function()? enterRoomMode,
    Future<void> Function()? leaveRoomMode,
    @visibleForTesting Future<bool> Function()? connectWebSocket,
    @visibleForTesting double Function()? reconnectJitter,
    Stream<Duration>? positionStream,
    Stream<Duration?>? durationStream,
  }) : _enterRoomMode =
           enterRoomMode ?? AudioPlayerService.instance.enterRoomMode,
       _leaveRoomMode =
           leaveRoomMode ?? AudioPlayerService.instance.leaveRoomMode,
       _connectWebSocketOverride = connectWebSocket,
       _reconnectJitter = reconnectJitter {
    AudioPlayerService.instance.roomPlaybackSuppression.addListener(
      _handleRoomPlaybackSuppression,
    );
    // Подписываемся на состояние плеера
    _playerStateSubscription = _audioPlayer.playerStateStream.listen((
      PlayerState state,
    ) {
      // In room mode `isPlaying` describes the canonical server stream, not a
      // local pause. Server events below update it explicitly.
      if (!hasActiveRoom && isPlaying != state.playing) {
        isPlaying = state.playing;
        notifyListeners();
      }
      if (state.processingState == ProcessingState.completed &&
          hasActiveRoom &&
          isRoomLeader &&
          !_isLeavingRoom &&
          !_playlistEndSent) {
        _playlistEndSent = true;
        _send(<String, dynamic>{'type': 'playlistEnded'});
      }
    });

    // Подписываемся на позицию
    _positionSubscription = (positionStream ?? _audioPlayer.positionStream)
        .listen((Duration position) {
          if (!hasActiveRoom || currentPosition == position) return;
          currentPosition = position;
          _playbackProgress.value = (
            position: currentPosition,
            duration: currentDuration,
          );
        });

    // Подписываемся на длительность
    _durationSubscription = (durationStream ?? _audioPlayer.durationStream)
        .listen((Duration? duration) {
          if (!hasActiveRoom || currentDuration == duration) return;
          currentDuration = duration;
          _playbackProgress.value = (
            position: currentPosition,
            duration: currentDuration,
          );
        });
  }

  void _handleRoomPlaybackSuppression() {
    if (_lifecycleClosed || !hasActiveRoom) return;
    if (isPlaybackSuppressed) isLocallyInSync = false;
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (_lifecycleClosed || _isDisposed) return;
    super.notifyListeners();
  }

  Future<void> joinRoom({
    required String roomId,
    required String roomName,
    required String userId,
    required String username,
    required String nickname,
    String? password,
  }) async {
    if (_lifecycleClosed) {
      throw StateError('Контроллер комнаты закрыт');
    }

    // Если уже в комнате, сначала выходим
    if (hasActiveRoom) {
      await leaveRoom();
    }

    // Отменяем предыдущую попытку, чтобы старый completer не завис
    final int runId = ++_joinRunId;
    if (_joinCompleter != null && !_joinCompleter!.isCompleted) {
      _joinCompleter!.complete(false);
    }

    isConnecting = true;
    notifyListeners();

    activeRoomId = roomId;
    await _enterRoomMode();
    if (_joinRunId != runId || _lifecycleClosed) return;

    activeRoomName = roomName;
    _userId = userId;
    _username = username;
    _nickname = nickname;
    _roomPassword = password;
    lastError = null;

    notifyListeners();

    final Completer<bool> joinCompleter = Completer<bool>();
    _joinCompleter = joinCompleter;

    // Подключаемся к WebSocket. Ошибка получения ticket должна завершать
    // initial join сразу, а не оставлять UI ждать полный timeout.
    final bool connectionStarted = await _connectWs();
    if (!connectionStarted && !joinCompleter.isCompleted) {
      joinCompleter.complete(false);
    }

    final bool joined = await joinCompleter.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        // Игнорируем timeout, если была запущена новая попытка
        if (_joinRunId != runId) return false;
        lastError = 'Сервер комнаты не ответил';
        return false;
      },
    );

    if (_joinRunId != runId) return;

    if (!joined && hasActiveRoom) {
      await leaveRoom();
    }

    isConnecting = false;
    notifyListeners();
  }

  Future<bool> _connectWs() async {
    final Future<bool> Function()? override = _connectWebSocketOverride;
    if (override != null) return override();

    if (activeRoomId == null || _userId == null) {
      return false;
    }

    // На dev-сборках можем не передавать API_BASE_URL/WS_URL руками.
    // Тогда сначала пытаемся автоматически найти локальный сервер и "прибить" wsUrl.
    await ResonanseApiClient.ensureResolved();

    if (activeRoomId == null || _userId == null || _isLeavingRoom) {
      return false;
    }

    if (wsUrl.isEmpty) {
      lastError =
          'Не настроен адрес WebSocket (wsUrl). Запусти сервер на порту 4444 и проверь сеть.';
      notifyListeners();
      return false;
    }

    _log('connecting to $wsUrl');

    final int connectionGeneration = ++_connectionGeneration;
    await _wsSubscription?.cancel();
    _wsSubscription = null;
    await _channel?.sink.close();
    _channel = null;

    final String? ticket = await AuthService.instance.createWebSocketTicket();
    if (connectionGeneration != _connectionGeneration || _isLeavingRoom) {
      return false;
    }
    if (ticket == null) {
      lastError = 'Не удалось авторизовать WebSocket-соединение.';
      notifyListeners();
      return false;
    }
    final Uri wsUri = Uri.parse(wsUrl);
    final Uri authenticatedUri = wsUri.replace(
      queryParameters: <String, String>{
        ...wsUri.queryParameters,
        'ticket': ticket,
      },
    );

    final WebSocketChannel channel = IOWebSocketChannel.connect(
      authenticatedUri,
      headers: ResonanseApiClient.webSocketHandshakeHeaders(),
    );
    _channel = channel;
    isConnected = false;

    // Слушаем сообщения ДО отправки join — чтобы не потерять sync/roomState.
    _wsSubscription = channel.stream.listen(
      (dynamic payload) =>
          _enqueueWebSocketPayload(payload, connectionGeneration),
      onError: (Object error) {
        if (connectionGeneration != _connectionGeneration) return;
        _log('WebSocket error: $error');
        _handleSocketDisconnect(connectionGeneration);
      },
      onDone: () {
        if (connectionGeneration != _connectionGeneration) return;
        _log('WebSocket closed');
        _handleSocketDisconnect(connectionGeneration);
      },
    );

    // Отправляем join ПОСЛЕ подписки на stream
    _send(<String, dynamic>{
      'type': 'join',
      'roomId': activeRoomId,
      'userId': _userId,
      'username': _username,
      'nickname': _nickname,
      if (_roomPassword != null && _roomPassword!.isNotEmpty)
        'password': _roomPassword,
    });

    // Запускаем heartbeat watchdog
    _startHeartbeatWatchdog();

    notifyListeners();
    return true;
  }

  void _enqueueWebSocketPayload(dynamic payload, int connectionGeneration) {
    _messageQueue = _messageQueue
        .then<void>((_) async {
          if (connectionGeneration != _connectionGeneration || _isLeavingRoom) {
            return;
          }
          if (payload is! String) {
            _log('ignored non-text WebSocket payload');
            return;
          }

          Map<String, dynamic> data;
          try {
            final dynamic decoded = jsonDecode(payload);
            if (decoded is! Map) {
              _log('ignored non-object WebSocket payload');
              return;
            }
            data = Map<String, dynamic>.from(decoded);
          } catch (e) {
            _log('ignored malformed WebSocket payload: $e');
            return;
          }

          _touchHeartbeat();
          final String type = data['type']?.toString() ?? '';
          _log('recv type=$type');
          if (type == 'ping') {
            _send(<String, dynamic>{
              'type': 'pong',
              if (data['probeId'] != null) 'probeId': data['probeId'],
            });
            return;
          }

          await _handleMessage(type, data, connectionGeneration);
        })
        .catchError((Object error, StackTrace stackTrace) {
          _log('WebSocket message error: $error');
        });
  }

  void _handleSocketDisconnect(int connectionGeneration) {
    if (connectionGeneration != _connectionGeneration) return;
    isConnected = false;
    notifyListeners();

    if (_joinCompleter?.isCompleted == false) {
      _joinCompleter?.complete(false);
    }

    if (_isLeavingRoom || activeRoomId == null || _userId == null) {
      return;
    }

    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_lifecycleClosed || _reconnectTimer?.isActive == true) return;

    _reconnectAttempts += 1;
    final double jitter = _reconnectJitter?.call() ?? 0.5;
    final Duration delay = reconnectDelaySecondsForTesting(
      attempt: _reconnectAttempts,
      jitter: jitter,
    );
    _log(
      'schedule reconnect in ${delay.inMilliseconds}ms (attempt $_reconnectAttempts)',
    );

    _reconnectTimer = Timer(delay, () async {
      // The timer has fired; clear the guard before awaiting connect. A
      // disconnect during that await must be able to schedule the next retry.
      _reconnectTimer = null;
      if (_isLeavingRoom || activeRoomId == null || _userId == null) return;

      try {
        final bool connectionStarted = await _connectWs();
        if (!connectionStarted) _scheduleReconnect();
      } catch (e) {
        _log('reconnect failed: $e');
        _scheduleReconnect();
      }
    });
  }

  Future<void> _handleMessage(
    String type,
    Map<String, dynamic> data,
    int connectionGeneration,
  ) async {
    switch (type) {
      case 'joinRejected':
        final String reason = data['reason']?.toString() ?? 'unknown';
        lastError = _joinRejectedMessage(reason);
        if (_joinCompleter?.isCompleted == false) {
          _joinCompleter?.complete(false);
        }
        _log('Join rejected: $reason');
        await leaveRoom();
        break;

      case 'joinAccepted':
        final String acceptedRoomId = data['roomId']?.toString() ?? '';
        if (acceptedRoomId != activeRoomId) {
          lastError = 'Сервер подтвердил другую комнату.';
          if (_joinCompleter?.isCompleted == false) {
            _joinCompleter?.complete(false);
          }
          await leaveRoom();
          break;
        }
        isConnected = true;
        _reconnectAttempts = 0;
        if (_joinCompleter?.isCompleted == false) {
          _joinCompleter?.complete(true);
        }
        notifyListeners();
        break;

      case 'error':
        lastError = data['message']?.toString() ?? 'Ошибка комнаты';
        _clearPendingPlaybackCommand();
        _log('Server error: $lastError');
        notifyListeners();
        break;

      case 'roomCredentials':
        final String refreshedToken =
            data['uploadToken']?.toString().trim() ?? '';
        uploadToken = refreshedToken.isEmpty ? null : refreshedToken;
        if (refreshedToken.isNotEmpty &&
            _uploadTokenCompleter?.isCompleted == false) {
          _uploadTokenCompleter?.complete(refreshedToken);
        }
        _reconnectAttempts = 0;
        notifyListeners();
        break;

      case 'roomClosed':
        _log('Room closed: ${data['reason']}');
        await leaveRoom();
        break;

      case 'leaderChanged':
        final String oldLeaderId = data['oldLeaderId']?.toString() ?? '';
        final String newLeaderId = data['newLeaderId']?.toString() ?? '';
        leaderId = newLeaderId;
        if (!isRoomLeader) _clearPendingPlaybackCommand();
        _log('Leader changed: $oldLeaderId -> $newLeaderId');
        notifyListeners();
        break;

      case 'play':
        if (!_acceptRoomVersions(data)) break;
        final String trackUrl = data['trackUrl']?.toString() ?? '';
        if (trackUrl.isNotEmpty) {
          _applyTrackMetadata(data, trackUrl);
          currentTrackUrl = trackUrl;
          await _syncPlaybackFromRoom(
            trackUrl: trackUrl,
            shouldPlay: true,
            targetPosition: _targetPositionFromPayload(data, isPlaying: true),
            connectionGeneration: connectionGeneration,
          );
        }
        break;

      case 'pause':
        if (!_acceptRoomVersions(data)) break;
        if (!isPlaybackSuppressed) {
          await _seekToRoomPosition(
            _targetPositionFromPayload(data, isPlaying: false),
          );
        }
        if (!_isCurrentConnection(connectionGeneration)) break;
        await _audioPlayer.pause();
        if (!_isCurrentConnection(connectionGeneration)) break;
        if (!_awaitingRequestedSync) {
          isLocallyInSync = !isPlaybackSuppressed;
        }
        _confirmPlaybackState(false);
        break;

      case 'seek':
        if (!_acceptRoomVersions(data)) break;
        final bool shouldPlay = data['isPlaying'] as bool? ?? isPlaying;
        if (isPlaybackSuppressed) {
          isLocallyInSync = false;
          _confirmPlaybackState(shouldPlay);
          break;
        }
        await _seekToRoomPosition(
          _targetPositionFromPayload(data, isPlaying: shouldPlay),
        );
        if (!_isCurrentConnection(connectionGeneration)) break;
        if (shouldPlay && !_audioPlayer.playing) {
          await AudioPlayerService.instance.play(restartIfCompleted: false);
          if (!_isCurrentConnection(connectionGeneration)) break;
        }
        if (!_awaitingRequestedSync) isLocallyInSync = true;
        _confirmPlaybackState(shouldPlay);
        break;

      case 'chat':
        if (_replaceMessages(<ChatMessage>[
          ...messages,
          _chatMessageFromJson(data),
        ])) {
          notifyListeners();
        }
        break;

      case 'chatHistory':
        final List<dynamic> history =
            data['messages'] as List<dynamic>? ?? <dynamic>[];
        final List<ChatMessage> historyMessages = history
            .whereType<Map<String, dynamic>>()
            .map(_chatMessageFromJson)
            .toList();
        final List<ChatMessage> boundedHistory = _boundedUniqueMessages(
          historyMessages,
        );
        final DateTime? latestHistoryTimestamp = boundedHistory.isEmpty
            ? null
            : boundedHistory.last.timestamp;
        final Iterable<ChatMessage> liveTail = latestHistoryTimestamp == null
            ? const <ChatMessage>[]
            : messages.where(
                (ChatMessage message) =>
                    !message.timestamp.isBefore(latestHistoryTimestamp),
              );
        if (_replaceMessages(<ChatMessage>[...boundedHistory, ...liveTail])) {
          notifyListeners();
        }
        break;

      case 'sync':
        final Map<String, dynamic> state = Map<String, dynamic>.from(
          data['state'] as Map<dynamic, dynamic>? ?? <dynamic, dynamic>{},
        );
        if (!_acceptRoomVersions(state)) break;
        final bool shouldPlay = state['isPlaying'] as bool? ?? false;
        final bool requestedResponse = data['reason'] == 'requested';
        final bool mayConfirmLocalSync =
            !_awaitingRequestedSync || requestedResponse;
        final String syncedTrackUrl = state['currentTrack']?.toString() ?? '';

        if (syncedTrackUrl.isNotEmpty) {
          _applyTrackMetadata(state, syncedTrackUrl);
          currentTrackUrl = syncedTrackUrl;
          await _syncPlaybackFromRoom(
            trackUrl: syncedTrackUrl,
            shouldPlay: shouldPlay,
            targetPosition: _targetPositionFromPayload(
              state,
              isPlaying: shouldPlay,
              rootPayload: data,
            ),
            connectionGeneration: connectionGeneration,
            confirmLocalSync: mayConfirmLocalSync,
          );
          if (requestedResponse && isLocallyInSync) {
            _awaitingRequestedSync = false;
          }
        } else if (!shouldPlay) {
          if (!isPlaybackSuppressed) await _audioPlayer.pause();
          if (!_isCurrentConnection(connectionGeneration)) break;
          if (mayConfirmLocalSync) {
            isLocallyInSync = !isPlaybackSuppressed;
            if (requestedResponse && isLocallyInSync) {
              _awaitingRequestedSync = false;
            }
          }
          _confirmPlaybackState(false);
        }
        break;

      case 'roomState':
        final List<dynamic> users =
            data['users'] as List<dynamic>? ?? <dynamic>[];
        participants = users.map((dynamic u) => u.toString()).toList();
        final List<dynamic> profiles =
            data['usersWithProfiles'] as List<dynamic>? ?? <dynamic>[];
        participantProfiles = profiles
            .whereType<Map<String, dynamic>>()
            .map(
              (Map<String, dynamic> profile) => RoomParticipant(
                userId: profile['userId']?.toString() ?? '',
                username: profile['username']?.toString(),
                nickname: profile['nickname']?.toString(),
              ),
            )
            .where(
              (RoomParticipant participant) => participant.userId.isNotEmpty,
            )
            .toList();
        if (participantProfiles.isEmpty) {
          participantProfiles = participants
              .map((String userId) => RoomParticipant(userId: userId))
              .toList();
        }
        leaderId = data['leaderId']?.toString();
        ownerId = data['ownerId']?.toString();
        final String receivedOwnerNickname =
            data['ownerNickname']?.toString().trim() ?? '';
        ownerNickname = receivedOwnerNickname.isEmpty
            ? _participantDisplayName(ownerId)
            : receivedOwnerNickname;
        _participantsRevision += 1;
        notifyListeners();
        break;

      case 'profileUpdate':
        final String updatedUserId = data['userId']?.toString() ?? '';
        if (updatedUserId.isEmpty) break;
        participantProfiles = participantProfiles
            .map(
              (RoomParticipant participant) =>
                  participant.userId == updatedUserId
                  ? RoomParticipant(
                      userId: participant.userId,
                      username:
                          data['username']?.toString() ?? participant.username,
                      nickname:
                          data['nickname']?.toString() ?? participant.nickname,
                    )
                  : participant,
            )
            .toList();
        if (updatedUserId == ownerId) {
          final String updatedNickname =
              data['nickname']?.toString().trim() ?? '';
          if (updatedNickname.isNotEmpty) ownerNickname = updatedNickname;
        }
        _participantsRevision += 1;
        notifyListeners();
        break;

      case 'track':
        if (!_acceptRoomVersions(data)) break;
        final String trackUrl = data['trackUrl']?.toString() ?? '';
        if (trackUrl.isNotEmpty) {
          _applyTrackMetadata(data, trackUrl);
          currentTrackUrl = trackUrl;
          await _syncPlaybackFromRoom(
            trackUrl: trackUrl,
            shouldPlay: isPlaying,
            targetPosition: _targetPositionFromPayload(
              data,
              isPlaying: isPlaying,
            ),
            connectionGeneration: connectionGeneration,
          );
        }
        break;
    }
  }

  bool _acceptRoomVersions(Map<String, dynamic> data) {
    final int? stateVersion = (data['stateVersion'] as num?)?.round();
    final int? trackVersion = (data['trackVersion'] as num?)?.round();
    final int? playbackVersion = (data['playbackVersion'] as num?)?.round();

    if (stateVersion != null && stateVersion < _lastStateVersion) {
      _log('stale state ignored: $stateVersion < $_lastStateVersion');
      return false;
    }
    if (trackVersion != null && trackVersion < _lastTrackVersion) {
      _log('stale track ignored: $trackVersion < $_lastTrackVersion');
      return false;
    }
    if (playbackVersion != null && playbackVersion < _lastPlaybackVersion) {
      _log('stale playback ignored: $playbackVersion < $_lastPlaybackVersion');
      return false;
    }

    if (stateVersion != null) _lastStateVersion = stateVersion;
    if (trackVersion != null) _lastTrackVersion = trackVersion;
    if (playbackVersion != null) _lastPlaybackVersion = playbackVersion;
    return true;
  }

  ChatMessage _chatMessageFromJson(Map<String, dynamic> data) {
    return ChatMessage(
      userId: (data['userId'] ?? data['user_id'] ?? 'unknown').toString(),
      text: data['text']?.toString() ?? '',
      timestamp:
          DateTime.tryParse(data['timestamp']?.toString() ?? '') ??
          DateTime.now(),
      username: data['username']?.toString(),
      nickname: data['nickname']?.toString(),
      messageId: (data['messageId'] ?? data['message_id']) is num
          ? ((data['messageId'] ?? data['message_id']) as num).round()
          : null,
    );
  }

  bool _replaceMessages(Iterable<ChatMessage> candidates) {
    final List<ChatMessage> nextMessages = _boundedUniqueMessages(candidates);
    if (_sameMessageSequence(messages, nextMessages)) return false;
    messages = nextMessages;
    _messagesRevision += 1;
    return true;
  }

  List<ChatMessage> _boundedUniqueMessages(Iterable<ChatMessage> candidates) {
    final List<({int order, ChatMessage message})> ordered = candidates
        .toList(growable: false)
        .indexed
        .map(((int, ChatMessage) entry) => (order: entry.$1, message: entry.$2))
        .toList();
    ordered.sort((left, right) {
      final int timestampOrder = left.message.timestamp.compareTo(
        right.message.timestamp,
      );
      return timestampOrder != 0
          ? timestampOrder
          : left.order.compareTo(right.order);
    });

    final Set<String> seen = <String>{};
    final List<ChatMessage> unique = <ChatMessage>[];
    for (final ({int order, ChatMessage message}) entry in ordered) {
      if (seen.add(_messageIdentity(entry.message))) {
        unique.add(entry.message);
      }
    }
    if (unique.length <= maxChatMessages) return unique;
    return unique.sublist(unique.length - maxChatMessages);
  }

  bool _sameMessageSequence(List<ChatMessage> current, List<ChatMessage> next) {
    if (current.length != next.length) return false;
    for (var index = 0; index < current.length; index += 1) {
      if (_messageIdentity(current[index]) != _messageIdentity(next[index])) {
        return false;
      }
    }
    return true;
  }

  String _messageIdentity(ChatMessage message) => message.identity;

  @visibleForTesting
  Future<void> handleMessageForTesting(
    String type,
    Map<String, dynamic> data,
  ) => _handleMessage(type, data, _connectionGeneration);

  String? _participantDisplayName(String? userId) {
    if (userId == null || userId.isEmpty) return null;
    for (final RoomParticipant participant in participantProfiles) {
      if (participant.userId == userId) return participant.displayName;
    }
    return null;
  }

  String _joinRejectedMessage(String reason) {
    switch (reason) {
      case 'invalid_password':
        return 'Неверный пароль комнаты';
      case 'room_full':
        return 'Комната заполнена';
      case 'already_in_room':
        return 'Вы уже находитесь в другой комнате';
      case 'room_not_found':
        return 'Комната не найдена';
      default:
        return 'Не удалось войти в комнату';
    }
  }

  Duration _targetPositionFromPayload(
    Map<String, dynamic> payload, {
    required bool isPlaying,
    Map<String, dynamic>? rootPayload,
  }) {
    final int positionMs = (payload['position'] as num?)?.round() ?? 0;
    final int? rttMs = ((rootPayload ?? payload)['rtt'] as num?)?.round();
    int compensatedMs = positionMs;

    // Позиция вычислена сервером непосредственно перед отправкой. Добавляем
    // только оценку пути server -> client, не сравнивая несинхронные часы.
    if (isPlaying && rttMs != null && rttMs > 0) {
      compensatedMs += rttMs ~/ 2;
    }

    return Duration(milliseconds: compensatedMs.clamp(0, 1 << 31).toInt());
  }

  Future<void> _seekToRoomPosition(Duration targetPosition) async {
    final Duration current = _audioPlayer.position;
    final int driftMs = (current - targetPosition).inMilliseconds.abs();
    if (driftMs > 500) {
      await _audioPlayer.seek(targetPosition);
    }
  }

  Future<void> _syncPlaybackFromRoom({
    required String trackUrl,
    required bool shouldPlay,
    required Duration targetPosition,
    required int connectionGeneration,
    bool confirmLocalSync = false,
  }) async {
    if (shouldPlay && AudioPlayerService.instance.roomPlaybackSuppressed) {
      if (_audioPlayer.playing) await _audioPlayer.pause();
      if (!_isCurrentConnection(connectionGeneration)) return;
      isLocallyInSync = false;
      _confirmPlaybackState(true);
      return;
    }

    final bool loaded = await _ensureTrackLoaded(trackUrl);
    if (!loaded || !_isCurrentConnection(connectionGeneration)) return;

    try {
      await _seekToRoomPosition(targetPosition);
      if (!_isCurrentConnection(connectionGeneration)) return;
      if (shouldPlay) {
        await AudioPlayerService.instance.play(restartIfCompleted: false);
      } else {
        await _audioPlayer.pause();
      }
      if (!_isCurrentConnection(connectionGeneration)) return;
      if (!_awaitingRequestedSync || confirmLocalSync) {
        isLocallyInSync = true;
      }
      _confirmPlaybackState(shouldPlay);
    } catch (e) {
      isLocallyInSync = false;
      notifyListeners();
      _log('sync playback error: $e');
    }
  }

  Future<bool> _ensureTrackLoaded(String trackUrl) async {
    if (_loadedRoomTrackUrl == trackUrl) {
      return true;
    }

    try {
      _playlistEndSent = false;
      final bool loaded = await AudioPlayerService.instance.loadRoomAudioSource(
        AudioSource.uri(
          Uri.parse(trackUrl),
          tag: roomMediaItem(
            revision: ++_roomMediaItemRevision,
            title: trackLabelFromUrl(trackUrl),
          ),
        ),
      );
      if (loaded) _loadedRoomTrackUrl = trackUrl;
      return loaded;
    } catch (e) {
      _log('setAudioSource error: $e');
      return false;
    }
  }

  bool play(String trackUrl) {
    if (!canControlRoom) return false;

    _setPendingPlaybackTarget(true);
    if (currentTrackUrl != trackUrl) {
      _resetPlaybackProgress();
    }
    currentTrackUrl = trackUrl;
    _playlistEndSent = false;
    AudioPlayerService.instance.allowRoomPlayback();
    _send(<String, dynamic>{
      'type': 'play',
      'trackUrl': trackUrl,
      'trackTitle': currentTrackTitle,
      'trackArtist': currentTrackArtist,
    });
    notifyListeners();
    return true;
  }

  bool publishRoomTrack({
    required String trackUrl,
    required String title,
    required String artist,
    String? artworkPath,
  }) {
    final PendingRoomTrack track = PendingRoomTrack(
      url: trackUrl,
      title: title,
      artist: artist,
      artworkPath: artworkPath,
    );
    if (!canControlRoom) {
      pendingRoomTrack = track;
      notifyListeners();
      return false;
    }

    pendingRoomTrack = null;
    currentTrackTitle = track.title;
    currentTrackArtist = track.artist;
    currentTrackArtworkPath = track.artworkPath;
    return play(track.url);
  }

  bool retryPendingRoomTrack() {
    final PendingRoomTrack? track = pendingRoomTrack;
    if (track == null) return false;
    return publishRoomTrack(
      trackUrl: track.url,
      title: track.title,
      artist: track.artist,
      artworkPath: track.artworkPath,
    );
  }

  void setTrackMetadata({
    required String title,
    required String artist,
    String? artworkPath,
  }) {
    currentTrackTitle = title;
    currentTrackArtist = artist;
    currentTrackArtworkPath = artworkPath;
    notifyListeners();
  }

  void pause() {
    if (activeRoomId == null || !isConnected || !isRoomLeader) return;

    _setPendingPlaybackTarget(false);
    _send(<String, dynamic>{'type': 'pause'});
  }

  void togglePlayback() {
    if (activeRoomId == null || !isConnected || !isRoomLeader) return;
    if (displayIsPlaying) {
      pause();
    } else if (currentTrackUrl != null) {
      play(currentTrackUrl!);
    }
  }

  void _setPendingPlaybackTarget(bool target) {
    _pendingPlaybackTarget = target;
    _playbackCommandTimer?.cancel();
    _playbackCommandTimer = Timer(const Duration(seconds: 3), () {
      _pendingPlaybackTarget = null;
      requestSync();
      notifyListeners();
    });
    notifyListeners();
  }

  void _confirmPlaybackState(bool playing) {
    isPlaying = playing;
    if (_pendingPlaybackTarget == playing) {
      _clearPendingPlaybackCommand();
    }
    notifyListeners();
  }

  void _clearPendingPlaybackCommand() {
    _playbackCommandTimer?.cancel();
    _playbackCommandTimer = null;
    _pendingPlaybackTarget = null;
  }

  void seekRoom(Duration position) {
    if (activeRoomId == null || !isConnected || !isRoomLeader) return;

    _send(<String, dynamic>{
      'type': 'seek',
      'position': position.inMilliseconds,
    });
  }

  void transferLeadership(String targetUserId) {
    if (!hasActiveRoom || !isConnected || !isRoomLeader) return;
    if (targetUserId.isEmpty || targetUserId == leaderId) return;
    if (!participants.contains(targetUserId)) return;
    _send(<String, dynamic>{
      'type': 'transferLeadership',
      'targetUserId': targetUserId,
    });
  }

  bool sendMessage(String text) {
    final String cleaned = text.trim();
    if (cleaned.isEmpty || cleaned.length > 1000) return false;
    if (activeRoomId == null || _userId == null || !isConnected) return false;

    _send(<String, dynamic>{'type': 'chat', 'text': cleaned});
    return true;
  }

  Future<bool> blockParticipant(String userId) async {
    final String target = userId.trim();
    if (target.isEmpty || target == _userId) return false;
    try {
      final response = await ResonanseApiClient.postJson(
        '/moderation/blocks/${Uri.encodeComponent(target)}',
        const <String, dynamic>{},
        method: 'PUT',
      );
      if (response.statusCode != 204) {
        lastError = _moderationError(
          response.body,
          'Не удалось заблокировать пользователя',
        );
        notifyListeners();
        return false;
      }
      final int previousLength = messages.length;
      messages = messages
          .where((ChatMessage message) => message.userId != target)
          .toList();
      if (messages.length != previousLength) _messagesRevision += 1;
      lastError = null;
      notifyListeners();
      return true;
    } catch (_) {
      lastError = 'Не удалось связаться с модерацией';
      notifyListeners();
      return false;
    }
  }

  Future<bool> unblockParticipant(String userId) async {
    final String target = userId.trim();
    if (target.isEmpty || target == _userId) return false;
    try {
      final response = await ResonanseApiClient.postJson(
        '/moderation/blocks/${Uri.encodeComponent(target)}',
        const <String, dynamic>{},
        method: 'DELETE',
      );
      if (response.statusCode == 204) {
        lastError = null;
        notifyListeners();
        return true;
      }
      lastError = _moderationError(
        response.body,
        'Не удалось снять блокировку',
      );
      notifyListeners();
      return false;
    } catch (_) {
      lastError = 'Не удалось связаться с модерацией';
      notifyListeners();
      return false;
    }
  }

  Future<bool> reportParticipant(
    String userId, {
    required String category,
    String? comment,
    ChatMessage? message,
  }) async {
    final String target = userId.trim();
    if (target.isEmpty || target == _userId) return false;
    try {
      final response = await ResonanseApiClient.postJson(
        '/moderation/reports',
        <String, dynamic>{
          'reportedUserId': target,
          if (activeRoomId != null) 'roomId': activeRoomId,
          if (message?.messageId != null) 'messageId': message!.messageId,
          'category': category,
          if (comment?.trim().isNotEmpty ?? false) 'comment': comment!.trim(),
        },
      );
      if (response.statusCode != 201) {
        lastError = _moderationError(
          response.body,
          'Не удалось отправить жалобу',
        );
        notifyListeners();
        return false;
      }
      lastError = null;
      notifyListeners();
      return true;
    } catch (_) {
      lastError = 'Не удалось связаться с модерацией';
      notifyListeners();
      return false;
    }
  }

  String _moderationError(String body, String fallback) {
    try {
      final dynamic decoded = jsonDecode(body);
      if (decoded is Map) {
        final String message = decoded['error']?.toString().trim() ?? '';
        if (message.isNotEmpty) return message;
      }
    } catch (_) {
      // Use the stable local fallback for malformed server errors.
    }
    return fallback;
  }

  void requestSync({bool requireAcknowledgement = false}) {
    if (activeRoomId == null) return;

    if (requireAcknowledgement) {
      _awaitingRequestedSync = true;
      isLocallyInSync = false;
    }
    _send(<String, dynamic>{'type': 'sync'});
  }

  Future<String> refreshUploadToken() {
    if (_lifecycleClosed) {
      return Future<String>.error(StateError('Контроллер комнаты закрыт'));
    }
    if (!hasActiveRoom || !isConnected) {
      return Future<String>.error(StateError('Нет подключения к комнате'));
    }
    if (!isRoomLeader) {
      return Future<String>.error(
        StateError('Только лидер комнаты может загружать треки'),
      );
    }

    final Completer<String>? activeRefresh = _uploadTokenCompleter;
    if (activeRefresh != null && !activeRefresh.isCompleted) {
      return activeRefresh.future;
    }

    final Completer<String> completer = Completer<String>();
    _uploadTokenCompleter = completer;
    _send(<String, dynamic>{'type': 'requestUploadToken'});
    return completer.future
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw TimeoutException(
            'Сервер не обновил разрешение на загрузку',
          ),
        )
        .whenComplete(() {
          if (identical(_uploadTokenCompleter, completer)) {
            _uploadTokenCompleter = null;
          }
        });
  }

  void resumeRoomPlayback() {
    if (activeRoomId == null) return;
    AudioPlayerService.instance.allowRoomPlayback();
    isLocallyInSync = false;
    requestSync(requireAcknowledgement: true);
    notifyListeners();
  }

  Future<void> pauseRoomPlaybackLocally() async {
    if (activeRoomId == null) return;
    await AudioPlayerService.instance.suppressRoomPlayback();
    isLocallyInSync = false;
    notifyListeners();
  }

  Future<void> leaveRoom() {
    if (_lifecycleClosed) {
      return _shutdownFuture ?? Future<void>.value();
    }
    final Future<void>? currentLeave = _leaveFuture;
    if (currentLeave != null) return currentLeave;

    late final Future<void> operation;
    operation = _leaveRoomInternal().whenComplete(() {
      if (identical(_leaveFuture, operation)) _leaveFuture = null;
    });
    _leaveFuture = operation;
    return operation;
  }

  Future<void> _leaveRoomInternal() async {
    _log('leaving room');
    _isLeavingRoom = true;
    _connectionGeneration += 1;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;

    // Закрываем WebSocket
    _heartbeatWatchdog?.cancel();
    _heartbeatWatchdog = null;
    _clearPendingPlaybackCommand();
    if (_uploadTokenCompleter?.isCompleted == false) {
      _uploadTokenCompleter?.completeError(StateError('Комната была закрыта'));
    }
    _uploadTokenCompleter = null;

    if (_joinCompleter?.isCompleted == false) {
      _joinCompleter?.complete(false);
    }
    _joinCompleter = null;

    try {
      try {
        await _wsSubscription?.cancel();
      } catch (error) {
        _log('websocket subscription cleanup failed: $error');
      } finally {
        _wsSubscription = null;
      }

      try {
        await _channel?.sink.close();
      } catch (error) {
        _log('websocket close failed: $error');
      } finally {
        _channel = null;
      }

      // Останавливаем комнатный источник и восстанавливаем приостановленный
      // локальный трек, если он был выбран до входа в комнату.
      try {
        await _leaveRoomMode();
      } catch (error) {
        lastError = 'Не удалось восстановить локальное воспроизведение';
        _log('audio restore failed while leaving: $error');
      }
    } finally {
      // Controller state must be closed even if WebSocket/audio cleanup fails.
      activeRoomId = null;
      activeRoomName = null;
      _userId = null;
      _username = null;
      _nickname = null;
      _roomPassword = null;
      isConnected = false;
      isPlaying = false;
      _playlistEndSent = false;
      currentTrackUrl = null;
      _loadedRoomTrackUrl = null;
      _resetPlaybackProgress();
      currentTrackTitle = null;
      currentTrackArtist = null;
      currentTrackArtworkPath = null;
      uploadToken = null;
      pendingRoomTrack = null;
      messages = <ChatMessage>[];
      participants = <String>[];
      participantProfiles = <RoomParticipant>[];
      _messagesRevision += 1;
      _participantsRevision += 1;
      leaderId = null;
      ownerId = null;
      ownerNickname = null;
      isLocallyInSync = true;
      _lastStateVersion = -1;
      _lastTrackVersion = -1;
      _lastPlaybackVersion = -1;
      _awaitingRequestedSync = false;
      _isLeavingRoom = _lifecycleClosed;
      notifyListeners();
    }
  }

  void _send(Map<String, dynamic> data) {
    if (_channel == null) return;

    try {
      _channel!.sink.add(jsonEncode(data));
      _log('send type=${data['type']}');
    } catch (e) {
      _log('send error: $e');
    }
  }

  bool _isCurrentConnection(int connectionGeneration) {
    return connectionGeneration == _connectionGeneration &&
        !_isLeavingRoom &&
        activeRoomId != null;
  }

  void _applyTrackMetadata(Map<String, dynamic> data, String trackUrl) {
    final bool trackChanged = currentTrackUrl != trackUrl;
    if (data.containsKey('trackTitle')) {
      final String title = data['trackTitle']?.toString().trim() ?? '';
      currentTrackTitle = title.isEmpty ? null : title;
    }
    if (data.containsKey('trackArtist')) {
      final String artist = data['trackArtist']?.toString().trim() ?? '';
      currentTrackArtist = artist.isEmpty ? null : artist;
    }
    if (trackChanged) {
      _resetPlaybackProgress();
      currentTrackArtworkPath = null;
    }
  }

  void _resetPlaybackProgress() {
    currentPosition = Duration.zero;
    currentDuration = null;
    if (!_playbackProgressDisposed) {
      _playbackProgress.value = (
        position: currentPosition,
        duration: currentDuration,
      );
    }
  }

  void _touchHeartbeat() {
    _heartbeatWatchdog?.cancel();
    _startHeartbeatWatchdog();
  }

  void _startHeartbeatWatchdog() {
    if (_lifecycleClosed) return;
    _heartbeatWatchdog = Timer(const Duration(seconds: 120), () {
      _log('heartbeat timeout');
      leaveRoom();
    });
  }

  void _log(String message) {
    assert(() {
      debugPrint(
        '[RoomController][room=$activeRoomId][user=$_userId] $message',
      );
      return true;
    }());
  }

  /// Permanently closes this controller and waits for every owned asynchronous
  /// resource to finish cleanup. The owner should await this before removing
  /// the controller from the widget tree whenever the lifecycle permits it.
  Future<void> shutdown() {
    final Future<void>? currentShutdown = _shutdownFuture;
    if (currentShutdown != null) return currentShutdown;

    _lifecycleClosed = true;
    _isLeavingRoom = true;
    _joinRunId += 1;
    _connectionGeneration += 1;
    _cancelLifecycleTimers();
    _completePendingOperations('Контроллер комнаты закрыт');

    // Detach listeners synchronously. This makes a following synchronous
    // dispose safe even while subscription cleanup is still in progress.
    final StreamSubscription<PlayerState>? playerStateSubscription =
        _playerStateSubscription;
    final StreamSubscription<Duration>? positionSubscription =
        _positionSubscription;
    final StreamSubscription<Duration?>? durationSubscription =
        _durationSubscription;
    _playerStateSubscription = null;
    _positionSubscription = null;
    _durationSubscription = null;
    _removeSuppressionListener();

    final List<Future<void>> controllerCleanup = <Future<void>>[
      _cancelSubscription(playerStateSubscription, 'player state'),
      _cancelSubscription(positionSubscription, 'player position'),
      _cancelSubscription(durationSubscription, 'player duration'),
    ];
    final Future<void> operation = _shutdownInternal(
      currentLeave: _leaveFuture,
      controllerCleanup: controllerCleanup,
    );
    _shutdownFuture = operation;
    return operation;
  }

  Future<void> _shutdownInternal({
    required Future<void>? currentLeave,
    required List<Future<void>> controllerCleanup,
  }) async {
    try {
      if (currentLeave != null) {
        await currentLeave;
      } else {
        await _leaveRoomInternal();
      }
    } catch (error) {
      _log('room shutdown failed: $error');
    }
    await Future.wait(controllerCleanup);
  }

  void _cancelLifecycleTimers() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _heartbeatWatchdog?.cancel();
    _heartbeatWatchdog = null;
    _playbackCommandTimer?.cancel();
    _playbackCommandTimer = null;
    _pendingPlaybackTarget = null;
  }

  void _completePendingOperations(String reason) {
    if (_joinCompleter?.isCompleted == false) {
      _joinCompleter?.complete(false);
    }
    _joinCompleter = null;
    if (_uploadTokenCompleter?.isCompleted == false) {
      _uploadTokenCompleter?.completeError(StateError(reason));
    }
    _uploadTokenCompleter = null;
  }

  Future<void> _cancelSubscription(
    StreamSubscription<dynamic>? subscription,
    String label,
  ) async {
    if (subscription == null) return;
    try {
      await subscription.cancel();
    } catch (error) {
      _log('$label subscription cleanup failed: $error');
    }
  }

  void _removeSuppressionListener() {
    if (!_suppressionListenerAttached) return;
    _suppressionListenerAttached = false;
    AudioPlayerService.instance.roomPlaybackSuppression.removeListener(
      _handleRoomPlaybackSuppression,
    );
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    final Future<void> cleanup = shutdown();
    unawaited(
      cleanup.catchError((Object error, StackTrace stackTrace) {
        _log('unawaited room disposal cleanup failed: $error');
      }),
    );
    if (!_playbackProgressDisposed) {
      _playbackProgressDisposed = true;
      _playbackProgress.dispose();
    }
    super.dispose();
  }
}
