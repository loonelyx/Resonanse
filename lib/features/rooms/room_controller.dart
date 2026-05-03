import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/audio/audio_player_service.dart';
import '../../core/utils/api_config.dart';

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

  // WebSocket
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSubscription;
  bool isConnected = false;
  bool isConnecting = false;

  // Плеер
  final AudioPlayer _audioPlayer = AudioPlayerService.instance.player;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  bool isPlaying = false;
  String? currentTrackUrl;
  Duration currentPosition = Duration.zero;
  Duration? currentDuration;

  // Метаданные текущего трека
  String? currentTrackTitle;
  String? currentTrackArtist;
  String? currentTrackArtworkPath;

  // Чат
  List<ChatMessage> messages = [];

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
      isPlaying = state.playing;

      // Проверяем синхронизацию
      final bool drift = state.playing != isPlaying;
      if (drift != !isLocallyInSync) {
        isLocallyInSync = !drift;
        notifyListeners();
      }
    });

    // Подписываемся на позицию
    _audioPlayer.positionStream.listen((Duration position) {
      currentPosition = position;
      notifyListeners();
    });

    // Подписываемся на длительность
    _audioPlayer.durationStream.listen((Duration? duration) {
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
  }) async {
    // Если уже в комнате, сначала выходим
    if (hasActiveRoom) {
      await leaveRoom();
    }

    isConnecting = true;
    notifyListeners();

    activeRoomId = roomId;
    activeRoomName = roomName;
    _userId = userId;
    _username = username;
    _nickname = nickname;

    notifyListeners();

    // Подключаемся к WebSocket
    await _connectWs();

    isConnecting = false;
    notifyListeners();
  }

  Future<void> _connectWs() async {
    if (activeRoomId == null || _userId == null) {
      return;
    }

    _log('connecting to $wsUrl');

    final WebSocketChannel channel = WebSocketChannel.connect(Uri.parse(wsUrl));
    _channel = channel;
    isConnected = true;

    // Отправляем join
    _send(<String, dynamic>{
      'type': 'join',
      'roomId': activeRoomId,
      'userId': _userId,
      'username': _username,
      'nickname': _nickname,
    });

    // Слушаем сообщения
    _wsSubscription = channel.stream.listen(
      (dynamic payload) async {
        _log('recv: $payload');
        final dynamic data = jsonDecode(payload as String);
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
        isConnected = false;
        notifyListeners();
      },
      onDone: () {
        _log('WebSocket closed');
        isConnected = false;
        notifyListeners();
      },
    );

    // Запускаем heartbeat watchdog
    _startHeartbeatWatchdog();

    notifyListeners();
  }

  Future<void> _handleMessage(String type, dynamic data) async {
    switch (type) {
      case 'joinRejected':
        _log('Join rejected: ${data['reason']}');
        await leaveRoom();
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
        final String trackUrl = data['trackUrl']?.toString() ?? '';
        if (trackUrl.isNotEmpty) {
          currentTrackUrl = trackUrl;
          await _playTrackFromRoom(trackUrl);
        }
        break;

      case 'pause':
        await _audioPlayer.pause();
        isPlaying = false;
        isLocallyInSync = true;
        notifyListeners();
        break;

      case 'chat':
        messages.add(
          ChatMessage(
            userId: data['userId'].toString(),
            text: data['text'].toString(),
            timestamp: DateTime.parse(data['timestamp'].toString()),
            username: data['username']?.toString(),
            nickname: data['nickname']?.toString(),
          ),
        );
        notifyListeners();
        break;

      case 'sync':
        final dynamic state = data['state'];
        final bool shouldPlay = state['isPlaying'] as bool? ?? false;
        final String syncedTrackUrl = state['currentTrack']?.toString() ?? '';

        if (syncedTrackUrl.isNotEmpty && syncedTrackUrl != currentTrackUrl) {
          currentTrackUrl = syncedTrackUrl;
        }

        if (shouldPlay && syncedTrackUrl.isNotEmpty) {
          await _playTrackFromRoom(syncedTrackUrl);
        } else if (!shouldPlay) {
          await _audioPlayer.pause();
        }

        notifyListeners();
        break;

      case 'roomState':
        final List<dynamic> users = data['users'] as List<dynamic>? ?? <dynamic>[];
        participants = users.map((dynamic u) => u.toString()).toList();
        leaderId = data['leaderId']?.toString();
        notifyListeners();
        break;

      case 'track':
        final String trackUrl = data['trackUrl']?.toString() ?? '';
        if (trackUrl.isNotEmpty) {
          currentTrackUrl = trackUrl;
          notifyListeners();
        }
        break;
    }
  }

  Future<void> _playTrackFromRoom(String trackUrl) async {
    if (_audioPlayer.playing && _currentPlayerTrackUrl() == trackUrl) {
      isPlaying = true;
      isLocallyInSync = true;
      notifyListeners();
      return;
    }

    final bool loaded = await _ensureTrackLoaded(trackUrl);
    if (!loaded) {
      return;
    }

    try {
      await _audioPlayer.play();
      isPlaying = true;
      isLocallyInSync = true;
      notifyListeners();
    } catch (e) {
      _log('play error: $e');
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

  void sendMessage(String text) {
    if (activeRoomId == null || _userId == null) return;

    _send(<String, dynamic>{
      'type': 'chat',
      'text': text,
      'userId': _userId,
      'username': _username,
      'nickname': _nickname,
    });
  }

  void requestSync() {
    if (activeRoomId == null) return;

    _send(<String, dynamic>{'type': 'sync'});
  }

  Future<void> leaveRoom() async {
    _log('leaving room');

    // Закрываем WebSocket
    _heartbeatWatchdog?.cancel();
    _heartbeatWatchdog = null;

    await _wsSubscription?.cancel();
    _wsSubscription = null;

    await _channel?.sink.close();
    _channel = null;

    // Останавливаем плеер
    await _audioPlayer.stop();

    // Очищаем состояние
    activeRoomId = null;
    activeRoomName = null;
    _userId = null;
    _username = null;
    _nickname = null;
    isConnected = false;
    isPlaying = false;
    currentTrackUrl = null;
    currentPosition = Duration.zero;
    currentDuration = null;
    currentTrackTitle = null;
    currentTrackArtist = null;
    currentTrackArtworkPath = null;
    messages.clear();
    participants.clear();
    leaderId = null;
    isLocallyInSync = true;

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
    _heartbeatWatchdog?.cancel();
    _wsSubscription?.cancel();
    _channel?.sink.close();
    _playerStateSubscription?.cancel();
    super.dispose();
  }
}
