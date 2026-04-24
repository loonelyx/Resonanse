import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io' show Platform;

import 'package:adaptive_platform_ui/adaptive_platform_ui.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'app_theme.dart';

const String _apiBaseUrlFromEnv = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: '',
);
const String _wsUrlFromEnv = String.fromEnvironment(
  'WS_URL',
  defaultValue: '',
);
const List<String> _defaultLanHosts = <String>[
  '192.168.0.13',
  '192.168.0.10',
];

List<String> _apiBaseUrlCandidates() {
  if (_apiBaseUrlFromEnv.isNotEmpty) {
    return <String>[_apiBaseUrlFromEnv];
  }
  if (Platform.isAndroid) {
    // Android emulator host loopback.
    return <String>['http://10.0.2.2:3000'];
  }
  return _defaultLanHosts.map((String host) => 'http://$host:3000').toList();
}

List<String> _wsUrlCandidates() {
  if (_wsUrlFromEnv.isNotEmpty) {
    return <String>[_wsUrlFromEnv];
  }
  if (Platform.isAndroid) {
    // Android emulator host loopback.
    return <String>['ws://10.0.2.2:8080'];
  }
  return _defaultLanHosts.map((String host) => 'ws://$host:8080').toList();
}

String _activeApiBaseUrl = _apiBaseUrlCandidates().first;
String _activeWsUrl = _wsUrlCandidates().first;

String get apiBaseUrl => _activeApiBaseUrl;
String get wsUrl => _activeWsUrl;

void _pinBaseUrlsFromApi(String apiUrl) {
  _activeApiBaseUrl = apiUrl;
  final Uri parsed = Uri.parse(apiUrl);
  final String wsScheme = parsed.scheme == 'https' ? 'wss' : 'ws';
  final Uri wsUri = Uri(
    scheme: wsScheme,
    host: parsed.host,
    port: parsed.hasPort ? (parsed.port == 3000 ? 8080 : parsed.port) : 8080,
  );
  _activeWsUrl = wsUri.toString();
}

const String testTrackUrl =
    'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3';
String get uploadEndpoint => '$apiBaseUrl/upload';
const bool kEnableJustAudioBackgroundInit = true;
late final AudioPlayer sharedAudioPlayer;
String? sharedLoadedTrackUrl;

String? _cachedUserId;
String? _cachedNickname;

Future<String> getUserId() async {
  if (_cachedUserId != null) {
    return _cachedUserId!;
  }
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  String? userId = prefs.getString('userId');
  if (userId == null || userId.isEmpty) {
    userId = 'user_${DateTime.now().millisecondsSinceEpoch}';
    await prefs.setString('userId', userId);
  }
  _cachedUserId = userId;
  return userId;
}

Future<String?> getNickname() async {
  if (_cachedNickname != null) {
    return _cachedNickname;
  }
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  _cachedNickname = prefs.getString('nickname');
  return _cachedNickname;
}

Future<void> setNickname(String nickname) async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  await prefs.setString('nickname', nickname);
  _cachedNickname = nickname;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kEnableJustAudioBackgroundInit) {
    await JustAudioBackground.init(
      androidNotificationChannelId: 'com.resonanse.audio.channel',
      androidNotificationChannelName: 'Resonanse Playback',
      androidNotificationOngoing: true,
    );
  }
  sharedAudioPlayer = AudioPlayer();
  runApp(const ResonanseApp());
}

class ResonanseApp extends StatelessWidget {
  const ResonanseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Resonanse',
      theme: buildResonanseDarkTheme(),
      themeMode: ThemeMode.dark,
      debugShowCheckedModeBanner: false,
      home: const NicknameGate(),
    );
  }
}

class NicknameGate extends StatefulWidget {
  const NicknameGate({super.key});

  @override
  State<NicknameGate> createState() => _NicknameGateState();
}

class _NicknameGateState extends State<NicknameGate> {
  bool _isLoading = true;
  String? _nickname;

  @override
  void initState() {
    super.initState();
    _checkNickname();
  }

  Future<void> _checkNickname() async {
    final String? nickname = await getNickname();
    if (!mounted) return;
    setState(() {
      _nickname = nickname;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_nickname == null || _nickname!.isEmpty) {
      return const NicknameSetupScreen();
    }
    return const HomeScreen();
  }
}

class NicknameSetupScreen extends StatefulWidget {
  const NicknameSetupScreen({super.key});

