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

class ChatMessage {
  ChatMessage({
    required this.userId,
    required this.text,
    required this.timestamp,
    this.username,
    this.nickname,
  });

  final String userId;
  final String text;
  final DateTime timestamp;
  final String? username;
  final String? nickname;
}

class RoomController extends ChangeNotifier {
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
  Completer<bool>? _joinCompleter;
  int _joinRunId = 0;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  bool _isLeavingRoom = false;
  bool isConnected = false;
  bool isConnecting = false;

  // Плеер
  final AudioPlayer _audioPlayer = AudioPlayerService.instance.player;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  bool isPlaying = false;
  String? currentTrackUrl;
  Duration currentPosition = Duration.zero;
  Duration? currentDuration;

  // Метаданные текущего трека
  String? currentTrackTitle;
  String? currentTrackArtist;
  String? currentTrackArtworkPath;
  String? uploadToken;

  // Чат
  List<ChatMessage> messages = [];

  int _lastStateVersion = -1;
  int _lastTrackVersion = -1;
  int _lastPlaybackVersion = -1;

  // Состояние комнаты
  List<String> participants = [];
  String? leaderId;
  bool isLocallyInSync = true;

  // Heartbeat
  Timer? _heartbeatWatchdog;

  bool get hasActiveRoom => activeRoomId != null;
  bool get isRoomLeader {
    if (leaderId != null && leaderId!.isNotEmpty) {
      return leaderId == _userId;
    }
    if (participants.isNotEmpty) {
      return participants.first == _userId;
    }
    return true;
  }

  RoomController() {
    // Подписываемся на состояние плеера
    _playerStateSubscription = _audioPlayer.playerStateStream.listen((PlayerState state) {
      if (isPlaying != state.playing) {
        isPlaying = state.playing;
        notifyListeners();
      }
    });

    // Подписываемся на позицию
    _positionSubscription = _audioPlayer.positionStream.listen((Duration position) {
      currentPosition = position;
      notifyListeners();
    });

    // Подписываемся на длительность
    _durationSubscription = _audioPlayer.durationStream.listen((Duration? duration) {
      currentDuration = duration;
      notifyListeners();
    });
  }

  Future<void> joinRoom({
    required String roomId,
    required String roomName,
    required String userId,
    required String username,
    required String nickname,
    String? password,
  }) async {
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
    AudioPlayerService.instance.enterRoomMode();

    activeRoomName = roomName;
    _userId = userId;
    _username = username;
    _nickname = nickname;
    _roomPassword = password;
    lastError = null;

    notifyListeners();

    _joinCompleter = Completer<bool>();

    // Подключаемся к WebSocket
    await _connectWs();

    final bool joined = await _joinCompleter!.future.timeout(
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

  Future<void> _connectWs() async {
    if (activeRoomId == null || _userId == null) {
      return;
    }

    // На dev-сборках можем не передавать API_BASE_URL/WS_URL руками.
    // Тогда сначала пытаемся автоматически найти локальный сервер и "прибить" wsUrl.
    await ResonanseApiClient.ensureResolved();

    if (wsUrl.isEmpty) {
      lastError = 'Не настроен адрес WebSocket (wsUrl). Запусти сервер на порту 444 и проверь сеть.';
      return;
    }

    _log('connecting to $wsUrl');

    await _wsSubscription?.cancel();
    _wsSubscription = null;
    await _channel?.sink.close();
    _channel = null;

    final String? ticket = await AuthService.instance.createWebSocketTicket();
    if (ticket == null) {
      lastError = 'Не удалось авторизовать WebSocket-соединение.';
      notifyListeners();
      return;
    }
    final Uri wsUri = Uri.parse(wsUrl);
    final Uri authenticatedUri = wsUri.replace(
      queryParameters: <String, String>{...wsUri.queryParameters, 'ticket': ticket},
    );

    final WebSocketChannel channel = IOWebSocketChannel.connect(
      authenticatedUri,
      headers: ResonanseApiClient.baseHeaders(),
    );
    _channel = channel;
    isConnected = false;

    // Слушаем сообщения ДО отправки join — чтобы не потерять sync/roomState.
    _wsSubscription = channel.stream.listen(
      (dynamic payload) async {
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
          data = Map<String, dynamic>.from(decoded as Map<dynamic, dynamic>);
        } catch (e) {
          _log('ignored malformed WebSocket payload: $e');
          return;
        }
        _log('recv type=${data['type']}');
        final String type = data['type']?.toString() ?? '';

        _touchHeartbeat();

        if (type == 'ping') {
          _send(<String, dynamic>{'type': 'pong'});
          return;
        }

        await _handleMessage(type, data);
      },
      onError: (Object error) {
        _log('WebSocket error: $error');
        _handleSocketDisconnect();
      },
      onDone: () {
        _log('WebSocket closed');
        _handleSocketDisconnect();
      },
    );

    // Отправляем join ПОСЛЕ подписки на stream
    _send(<String, dynamic>{
      'type': 'join',
      'roomId': activeRoomId,
      'userId': _userId,
      'username': _username,
      'nickname': _nickname,
      if (_roomPassword != null && _roomPassword!.isNotEmpty) 'password': _roomPassword,
    });

    // Запускаем heartbeat watchdog
    _startHeartbeatWatchdog();

    notifyListeners();
  }

  void _handleSocketDisconnect() {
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
    if (_reconnectTimer?.isActive == true) return;

    _reconnectAttempts += 1;
    final int delaySeconds = _reconnectAttempts.clamp(1, 6);
    _log('schedule reconnect in ${delaySeconds}s (attempt $_reconnectAttempts)');

    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () async {
      if (_isLeavingRoom || activeRoomId == null || _userId == null) return;

      try {
        await _connectWs();
        _reconnectAttempts = 0;
        requestSync();
      } catch (e) {
        _log('reconnect failed: $e');
        _scheduleReconnect();
      }
    });
  }

  Future<void> _handleMessage(String type, dynamic data) async {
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
        _log('Server error: $lastError');
        notifyListeners();
        break;

      case 'roomCredentials':
        uploadToken = data['uploadToken']?.toString();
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
        _log('Leader changed: $oldLeaderId -> $newLeaderId');
        notifyListeners();
        break;

      case 'play':
        if (!_acceptRoomVersions(data)) break;
        final String trackUrl = data['trackUrl']?.toString() ?? '';
        if (trackUrl.isNotEmpty) {
          currentTrackUrl = trackUrl;
          await _syncPlaybackFromRoom(
            trackUrl: trackUrl,
            shouldPlay: true,
            targetPosition: _targetPositionFromPayload(data, isPlaying: true),
          );
        }
        break;

      case 'pause':
        if (!_acceptRoomVersions(data)) break;
        await _seekToRoomPosition(_targetPositionFromPayload(data, isPlaying: false));
        await _audioPlayer.pause();
        isPlaying = false;
        isLocallyInSync = true;
        notifyListeners();
        break;

      case 'seek':
        if (!_acceptRoomVersions(data)) break;
        final bool shouldPlay = data['isPlaying'] as bool? ?? isPlaying;
        await _seekToRoomPosition(_targetPositionFromPayload(data, isPlaying: shouldPlay));
        if (shouldPlay && !_audioPlayer.playing) {
          await _audioPlayer.play();
        }
        isPlaying = shouldPlay;
        notifyListeners();
        break;

      case 'chat':
        messages.add(_chatMessageFromJson(data));
        notifyListeners();
        break;

      case 'chatHistory':
        final List<dynamic> history = data['messages'] as List<dynamic>? ?? <dynamic>[];
        messages = history
            .whereType<Map<String, dynamic>>()
            .map(_chatMessageFromJson)
            .toList();
        notifyListeners();
        break;

      case 'sync':
        final Map<String, dynamic> state = Map<String, dynamic>.from(
          data['state'] as Map<dynamic, dynamic>? ?? <dynamic, dynamic>{},
        );
        if (!_acceptRoomVersions(state)) break;
        final bool shouldPlay = state['isPlaying'] as bool? ?? false;
        final String syncedTrackUrl = state['currentTrack']?.toString() ?? '';

        if (syncedTrackUrl.isNotEmpty) {
          currentTrackUrl = syncedTrackUrl;
          await _syncPlaybackFromRoom(
            trackUrl: syncedTrackUrl,
            shouldPlay: shouldPlay,
            targetPosition: _targetPositionFromPayload(state, isPlaying: shouldPlay, rootPayload: data),
          );
        } else if (!shouldPlay) {
          await _audioPlayer.pause();
          isPlaying = false;
          isLocallyInSync = true;
          notifyListeners();
        }
        break;

      case 'roomState':
        final List<dynamic> users = data['users'] as List<dynamic>? ?? <dynamic>[];
        participants = users.map((dynamic u) => u.toString()).toList();
        leaderId = data['leaderId']?.toString();
        notifyListeners();
        break;

      case 'track':
        if (!_acceptRoomVersions(data)) break;
        final String trackUrl = data['trackUrl']?.toString() ?? '';
        if (trackUrl.isNotEmpty) {
          currentTrackUrl = trackUrl;
          await _syncPlaybackFromRoom(
            trackUrl: trackUrl,
            shouldPlay: isPlaying,
            targetPosition: _targetPositionFromPayload(data, isPlaying: isPlaying),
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
      timestamp: DateTime.tryParse(data['timestamp']?.toString() ?? '') ?? DateTime.now(),
      username: data['username']?.toString(),
      nickname: data['nickname']?.toString(),
    );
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
    isLocallyInSync = driftMs <= 500;
  }

  Future<void> _syncPlaybackFromRoom({
    required String trackUrl,
    required bool shouldPlay,
    required Duration targetPosition,
  }) async {
    final bool loaded = await _ensureTrackLoaded(trackUrl);
    if (!loaded) return;

    try {
      await _seekToRoomPosition(targetPosition);
      if (shouldPlay) {
        await _audioPlayer.play();
      } else {
        await _audioPlayer.pause();
      }
      isPlaying = shouldPlay;
      notifyListeners();
    } catch (e) {
      _log('sync playback error: $e');
    }
  }

  String? _currentPlayerTrackUrl() {
    final Object? tag = _audioPlayer.sequenceState?.currentSource?.tag;
    if (tag is MediaItem && tag.id.isNotEmpty) {
      return tag.id;
    }
    return null;
  }

  Future<bool> _ensureTrackLoaded(String trackUrl) async {
    if (_currentPlayerTrackUrl() == trackUrl) {
      return true;
    }

    try {
      await _audioPlayer.setAudioSource(
        AudioSource.uri(
          Uri.parse(trackUrl),
          tag: MediaItem(
            id: trackUrl,
            title: _trackLabelFromUrl(trackUrl),
          ),
        ),
      );
      return true;
    } catch (e) {
      _log('setAudioSource error: $e');
      return false;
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

  void play(String trackUrl) {
    if (activeRoomId == null) return;

    currentTrackUrl = trackUrl;
    _send(<String, dynamic>{
      'type': 'play',
      'trackUrl': trackUrl,
    });
    notifyListeners();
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
    if (activeRoomId == null) return;

    _send(<String, dynamic>{'type': 'pause'});
    notifyListeners();
  }

  void seekRoom(Duration position) {
    if (activeRoomId == null || !isRoomLeader) return;

    _send(<String, dynamic>{
      'type': 'seek',
      'position': position.inMilliseconds,
    });
  }

  void sendMessage(String text) {
    if (activeRoomId == null || _userId == null) return;

    _send(<String, dynamic>{
      'type': 'chat',
      'text': text,
    });
  }

  void requestSync() {
    if (activeRoomId == null) return;

    _send(<String, dynamic>{'type': 'sync'});
  }

  Future<void> leaveRoom() async {
    _log('leaving room');
    _isLeavingRoom = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;

    // Закрываем WebSocket
    _heartbeatWatchdog?.cancel();
    _heartbeatWatchdog = null;

    if (_joinCompleter?.isCompleted == false) {
      _joinCompleter?.complete(false);
    }
    _joinCompleter = null;

    await _wsSubscription?.cancel();
    _wsSubscription = null;

    await _channel?.sink.close();
    _channel = null;

    // Останавливаем комнатное воспроизведение, не стирая состояние локальной библиотеки.
    await AudioPlayerService.instance.stop(clearLocalState: false);
    AudioPlayerService.instance.leaveRoomMode();

    // Очищаем состояние
    activeRoomId = null;
    activeRoomName = null;
    _userId = null;
    _username = null;
    _nickname = null;
    _roomPassword = null;
    isConnected = false;
    isPlaying = false;
    currentTrackUrl = null;
    currentPosition = Duration.zero;
    currentDuration = null;
    currentTrackTitle = null;
    currentTrackArtist = null;
    currentTrackArtworkPath = null;
    uploadToken = null;
    messages.clear();
    participants.clear();
    leaderId = null;
    isLocallyInSync = true;
    _lastStateVersion = -1;
    _lastTrackVersion = -1;
    _lastPlaybackVersion = -1;

    _isLeavingRoom = false;
    notifyListeners();
  }

  void _send(Map<String, dynamic> data) {
    if (_channel == null) return;

    try {
      _channel!.sink.add(jsonEncode(data));
      _log('send: $data');
    } catch (e) {
      _log('send error: $e');
    }
  }

  void _touchHeartbeat() {
    _heartbeatWatchdog?.cancel();
    _startHeartbeatWatchdog();
  }

  void _startHeartbeatWatchdog() {
    _heartbeatWatchdog = Timer(const Duration(seconds: 120), () {
      _log('heartbeat timeout');
      leaveRoom();
    });
  }

  void _log(String message) {
    debugPrint('[RoomController][room=$activeRoomId][user=$_userId] $message');
  }

  @override
  void dispose() {
    _isLeavingRoom = true;
    _reconnectTimer?.cancel();
    _heartbeatWatchdog?.cancel();
    _wsSubscription?.cancel();
    _channel?.sink.close();
    _playerStateSubscription?.cancel();
    _positionSubscription?.cancel();
    _durationSubscription?.cancel();
    super.dispose();
  }
}