  @override
  State<NicknameSetupScreen> createState() => _NicknameSetupScreenState();
}

class _NicknameSetupScreenState extends State<NicknameSetupScreen> {
  final TextEditingController _controller = TextEditingController();
  bool _isSaving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _saveNickname() async {
    final String nickname = _controller.text.trim();
    if (nickname.isEmpty) {
      return;
    }
    setState(() {
      _isSaving = true;
    });
    await setNickname(nickname);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const HomeScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text(
                  'Добро пожаловать в Resonanse',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Выберите никнейм для начала',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: _controller,
                  autofocus: true,
                  maxLength: 20,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 18),
                  decoration: const InputDecoration(
                    hintText: 'Ваш никнейм',
                    counterText: '',
                  ),
                  onSubmitted: (_) => _saveNickname(),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _isSaving ? null : _saveNickname,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 52),
                    textStyle: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: Text(_isSaving ? 'Сохранение...' : 'Продолжить'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<RoomSummary> _rooms = <RoomSummary>[];
  bool _isLoading = false;
  String? _error;
  int _selectedTabIndex = 0;
  String? _userId;
  String? _nickname;

  @override
  void initState() {
    super.initState();
    _initUser();
  }

  Future<void> _initUser() async {
    _userId = await getUserId();
    _nickname = await getNickname();
    if (mounted) {
      _loadRooms();
    }
  }

  @override
  void dispose() {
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
      return 'Ошибка подключения к серверу';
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

  Widget _buildNavIcon(
    String assetPath, {
    required bool selected,
  }) {
    return SvgPicture.asset(
      assetPath,
      width: 24,
      height: 24,
      colorFilter: ColorFilter.mode(
        selected ? Colors.white : Colors.white60,
        BlendMode.srcIn,
      ),
    );
  }

  void _updateRoomTrackLabel(String roomId, String label) {
    final String normalized = label.trim();
    if (normalized.isEmpty) {
      return;
    }
    setState(() {
      _rooms = _rooms.map((RoomSummary room) {
        if (room.id != roomId) {
          return room;
        }
        return room.copyWith(trackLabel: normalized);
      }).toList();
    });
  }

  Future<void> _loadRooms() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      http.Response? response;
      Object? lastError;
      for (final String baseUrl in _apiBaseUrlCandidates()) {
        try {
          final http.Response candidate =
              await http.get(Uri.parse('$baseUrl/rooms'));
          if (candidate.statusCode == 200) {
            response = candidate;
            _pinBaseUrlsFromApi(baseUrl);
            break;
          }
          lastError = Exception(
              'Не удалось загрузить комнаты: ${candidate.statusCode}');
        } catch (e) {
          lastError = e;
        }
      }
      if (response == null) {
        throw (lastError ?? Exception('Не удалось подключиться к серверу'));
      }
      final dynamic decoded = jsonDecode(response.body);
      final List<dynamic> roomsJson =
          decoded['rooms'] as List<dynamic>? ?? <dynamic>[];
      setState(() {
        final Map<String, RoomSummary> previousById = <String, RoomSummary>{
          for (final RoomSummary room in _rooms) room.id: room,
        };
        _rooms = roomsJson.map(RoomSummary.fromJson).map((RoomSummary room) {
          final RoomSummary? previous = previousById[room.id];
          final bool roomHasDefaultTrack =
              room.trackLabel == _kDefaultTrackLabel;
          final bool previousHasKnownTrack =
              previous != null && previous.trackLabel != _kDefaultTrackLabel;
          if (roomHasDefaultTrack && previousHasKnownTrack) {
            return room.copyWith(trackLabel: previous.trackLabel);
          }
          return room;
        }).toList();
      });
    } catch (e) {
      setState(() {
        _error = _userFriendlyError(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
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
      _isLoading = true;
      _error = null;
    });
    try {
      http.Response? response;
      Object? lastError;
      for (final String baseUrl in _apiBaseUrlCandidates()) {
        try {
          final http.Response candidate = await http.post(
            Uri.parse('$baseUrl/rooms'),
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, dynamic>{
              'ownerId': _userId,
              'name': roomName,
              'isPrivate': isPrivate,
              'password': isPrivate ? (password ?? '') : null,
              'slowModeSeconds': slowModeSeconds,
            }),
          );
          response = candidate;
          _pinBaseUrlsFromApi(baseUrl);
          break;
        } catch (e) {
          lastError = e;
        }
      }
      if (response == null) {
        throw (lastError ?? Exception('Не удалось подключиться к серверу'));
      }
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
      final String createdName = decoded['name']?.toString() ?? roomName;
      if (!mounted) {
        return;
      }
      setState(() {
        final bool alreadyExists =
            _rooms.any((RoomSummary room) => room.id == roomId);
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
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => RoomScreen(
            roomId: roomId,
            roomName: createdName,
            onTrackLabelChanged: (String label) =>
                _updateRoomTrackLabel(roomId, label),
          ),
        ),
      );
    } catch (e) {
      setState(() {
        _error = _userFriendlyError(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _showCreateRoomDialog() async {
    bool isPrivate = false;
    String roomName = '';
    String password = '';
    final List<int> slowModePresets = <int>[5, 10, 30];
    int slowModeSeconds = 10;
    bool slowModeEnabled = false;

    await showDialog<void>(
      context: context,
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setLocalState) {
            return Dialog(
              backgroundColor: const Color(0xFF111111),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      const Text(
                        'Создать комнату',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Режим комнаты',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<bool>(
                        showSelectedIcon: false,
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          backgroundColor:
                              WidgetStateProperty.resolveWith<Color?>(
                                  (Set<WidgetState> states) {
                            if (states.contains(WidgetState.selected)) {
                              return const Color(0xFF2A2A2A);
                            }
                            return const Color(0xFF1D1D1D);
                          }),
                          foregroundColor: const WidgetStatePropertyAll<Color>(
                              Colors.white70),
                          side: const WidgetStatePropertyAll(BorderSide.none),
                        ),
                        segments: const <ButtonSegment<bool>>[
                          ButtonSegment<bool>(
                            value: false,
                            icon: Icon(Icons.public_rounded, size: 16),
                            label: Text('Публичная'),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            icon: Icon(Icons.lock_rounded, size: 16),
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
                      const SizedBox(height: 14),
                      TextField(
                        autofocus: true,
                        onChanged: (String value) => roomName = value,
                        decoration: InputDecoration(
                          hintText: 'Название комнаты',
                          filled: true,
                          fillColor: const Color(0xFF1D1D1D),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder:
                            (Widget child, Animation<double> animation) {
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
                                padding: const EdgeInsets.only(top: 10),
                                child: TextField(
                                  onChanged: (String value) => password = value,
                                  obscureText: true,
                                  decoration: InputDecoration(
                                    hintText: 'Пароль',
                                    filled: true,
                                    fillColor: const Color(0xFF1D1D1D),
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 12,
                                    ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide.none,
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide.none,
                                    ),
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox(
                                key: ValueKey<String>('password-hidden'),
                              ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          const Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(top: 1),
                              child: Text(
                                'Медленный режим',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          Switch(
                            value: slowModeEnabled,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            activeThumbColor: Colors.white70,
                            inactiveThumbColor: const Color(0xFF6A6A6A),
                            inactiveTrackColor: const Color(0xFF2A2A2A),
                            activeTrackColor: const Color(0xFF3A3A3A),
                            onChanged: (bool value) {
                              setLocalState(() {
                                slowModeEnabled = value;
                              });
                            },
                          ),
                        ],
                      ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder:
                            (Widget child, Animation<double> animation) {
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
                                key:
                                    const ValueKey<String>('slow-mode-visible'),
                                padding: const EdgeInsets.only(top: 4),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Row(
                                      children:
                                          slowModePresets.map((int seconds) {
                                        final bool isSelected =
                                            slowModeSeconds == seconds;
                                        return Expanded(
                                          child: Center(
                                            child: Text(
                                              '$secondsс',
                                              style: TextStyle(
                                                color: isSelected
                                                    ? Colors.white
                                                    : Colors.white54,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                    const SizedBox(height: 4),
                                    SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 2,
                                        activeTrackColor:
                                            const Color(0xFF6A6A6A),
                                        inactiveTrackColor:
                                            const Color(0xFF3A3A3A),
                                        thumbColor: Colors.white70,
                                        overlayColor: Colors.white
                                            .withValues(alpha: 0.10),
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 4,
                                        ),
                                        tickMarkShape:
                                            const RoundSliderTickMarkShape(
                                          tickMarkRadius: 3,
                                        ),
                                        activeTickMarkColor: Colors.white70,
                                        inactiveTickMarkColor:
                                            const Color(0xFF8A8A8A),
                                      ),
                                      child: Slider(
                                        min: 0,
                                        max: 2,
                                        divisions: 2,
                                        value: slowModePresets
                                            .indexOf(slowModeSeconds)
                                            .toDouble(),
                                        onChanged: (double value) {
                                          setLocalState(() {
                                            slowModeSeconds =
                                                slowModePresets[value.round()];
                                          });
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : const SizedBox(
                                key: ValueKey<String>('slow-mode-hidden'),
                              ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: TextButton(
                              onPressed: () => Navigator.of(context).pop(),
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.white54,
                                minimumSize: const Size(0, 44),
                                textStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              child: const Text('Отмена'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                              onPressed: () async {
                                Navigator.of(context).pop();
                                await _createRoom(
                                  isPrivate: isPrivate,
                                  name: roomName,
                                  password: password,
                                  slowModeSeconds:
                                      slowModeEnabled ? slowModeSeconds : 0,
                                );
                              },
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 44),
                                textStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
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

  Future<void> _openRoom(RoomSummary room) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => RoomScreen(
          roomId: room.id,
          roomName: room.name,
          onTrackLabelChanged: (String label) =>
              _updateRoomTrackLabel(room.id, label),
        ),
      ),
    );
    if (!mounted) {
      return;
    }
    await _loadRooms();
  }

  @override
  Widget build(BuildContext context) {
    final List<RoomSummary> visibleRooms = _rooms;
    final bool isRoomsTab = _selectedTabIndex == 0;
    const List<int> navIndexToPageIndex = <int>[2, 0, 1];
    final int selectedNavIndex = navIndexToPageIndex.indexOf(_selectedTabIndex);
    final int effectiveSelectedNavIndex =
        selectedNavIndex < 0 ? 1 : selectedNavIndex;

    final Widget content = Scaffold(
      appBar: AppBar(
        title: const Text('Resonanse'),
        actions: isRoomsTab
            ? <Widget>[
                IconButton(
                  tooltip: 'Создать комнату',
                  onPressed: _showCreateRoomDialog,
                  icon: const Icon(Icons.add),
                ),
              ]
            : null,
      ),
      body: ColoredBox(
        color: const Color(0xFF111111),
        child: isRoomsTab
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (_error != null)
                      Text(
                        _error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error),
                      ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: visibleRooms.isEmpty
                          ? Center(
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 300),
                                child: Text(
                                  'Список комнат пуст.\n'
                                  'Проверьте подключение к интернету\n'
                                  'или отключите VPN',
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(
                                        color: Colors.white60,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                      ),
                                ),
                              ),
                            )
                          : RefreshIndicator(
                              onRefresh: _loadRooms,
                              child: ListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                itemCount: visibleRooms.length,
                                itemBuilder: (BuildContext context, int index) {
                                  final RoomSummary room = visibleRooms[index];
                                  return Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1D1D1D),
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    child: ListTile(
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 8,
                                      ),
                                      leading: Container(
                                        width: 36,
                                        height: 36,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF151515),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Icon(
                                          room.isPrivate
                                              ? Icons.lock_rounded
                                              : Icons.public_rounded,
                                          color: Colors.white54,
                                          size: 20,
                                        ),
                                      ),
                                      title: Text(
                                        room.name,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          const SizedBox(height: 4),
                                          Row(
                                            children: <Widget>[
                                              const Icon(
                                                  Icons.music_note_rounded,
                                                  size: 16,
                                                  color: Colors.white38),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  room.trackLabel,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Row(
                                            children: <Widget>[
                                              const Icon(Icons.person_rounded,
                                                  size: 16,
                                                  color: Colors.white38),
                                              const SizedBox(width: 6),
                                              Text(
                                                '${room.participantsCount} ${_participantsLabel(room.participantsCount)}',
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                      trailing: const Icon(Icons.chevron_right,
                                          color: Colors.white38),
                                      onTap: () => _openRoom(room),
                                    ),
                                  );
                                },
                              ),
                            ),
                    ),
                  ],
                ),
              )
            : Center(
                child: Text(
                  'Скоро здесь',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(color: Colors.white60),
                ),
              ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: effectiveSelectedNavIndex,
        onDestinationSelected: (int navIndex) =>
            setState(() => _selectedTabIndex = navIndexToPageIndex[navIndex]),
        backgroundColor: const Color(0xFF161616),
        indicatorColor: const Color(0xFF2A2A2A),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: <NavigationDestination>[
          NavigationDestination(
            icon: _buildNavIcon(
              'assets/icon/Profile.svg',
              selected: false,
            ),
            selectedIcon: _buildNavIcon(
              'assets/icon/Profile.svg',
              selected: true,
            ),
            label: 'Профиль',
          ),
          NavigationDestination(
            icon: _buildNavIcon(
              'assets/icon/Cube.svg',
              selected: false,
            ),
            selectedIcon: _buildNavIcon(
              'assets/icon/Cube.svg',
              selected: true,
            ),
            label: 'Комнаты',
          ),
          NavigationDestination(
            icon: _buildNavIcon(
              'assets/icon/Library.svg',
              selected: false,
            ),
            selectedIcon: _buildNavIcon(
              'assets/icon/Library.svg',
              selected: true,
            ),
            label: 'Библиотека',
          ),
        ],
      ),
    );

    return content;
  }
}

class RoomScreen extends StatefulWidget {
  const RoomScreen({
    required this.roomId,
    required this.roomName,
    this.onTrackLabelChanged,
    super.key,
  });

  final String roomId;
  final String roomName;
  final ValueChanged<String>? onTrackLabelChanged;

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  String? _userId;
  String? _nickname;
  final AudioPlayer _audioPlayer = sharedAudioPlayer;
  final TextEditingController _chatController = TextEditingController();
  final List<ChatMessage> _messages = <ChatMessage>[];
  final List<String> _participants = <String>[];

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  Timer? _heartbeatWatchdog;
  bool _connected = false;
  bool _isRoomPlaying = false;
  bool _isLocallyInSync = true;
  bool _isUploadingTrack = false;
  Duration _roomPosition = Duration.zero;
  String _selectedTrackUrl = testTrackUrl;
  String? _status;
  int _roomSlowModeSeconds = 0;
  String? _roomLeaderId;
  DateTime? _lastChatSentAt;
  DateTime? _lastUiPlaySentAt;
  String? _lastUiPlayTrackUrl;
  String? _lastPlayTrackUrl;
  DateTime? _lastPlayEventAt;
  bool? _lastSyncIsPlaying;
  String? _lastSyncTrackUrl;
  int? _lastSyncPositionMs;
  bool _isDisposed = false;
  bool _playlistEndedReported = false;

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

  void _notifyTrackLabel(String trackUrl) {
    if (trackUrl.isEmpty) {
      return;
    }
    widget.onTrackLabelChanged?.call(_trackLabelFromUrl(trackUrl));
  }

  bool get _isRoomLeader {
    if (_roomLeaderId != null && _roomLeaderId!.isNotEmpty) {
      return _roomLeaderId == _userId;
    }
    if (_participants.isNotEmpty) {
      return _participants.first == _userId;
    }
    return true;
  }

  String? _currentPlayerTrackUrl() {
    final Object? tag = _audioPlayer.sequenceState?.currentSource?.tag;
    if (tag is MediaItem && tag.id.isNotEmpty) {
      return tag.id;
    }
    return null;
  }

  void _logWs(String message) {
    debugPrint('[ws][room=${widget.roomId}][user=$_userId] $message');
  }

  @override
  void initState() {
    super.initState();
    _initUserAndConnect();
    _playerStateSubscription =
        _audioPlayer.playerStateStream.listen((PlayerState state) {
      // If local playback state differs from the room state, show return-to-stream.
      final bool localPlaying = state.playing;
      final bool drift = localPlaying != _isRoomPlaying;
      if (state.processingState == ProcessingState.completed &&
          _isRoomLeader &&
          !_playlistEndedReported) {
        _playlistEndedReported = true;
        _send(<String, dynamic>{'type': 'playlistEnded'});
      }
      if (mounted && drift != !_isLocallyInSync) {
        setState(() {
          _isLocallyInSync = !drift;
        });
      }
    });
  }

  Future<void> _initUserAndConnect() async {
    _userId = await getUserId();
    _nickname = await getNickname();
    if (mounted) {
      _connectWs();
    }
  }

  void _connectWs() {
    if (_userId == null) {
      setState(() {
        _status = 'Ошибка: userId не инициализирован';
        _connected = false;
      });
      return;
    }
    setState(() {
      _status = 'Подключение...';
    });
    _logWs('connecting to $wsUrl');
    final WebSocketChannel channel = WebSocketChannel.connect(Uri.parse(wsUrl));
    _channel = channel;
    _connected = true;
    _send(<String, dynamic>{
      'type': 'join',
      'roomId': widget.roomId,
      'userId': _userId,
      'nickname': _nickname,
    });

    _wsSubscription = channel.stream.listen(
      (dynamic payload) async {
        _logWs('recv: $payload');
        final dynamic data = jsonDecode(payload as String);
        final String type = data['type']?.toString() ?? '';
        // Any inbound frame means transport is alive, including ping.
        _touchHeartbeat();
        if (type == 'ping') {
          _send(<String, dynamic>{'type': 'pong'});
          return;
        }
        switch (type) {
          case 'joinRejected':
            final String reason = data['reason']?.toString() ?? 'unknown';
            final int maxParticipants = data['maxParticipants'] as int? ?? 4;
            final String activeRoomId = data['activeRoomId']?.toString() ?? '';
            setState(() {
              if (reason == 'room_full') {
                _status =
                    'Комната заполнена ($maxParticipants/$maxParticipants)';
              } else if (reason == 'already_in_room') {
                _status = activeRoomId.isEmpty
                    ? 'Сначала выйдите из текущей комнаты'
                    : 'Сначала выйдите из комнаты: $activeRoomId';
              } else {
                _status = 'Не удалось войти в комнату';
              }
              _connected = false;
            });
            break;
          case 'roomClosed':
            final String reason = data['reason']?.toString() ?? 'closed';
            setState(() {
              _connected = false;
              _status = reason == 'leader_left'
                  ? 'Комната распущена: лидер вышел'
                  : reason == 'playlist_ended'
                      ? 'Комната распущена: плейлист завершен'
                      : 'Комната распущена';
            });
            if (mounted) {
              Future<void>.delayed(const Duration(milliseconds: 600), () {
                if (mounted) {
                  Navigator.of(context).maybePop();
                }
              });
            }
            break;
          case 'play':
            final String trackUrl = data['trackUrl']?.toString() ?? '';
            final DateTime now = DateTime.now();
            final bool duplicatePlayEvent = _lastPlayTrackUrl == trackUrl &&
                _lastPlayEventAt != null &&
                now.difference(_lastPlayEventAt!).inMilliseconds < 700;
            _lastPlayTrackUrl = trackUrl;
            _lastPlayEventAt = now;
            if (duplicatePlayEvent) {
              break;
            }
            if (trackUrl.isNotEmpty) {
              setState(() {
                _selectedTrackUrl = trackUrl;
              });
              _notifyTrackLabel(trackUrl);
            }
            await _playTrackFromRoom();
            break;
          case 'pause':
            await _audioPlayer.pause();
            setState(() {
              _isRoomPlaying = false;
              _isLocallyInSync = true;
            });
            break;
          case 'chat':
            setState(() {
              _messages.add(
                ChatMessage(
                  userId: data['userId'].toString(),
                  text: data['text'].toString(),
                  timestamp: DateTime.parse(data['timestamp'].toString()),
                  nickname: data['nickname']?.toString(),
                ),
              );
            });
            break;
          case 'sync':
            final dynamic state = data['state'];
            final bool isPlaying = state['isPlaying'] as bool? ?? false;
            final int positionMs = state['position'] as int? ?? 0;
            final String syncedTrackUrl =
                state['currentTrack']?.toString() ?? '';
            final int? slowModeSecondsFromState =
                state['slowModeSeconds'] as int?;
            final String? leaderIdFromState = state['leaderId']?.toString();
            final bool samePlaybackState = _lastSyncIsPlaying == isPlaying;
            final bool sameTrackState = _lastSyncTrackUrl == syncedTrackUrl;
            final bool tinyPositionDelta = _lastSyncPositionMs != null &&
                (_lastSyncPositionMs! - positionMs).abs() < 300;
            _lastSyncIsPlaying = isPlaying;
            _lastSyncTrackUrl = syncedTrackUrl;
            _lastSyncPositionMs = positionMs;
            if (samePlaybackState && sameTrackState && tinyPositionDelta) {
              break;
            }
            if (syncedTrackUrl.isNotEmpty &&
                syncedTrackUrl != _selectedTrackUrl) {
              setState(() {
                _selectedTrackUrl = syncedTrackUrl;
              });
            }
            if (syncedTrackUrl.isNotEmpty) {
              _notifyTrackLabel(syncedTrackUrl);
            }
            if (slowModeSecondsFromState != null || leaderIdFromState != null) {
              setState(() {
                if (slowModeSecondsFromState != null) {
                  _roomSlowModeSeconds = slowModeSecondsFromState;
                }
                if (leaderIdFromState != null && leaderIdFromState.isNotEmpty) {
                  _roomLeaderId = leaderIdFromState;
                }
              });
            }
            _roomPosition = Duration(milliseconds: positionMs);
            await _restoreState(isPlaying: isPlaying, position: _roomPosition);
            break;
          case 'roomState':
            final List<dynamic> users =
                data['users'] as List<dynamic>? ?? <dynamic>[];
            final int? slowModeSeconds = data['slowModeSeconds'] as int?;
            final String? leaderId = data['leaderId']?.toString();
            setState(() {
              _participants
                ..clear()
                ..addAll(users.map((dynamic item) => item.toString()));
              if (slowModeSeconds != null) {
                _roomSlowModeSeconds = slowModeSeconds;
              }
              if (leaderId != null && leaderId.isNotEmpty) {
                _roomLeaderId = leaderId;
              }
            });
            break;
          case 'track':
            final String trackUrl = data['trackUrl']?.toString() ?? '';
            if (trackUrl.isEmpty) {
              break;
            }
            if (_selectedTrackUrl == trackUrl) {
              break;
            }
            setState(() {
              _selectedTrackUrl = trackUrl;
              _status = 'В комнате выбран новый трек';
            });
            _notifyTrackLabel(trackUrl);
            break;
          default:
            break;
        }
      },
      onError: (Object error) {
        _logWs('error: $error');
        setState(() {
          _status = 'Отключено: $error';
          _connected = false;
        });
      },
      onDone: () {
        _logWs('connection closed');
        setState(() {
          _status = 'Соединение закрыто';
          _connected = false;
        });
      },
    );
    _touchHeartbeat();
    setState(() {
      _status = 'Подключено к комнате';
    });
    _logWs('join sent');
  }

  void _touchHeartbeat() {
    _heartbeatWatchdog?.cancel();
    _heartbeatWatchdog = Timer(const Duration(seconds: 65), () {
      _wsSubscription?.cancel();
      _channel?.sink.close();
      if (mounted) {
        setState(() {
          _connected = false;
          _status = 'Таймаут, переподключение...';
        });
      }
      _logWs('heartbeat timeout, reconnecting');
      _connectWs();
    });
  }

  Future<bool> _ensureTrackLoaded(String trackUrl) async {
    final String? currentTrackUrl = _currentPlayerTrackUrl();
    if (currentTrackUrl == trackUrl) {
      sharedLoadedTrackUrl = trackUrl;
      return true;
    }
    try {
      await _audioPlayer.setAudioSource(
        AudioSource.uri(
          Uri.parse(trackUrl),
          tag: _mediaItemFor(trackUrl),
        ),
      );
      sharedLoadedTrackUrl = trackUrl;
      return true;
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRoomPlaying = false;
          _isLocallyInSync = false;
          _status = 'Не удалось воспроизвести трек';
        });
      }
      _logWs('setAudioSource error: $e');
      return false;
    }
  }

  Future<void> _playTrackFromRoom() async {
    final String trackUrl = _selectedTrackUrl;
    if (_audioPlayer.playing && _currentPlayerTrackUrl() == trackUrl) {
      if (mounted) {
        setState(() {
          _isRoomPlaying = true;
          _isLocallyInSync = true;
          _status = null;
        });
      }
      return;
    }
    final bool loaded = await _ensureTrackLoaded(trackUrl);
    if (!loaded) {
      return;
    }
    try {
      await _audioPlayer.play();
      if (mounted) {
        setState(() {
          _isRoomPlaying = true;
          _isLocallyInSync = true;
          _status = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRoomPlaying = false;
          _isLocallyInSync = false;
          _status = 'Не удалось воспроизвести трек';
        });
      }
      _logWs('playback error: $e');
    }
  }

  Future<void> _restoreState({
    required bool isPlaying,
    required Duration position,
  }) async {
    final String trackUrl = _selectedTrackUrl;
    final bool loaded = await _ensureTrackLoaded(trackUrl);
    if (!loaded) {
      return;
    }
    try {
      final Duration localPosition = _audioPlayer.position;
      final int driftMs = (localPosition - position).inMilliseconds.abs();
      final bool localPlaying = _audioPlayer.playing;

      // Avoid audible hiccups on room rejoin by only correcting meaningful drift.
      if (driftMs >= 450) {
        await _audioPlayer.seek(position);
      }
      if (isPlaying != localPlaying) {
        if (isPlaying) {
          await _audioPlayer.play();
        } else {
          await _audioPlayer.pause();
        }
      }
      if (mounted) {
        setState(() {
          _isRoomPlaying = isPlaying;
          _isLocallyInSync = true;
          _status = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRoomPlaying = false;
          _isLocallyInSync = false;
          _status = 'Проблема синхронизации воспроизведения';
        });
      }
      _logWs('restoreState error: $e');
    }
  }

  void _send(Map<String, dynamic> data) {
    if (_isDisposed || !_connected || _channel == null) {
      return;
    }
    try {
      _logWs('send: ${jsonEncode(data)}');
      _channel!.sink.add(jsonEncode(data));
    } catch (e) {
      _logWs('send failed: $e');
      if (mounted) {
        setState(() {
          _connected = false;
        });
      } else {
        _connected = false;
      }
    }
  }

  MediaItem _mediaItemFor(String trackUrl) {
    final Uri uri = Uri.parse(trackUrl);
    final String lastSegment =
        uri.pathSegments.isNotEmpty ? uri.pathSegments.last : '';
    final String filename = lastSegment.isEmpty ? 'Трек комнаты' : lastSegment;
    return MediaItem(
      id: trackUrl,
      title: filename,
      album: widget.roomName,
      artist: 'Resonanse Room',
    );
  }

  void _sendChat() {
    final String text = _chatController.text.trim();
    if (text.isEmpty) {
      return;
    }
    if (_roomSlowModeSeconds > 0 && !_isRoomLeader) {
      final DateTime now = DateTime.now();
      if (_lastChatSentAt != null) {
        final int elapsed = now.difference(_lastChatSentAt!).inSeconds;
        if (elapsed < _roomSlowModeSeconds) {
          final int wait = _roomSlowModeSeconds - elapsed;
          setState(() {
            _status = 'Медленный режим: подождите $wait с';
          });
          return;
        }
      }
      _lastChatSentAt = now;
    }
    _send(<String, dynamic>{
      'type': 'chat',
      'text': text,
      'userId': _userId,
      'nickname': _nickname,
    });
    _chatController.clear();
  }

  Future<void> _sendPlay() async {
    if (_isDisposed || !_connected || _channel == null) {
      return;
    }
    final DateTime now = DateTime.now();
    final bool duplicate = _audioPlayer.playing &&
        _currentPlayerTrackUrl() == _selectedTrackUrl &&
        _lastUiPlayTrackUrl == _selectedTrackUrl &&
        _lastUiPlaySentAt != null &&
        now.difference(_lastUiPlaySentAt!).inMilliseconds < 700;
    if (duplicate) {
      return;
    }
    await _playTrackFromRoom();
    if (_isDisposed || !_connected || _channel == null) {
      return;
    }
    _lastUiPlayTrackUrl = _selectedTrackUrl;
    _lastUiPlaySentAt = now;
    _playlistEndedReported = false;
    _send(<String, dynamic>{
      'type': 'play',
      'trackUrl': _selectedTrackUrl,
    });
  }

  Future<void> _pickAndUploadTrack() async {
    setState(() {
      _isUploadingTrack = true;
      _status = 'Выбор и загрузка файла...';
    });

    try {
      const XTypeGroup audioTypeGroup = XTypeGroup(
        label: 'audio',
        uniformTypeIdentifiers: <String>[
          'public.audio',
        ],
        extensions: <String>[
          'mp3',
          'm4a',
          'aac',
          'wav',
          'flac',
          'ogg',
          'opus',
        ],
      );
      final XFile? pickedFile = await openFile(
        acceptedTypeGroups: <XTypeGroup>[audioTypeGroup],
      );
      if (pickedFile == null) {
        if (!mounted) {
          return;
        }
        setState(() {
          _status = 'Выбор файла отменен';
        });
        return;
      }

      final Uri endpoint = Uri.parse(uploadEndpoint);
      final http.MultipartRequest request =
          http.MultipartRequest('POST', endpoint);
      if (pickedFile.path.isNotEmpty) {
        request.files.add(
          await http.MultipartFile.fromPath(
            'file',
            pickedFile.path,
            filename: pickedFile.name,
          ),
        );
      } else {
        // Fallback for providers that expose in-memory bytes only.
        final Uint8List bytes = await pickedFile.readAsBytes();
        if (bytes.isEmpty) {
          throw Exception('Не удалось прочитать выбранный файл');
        }
        request.files.add(
          http.MultipartFile.fromBytes(
            'file',
            bytes,
            filename: pickedFile.name,
          ),
        );
      }
      final http.StreamedResponse streamedResponse = await request.send();
      final http.Response response =
          await http.Response.fromStream(streamedResponse);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('Не удалось загрузить файл: ${response.statusCode}');
      }

      final dynamic decoded = jsonDecode(response.body);
      final String uploadedUrl = decoded['url']?.toString() ?? '';
      if (uploadedUrl.isEmpty) {
        throw Exception('Сервис не вернул ссылку на файл');
      }

      final String trackUrl = uploadedUrl;
      final Uri uploadedUri = Uri.parse(trackUrl);
      final String uploadedTrackName = uploadedUri.pathSegments.isNotEmpty
          ? uploadedUri.pathSegments.last
          : 'трек';
      if (!mounted) {
        return;
      }
      setState(() {
        _selectedTrackUrl = trackUrl;
        _status = 'Трек загружен';
      });
      _notifyTrackLabel(trackUrl);
      _send(<String, dynamic>{
        'type': 'track',
        'trackUrl': trackUrl,
        'userId': _userId,
      });
      _send(<String, dynamic>{
        'type': 'chat',
        'text': 'Загружен новый трек: $uploadedTrackName',
        'userId': 'system',
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _status = 'Ошибка загрузки трека: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingTrack = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _connected = false;
    _heartbeatWatchdog?.cancel();
    _wsSubscription?.cancel();
    _channel?.sink.close();
    _channel = null;
    _playerStateSubscription?.cancel();
    _chatController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.roomName)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (_status != null) ...<Widget>[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1D1D1D),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _status!,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: <Widget>[
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF1D1D1D),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: <Widget>[
                      IconButton(
                        tooltip: 'Воспроизвести',
                        onPressed: () {
                          unawaited(_sendPlay());
                        },
                        icon: const Icon(Icons.play_arrow_rounded),
                      ),
                      IconButton(
                        tooltip: 'Пауза',
                        onPressed: () =>
                            _send(<String, dynamic>{'type': 'pause'}),
                        icon: const Icon(Icons.pause_rounded),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ElevatedButton(
              onPressed: _isUploadingTrack ? null : _pickAndUploadTrack,
              child: Text(
                _isUploadingTrack ? 'Загрузка...' : 'Выбрать и загрузить трек',
              ),
            ),
            const SizedBox(height: 8),
            if (!_isLocallyInSync && _participants.length > 1)
              ElevatedButton(
                onPressed: () => _send(<String, dynamic>{'type': 'sync'}),
                child: const Text('Вернуться к потоку'),
              ),
            const SizedBox(height: 12),
            const Text('Чат'),
            Expanded(
              child: ListView.builder(
                itemCount: _messages.length,
                itemBuilder: (BuildContext context, int index) {
                  final ChatMessage message = _messages[index];
                  final String authorLabel =
                      message.userId.toLowerCase() == 'system'
                          ? 'Сервер'
                          : message.nickname ?? message.userId;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          authorLabel,
                          style:
                              Theme.of(context).textTheme.labelMedium?.copyWith(
                                    color: Colors.white70,
                                  ),
                        ),
                        const SizedBox(height: 2),
                        Text(message.text),
                      ],
                    ),
                  );
                },
              ),
            ),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _chatController,
                    decoration: const InputDecoration(
                      hintText: 'Сообщение',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF1D1D1D),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: IconButton(
                    tooltip: 'Отправить',
                    onPressed: _sendChat,
                    icon: const Icon(Icons.send_rounded),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class ChatMessage {
  ChatMessage({
    required this.userId,
    required this.text,
    required this.timestamp,
    this.nickname,
  });

  final String userId;
  final String text;
  final DateTime timestamp;
  final String? nickname;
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
      final String currentTrackTitle =
          _coerceTrackText(raw['currentTrackTitle']);
      final String lastTrack = _coerceTrackText(raw['lastTrack']);
      final String lastPlayedTrack = _coerceTrackText(raw['lastPlayedTrack']);
      final String genericTrack = _coerceTrackText(raw['track']);
      final String combinedArtistTitle =
          artist.isNotEmpty && trackTitle.isNotEmpty
              ? '$artist - $trackTitle'
              : '';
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
