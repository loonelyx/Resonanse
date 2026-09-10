import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/audio/local_player_controller.dart';
import '../../core/utils/auth_service.dart';
import '../../core/utils/performance_mode_service.dart';
import '../../core/utils/ui_color_utils.dart';
import '../../core/utils/user_utils.dart';
import '../../shared/widgets/blurred_container.dart';
import '../../shared/widgets/glass_dialog.dart';
import '../../shared/widgets/shimmer_loading.dart';
import 'room_controller.dart';
import 'room_summary.dart';
import 'rooms_api.dart';
import '../../shared/widgets/resonanse_toast.dart';

@visibleForTesting
bool shouldAutoRefreshRooms({
  required bool isVisible,
  required bool hasUser,
  bool appActive = true,
}) => isVisible && hasUser && appActive;

class RoomsScreen extends StatefulWidget {
  const RoomsScreen({
    required this.onOpenFullPlayer,
    this.emptyStateAccent,
    this.roomsApi,
    super.key,
  });

  final Future<void> Function() onOpenFullPlayer;
  final ValueListenable<Color>? emptyStateAccent;
  final RoomsApi? roomsApi;

  @override
  State<RoomsScreen> createState() => RoomsScreenState();
}

class RoomsScreenState extends State<RoomsScreen> with WidgetsBindingObserver {
  static const Duration _emptyStateMessageDuration = Duration(seconds: 8);
  // The minute poll only runs while the app is actually on screen. It used to
  // keep hitting the server from the background for as long as the process
  // lived.
  bool _appActive = true;
  static const double _topBarHeight = 64;
  static const double _bottomNavigationBarHeight = 80;
  static const double _pagePadding = 14;
  static const double _contentTopGap = 8;

  List<RoomSummary> _rooms = <RoomSummary>[];
  late final RoomsApi _roomsApi;
  RoomsApiException? _roomsError;
  String? _userId;
  String? _username;
  String? _nickname;
  Timer? _autoRefreshTimer;
  Timer? _emptyStateMessageTimer;
  bool _hasLoadedRooms = false;
  bool _isInitialLoading = false;
  bool _isRefreshing = false;
  bool _showEmptyStateMessage = false;
  int _roomsRequestId = 0;
  EdgeInsets? _stableViewPadding;
  bool _isPageVisible = false;
  bool _roomsLoadInFlight = false;

  @visibleForTesting
  Future<void> loadRoomsForTesting({bool silent = true}) =>
      _loadRooms(silent: silent);

  void showCreateRoomDialog() {
    _showCreateRoomDialog();
  }

  void setPageVisibility(bool visible) {
    if (_isPageVisible == visible) return;
    _isPageVisible = visible;
    if (visible && _userId != null) unawaited(_loadRooms(silent: true));
  }

  void _revealEmptyStateMessage() {
    if (_showEmptyStateMessage) return;
    _emptyStateMessageTimer?.cancel();
    setState(() => _showEmptyStateMessage = true);
    _emptyStateMessageTimer = Timer(_emptyStateMessageDuration, () {
      if (!mounted) return;
      setState(() => _showEmptyStateMessage = false);
    });
  }

  Widget _buildEmptyStateLogo() {
    final ValueListenable<Color>? accent = widget.emptyStateAccent;
    if (accent == null) {
      return _buildEmptyStateLogoWithAccent(
        context,
        UiColorUtils.neutralTopBarAccent,
      );
    }
    return ValueListenableBuilder<Color>(
      valueListenable: accent,
      builder: (BuildContext context, Color color, Widget? child) {
        return _buildEmptyStateLogoWithAccent(context, color);
      },
    );
  }

  Widget _buildEmptyStateLogoWithAccent(BuildContext context, Color accent) {
    // Preserve the crystal highlights while letting the dominant shader accent
    // remain visibly present. A mostly-white tint looked neutral in practice.
    final Color tint = Color.lerp(Colors.white, accent, 0.62)!;
    final int decodeExtent =
        (200 * 1.55 * MediaQuery.devicePixelRatioOf(context)).round();
    return SizedBox(
      width: 200,
      height: 200,
      child: Opacity(
        opacity: 0.58,
        child: Transform.scale(
          scale: 1.55,
          child: Image.asset(
            'assets/icon/rooms_empty_logo.png',
            key: const ValueKey<String>('rooms-empty-state-logo'),
            fit: BoxFit.contain,
            filterQuality: imageFilterQualityForEffectsDisabled(
              performanceEffectsDisabledDependency(context),
            ),
            // The asset is 1000x1000 but draws into 200x200 scaled by 1.55.
            // Decoding it at full size costs ~4 MB of raster cache for a
            // decorative logo; cap the decode at the pixels actually painted.
            cacheWidth: decodeExtent,
            cacheHeight: decodeExtent,
            color: tint,
            colorBlendMode: BlendMode.modulate,
            excludeFromSemantics: true,
          ),
        ),
      ),
    );
  }

  Widget _buildInteractiveEmptyState() {
    return Semantics(
      button: !_showEmptyStateMessage,
      label: _showEmptyStateMessage
          ? 'Список комнат пуст. Проверьте подключение к интернету или отключите VPN'
          : 'Показать информацию о списке комнат',
      child: GestureDetector(
        key: const ValueKey<String>('rooms-empty-state-action'),
        behavior: HitTestBehavior.translucent,
        onTap: _showEmptyStateMessage ? null : _revealEmptyStateMessage,
        child: SizedBox(
          width: 300,
          height: 200,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              AnimatedOpacity(
                key: const ValueKey<String>('rooms-empty-state-logo-opacity'),
                opacity: _showEmptyStateMessage ? 0 : 1,
                duration: const Duration(milliseconds: 800),
                curve: Curves.easeInOutSine,
                child: IgnorePointer(
                  ignoring: _showEmptyStateMessage,
                  child: _buildEmptyStateLogo(),
                ),
              ),
              AnimatedOpacity(
                key: const ValueKey<String>(
                  'rooms-empty-state-message-opacity',
                ),
                opacity: _showEmptyStateMessage ? 1 : 0,
                duration: const Duration(milliseconds: 800),
                curve: Curves.easeInOutSine,
                child: IgnorePointer(
                  ignoring: !_showEmptyStateMessage,
                  child: Text(
                    'Список комнат пуст.\nПроверьте подключение к интернету\nили отключите VPN',
                    key: const ValueKey<String>('rooms-empty-state-message'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Colors.white60,
                      fontSize: 14,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    AuthService.instance.addListener(_handleAuthSessionChanged);
    _roomsApi = widget.roomsApi ?? RoomsApi();
    if (widget.roomsApi == null) {
      _initUser();
    } else {
      _isInitialLoading = true;
      unawaited(_loadRooms());
    }
    WidgetsBinding.instance.addObserver(this);
    // Автообновление комнат каждую минуту
    _autoRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted &&
          shouldAutoRefreshRooms(
            isVisible: _isPageVisible,
            hasUser: _userId != null || widget.roomsApi != null,
            appActive: _appActive,
          )) {
        unawaited(_loadRooms(silent: true));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool active =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (active == _appActive) return;
    _appActive = active;
    // Coming back after a while: the list may be stale, refresh it once
    // instead of waiting for the next minute tick.
    if (active &&
        mounted &&
        shouldAutoRefreshRooms(
          isVisible: _isPageVisible,
          hasUser: _userId != null || widget.roomsApi != null,
        )) {
      unawaited(_loadRooms(silent: true));
    }
  }

  void _handleAuthSessionChanged() {
    unawaited(_refreshAuthenticatedUser());
  }

  Future<void> _refreshAuthenticatedUser() async {
    final String? remoteUserId = AuthService.instance.userId;
    final String? username = await getUsername();
    final String? nickname = await getNickname();
    if (!mounted) return;
    final bool gainedRemoteSession = _userId == null && remoteUserId != null;
    setState(() {
      _userId = remoteUserId;
      _username = username;
      _nickname = nickname;
    });
    if (gainedRemoteSession) unawaited(_loadRooms());
  }

  Future<void> _initUser() async {
    _userId = AuthService.instance.userId;
    _username = await getUsername();
    _nickname = await getNickname();
    if (mounted) {
      if (_userId == null) {
        setState(() {
          _hasLoadedRooms = true;
          _isInitialLoading = false;
        });
      } else {
        setState(() {
          _isInitialLoading = true;
        });
        _loadRooms();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AuthService.instance.removeListener(_handleAuthSessionChanged);
    _autoRefreshTimer?.cancel();
    _emptyStateMessageTimer?.cancel();
    super.dispose();
  }

  String _userFriendlyError(Object error) {
    if (error is RoomsApiException) return error.userMessage;
    final String raw = error.toString();
    final String text = raw.toLowerCase();
    final bool looksLikeNetworkFailure =
        text.contains('socketexception') ||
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
    if (_roomsLoadInFlight) return;
    _roomsLoadInFlight = true;
    if (widget.roomsApi == null && AuthService.instance.userId == null) {
      if (mounted) {
        setState(() {
          _rooms = <RoomSummary>[];
          _roomsError = null;
          _hasLoadedRooms = true;
          _isInitialLoading = false;
          _isRefreshing = false;
        });
      }
      _roomsLoadInFlight = false;
      return;
    }
    final int requestId = ++_roomsRequestId;
    if (!silent && mounted) {
      setState(() {
        _roomsError = null;
        if (_hasLoadedRooms) {
          _isRefreshing = true;
        } else {
          _isInitialLoading = true;
        }
      });
    }
    try {
      final List<RoomSummary> loadedRooms = await _roomsApi.listRooms();
      if (!mounted || requestId != _roomsRequestId) return;
      setState(() {
        final Map<String, RoomSummary> previousById = <String, RoomSummary>{
          for (final RoomSummary room in _rooms) room.id: room,
        };
        final List<RoomSummary> newRooms = loadedRooms.map((RoomSummary room) {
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

        _rooms = newRooms;
        _roomsError = null;
      });
    } on RoomsApiException catch (error) {
      if (!mounted || requestId != _roomsRequestId) return;
      setState(() => _roomsError = error);
    } finally {
      _roomsLoadInFlight = false;
      if (mounted && requestId == _roomsRequestId) {
        setState(() {
          _hasLoadedRooms = true;
          _isInitialLoading = false;
          _isRefreshing = false;
        });
      }
    }
  }

  /// Loading placeholder for the rooms list.
  ///
  /// The request may return no rooms at all, so a card-shaped skeleton would
  /// promise content that never exists. An honest spinner is the owner's
  /// preference wherever nothing is guaranteed.
  Widget _buildRoomsLoadingSkeleton() {
    return ListView(
      key: const ValueKey<String>('rooms-loading-skeleton'),
      physics: const NeverScrollableScrollPhysics(),
      children: const <Widget>[
        SizedBox(height: 64),
        Center(
          child: SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
        SizedBox(height: 14),
        Center(
          child: Text(
            'Загружаю комнаты…',
            style: TextStyle(color: Colors.white54, fontSize: 13),
          ),
        ),
      ],
    );
  }

  Widget _buildRoomsErrorState(RoomsApiException error) {
    return Center(
      key: const ValueKey<String>('rooms-error-state'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                error.kind == RoomsApiErrorKind.unauthorized
                    ? Icons.lock_clock_rounded
                    : Icons.cloud_off_rounded,
                size: 46,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 16),
              Text(
                'Не удалось загрузить комнаты',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                error.userMessage,
                key: const ValueKey<String>('rooms-error-message'),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                key: const ValueKey<String>('rooms-retry-button'),
                onPressed: _loadRooms,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRoomsErrorBanner(RoomsApiException error) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        key: const ValueKey<String>('rooms-error-banner'),
        color: Theme.of(
          context,
        ).colorScheme.errorContainer.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.only(left: 14, top: 8, bottom: 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${error.userMessage} Показан последний полученный список.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: 'Повторить загрузку комнат',
                onPressed: _loadRooms,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _createRoom({
    required bool isPrivate,
    required String name,
    String? password,
  }) async {
    if (_userId == null) {
      _showRoomError('Сессия истекла. Войдите снова.');
      return;
    }
    final String roomName = name.trim().isEmpty ? 'Новая комната' : name.trim();
    try {
      final CreatedRoom created = await _roomsApi.createRoom(
        name: roomName,
        isPrivate: isPrivate,
        password: password,
      );
      final String roomId = created.id;
      final String serverName = created.name;
      // Если сервер вернул ID вместо названия, используем локальное название
      final String createdName =
          serverName.isEmpty || serverName.startsWith('room_')
          ? roomName
          : serverName;
      if (!mounted) return;
      setState(() {
        final bool alreadyExists = _rooms.any(
          (RoomSummary room) => room.id == roomId,
        );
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
        username: _username ?? '',
        nickname: _nickname ?? '',
        password: isPrivate ? password : null,
      );

      if (!mounted) return;
      if (!controller.hasActiveRoom) {
        _showRoomError(controller.lastError ?? 'Не удалось войти в комнату');
        return;
      }

      await widget.onOpenFullPlayer();
    } catch (e) {
      final String message = _userFriendlyError(e);
      _showRoomError(message.isEmpty ? 'Сервер недоступен' : message);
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

    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setLocalState) {
            return GlassDialog(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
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
                          : const SizedBox(
                              key: ValueKey<String>('password-hidden'),
                            ),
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
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (BuildContext context) {
        return GlassDialog(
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
        );
      },
    );
  }

  void _showRoomError(String message) {
    if (!mounted || message.isEmpty) return;
    showResonanseToast(context, message);
  }

  Future<void> _openRoom(RoomSummary room) async {
    final RoomController controller = context.read<RoomController>();
    final String? password = room.isPrivate
        ? await _askPrivateRoomPassword(room)
        : null;
    if (room.isPrivate && (password == null || password.isEmpty)) {
      return;
    }

    await controller.joinRoom(
      roomId: room.id,
      roomName: room.name,
      userId: _userId!,
      username: _username ?? '',
      nickname: _nickname ?? '',
      password: password,
    );

    if (!mounted) return;
    if (!controller.hasActiveRoom) {
      _showRoomError(controller.lastError ?? 'Не удалось войти в комнату');
      return;
    }

    await widget.onOpenFullPlayer();

    if (mounted) {
      await _loadRooms();
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<RoomSummary> visibleRooms = _rooms;
    // Some Android versions temporarily change the reported navigation inset
    // while animating the IME. Capturing the page geometry once keeps the empty
    // state pinned to the same content-space center throughout that animation.
    final EdgeInsets viewPadding = _stableViewPadding ??=
        MediaQuery.viewPaddingOf(context);
    // The page body is extended behind both bars. Bound the empty state to the
    // actual content viewport between them; the mini-player is intentionally
    // not part of this calculation.
    final double emptyStateTop =
        _topBarHeight + viewPadding.top - _pagePadding - _contentTopGap;
    final double emptyStateBottom =
        _bottomNavigationBarHeight + viewPadding.bottom - _pagePadding;

    // Not Consumer2. RoomController notifies from ~38 places — every chat
    // message and participant update included — and this screen only needs the
    // active room's track label plus the mini-player bit. Selecting those
    // fields keeps a busy chat from rebuilding the whole room list.
    final ({String? activeRoomId, String? trackTitle, String? trackArtist})
    roomBits = context
        .select<
          RoomController,
          ({String? activeRoomId, String? trackTitle, String? trackArtist})
        >(
          (RoomController room) => (
            activeRoomId: room.activeRoomId,
            trackTitle: room.currentTrackTitle,
            trackArtist: room.currentTrackArtist,
          ),
        );
    final bool hasMiniPlayer =
        roomBits.activeRoomId != null ||
        context.select<LocalPlayerController, bool>(
          (LocalPlayerController player) => player.hasTrack,
        );
    final bool shouldApplyPadding = visibleRooms.isNotEmpty && hasMiniPlayer;

    return Builder(
      builder: (BuildContext context) {
        return Padding(
          padding: EdgeInsets.only(
            left: _pagePadding,
            right: _pagePadding,
            top: _pagePadding,
            bottom: shouldApplyPadding ? 78 : _pagePadding,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SizedBox(height: _contentTopGap),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 400),
                  reverseDuration: const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder:
                      (Widget child, Animation<double> animation) {
                        return FadeTransition(
                          opacity: animation,
                          child: SlideTransition(
                            position: Tween<Offset>(
                              begin: const Offset(0, 0.018),
                              end: Offset.zero,
                            ).animate(animation),
                            child: child,
                          ),
                        );
                      },
                  child: _isInitialLoading
                      ? ShimmerLoading(
                          key: const ValueKey<String>('rooms-loading-content'),
                          child: _buildRoomsLoadingSkeleton(),
                        )
                      : _roomsError != null && visibleRooms.isEmpty
                      ? _buildRoomsErrorState(_roomsError!)
                      : Column(
                          key: const ValueKey<String>('rooms-content-ready'),
                          children: <Widget>[
                            if (_roomsError != null)
                              _buildRoomsErrorBanner(_roomsError!),
                            Expanded(
                              child: Stack(
                                children: <Widget>[
                                  Positioned.fill(
                                    child: RefreshIndicator.noSpinner(
                                      onRefresh: _loadRooms,
                                      child: ShimmerLoading(
                                        enabled: _isRefreshing,
                                        // Every room card is a glass panel.
                                        // Without a shared backdrop each
                                        // visible card costs its own
                                        // full blur pass per frame; grouped
                                        // filters are blurred once by the
                                        // engine with an identical result.
                                        // Safe here because list rows never
                                        // overlap each other.
                                        child: BackdropGroup(
                                          child: ListView.builder(
                                            physics:
                                                const AlwaysScrollableScrollPhysics(
                                                  parent:
                                                      BouncingScrollPhysics(),
                                                ), // 🎯 PHYSICS: iOS-стиль отскока для вертикального скролла
                                            itemCount: visibleRooms.length,
                                            itemBuilder: (BuildContext context, int index) {
                                              final RoomSummary room =
                                                  visibleRooms[index];
                                              final bool isActive =
                                                  roomBits.activeRoomId ==
                                                  room.id;

                                              // Если это активная комната, используем метаданные из RoomController
                                              final String displayTrackLabel =
                                                  isActive &&
                                                      roomBits.trackTitle !=
                                                          null
                                                  ? '${roomBits.trackArtist ?? ''} ${roomBits.trackArtist != null ? '- ' : ''}${roomBits.trackTitle}'
                                                        .trim()
                                                  : room.trackLabel;

                                              return Padding(
                                                padding: const EdgeInsets.only(
                                                  bottom: 12,
                                                ), // 🎯 SPACING: Отступ снизу карточки комнаты
                                                child: BlurredContainer(
                                                  grouped: true,
                                                  sigma: UIConstants.blurSigma,
                                                  opacity: isActive
                                                      ? UIConstants
                                                                .blurOpacity *
                                                            2
                                                      : UIConstants.blurOpacity,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        UIConstants
                                                            .borderRadiusMedium,
                                                      ),
                                                  border: isActive
                                                      ? Border.all(
                                                          color: Colors.white
                                                              .withValues(
                                                                alpha: UIConstants
                                                                    .borderOpacity,
                                                              ),
                                                          width: UIConstants
                                                              .borderWidth,
                                                        )
                                                      : Border.all(
                                                          color: Colors.white
                                                              .withValues(
                                                                alpha: UIConstants
                                                                    .borderOpacity,
                                                              ),
                                                          width: UIConstants
                                                              .borderWidth,
                                                        ),
                                                  child: InkWell(
                                                    onTap: () =>
                                                        _openRoom(room),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          UIConstants
                                                              .borderRadiusMedium,
                                                        ),
                                                    child: Padding(
                                                      padding: const EdgeInsets.all(
                                                        18,
                                                      ), // 🎯 PADDING: Внутренний отступ карточки комнаты
                                                      child: Row(
                                                        children: <Widget>[
                                                          Container(
                                                            width: 48,
                                                            height: 48,
                                                            decoration: BoxDecoration(
                                                              color: Colors
                                                                  .white
                                                                  .withValues(
                                                                    alpha: 0.1,
                                                                  ),
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    12,
                                                                  ),
                                                            ),
                                                            child: Icon(
                                                              room.isPrivate
                                                                  ? Icons
                                                                        .lock_rounded
                                                                  : Icons
                                                                        .public_rounded,
                                                              color: Theme.of(context)
                                                                  .colorScheme
                                                                  .onSurfaceVariant,
                                                              size: 24,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 16,
                                                          ),
                                                          Expanded(
                                                            child: Column(
                                                              crossAxisAlignment:
                                                                  CrossAxisAlignment
                                                                      .start,
                                                              mainAxisSize:
                                                                  MainAxisSize
                                                                      .min,
                                                              children: <Widget>[
                                                                Text(
                                                                  room.name,
                                                                  style: Theme.of(
                                                                    context,
                                                                  ).textTheme.titleMedium,
                                                                ),
                                                                const SizedBox(
                                                                  height: 6,
                                                                ),
                                                                Row(
                                                                  children: <Widget>[
                                                                    Icon(
                                                                      Icons
                                                                          .music_note_rounded,
                                                                      size: 16,
                                                                      color: Theme.of(
                                                                        context,
                                                                      ).colorScheme.onSurfaceVariant,
                                                                    ),
                                                                    const SizedBox(
                                                                      width: 6,
                                                                    ),
                                                                    Expanded(
                                                                      child: Text(
                                                                        displayTrackLabel,
                                                                        maxLines:
                                                                            1,
                                                                        overflow:
                                                                            TextOverflow.ellipsis,
                                                                        style:
                                                                            Theme.of(
                                                                              context,
                                                                            ).textTheme.bodySmall?.copyWith(
                                                                              color: Theme.of(
                                                                                context,
                                                                              ).colorScheme.onSurfaceVariant,
                                                                            ),
                                                                      ),
                                                                    ),
                                                                  ],
                                                                ),
                                                                const SizedBox(
                                                                  height: 4,
                                                                ),
                                                                Row(
                                                                  children: <Widget>[
                                                                    Icon(
                                                                      Icons
                                                                          .person_rounded,
                                                                      size: 16,
                                                                      color: Theme.of(
                                                                        context,
                                                                      ).colorScheme.onSurfaceVariant,
                                                                    ),
                                                                    const SizedBox(
                                                                      width: 6,
                                                                    ),
                                                                    Text(
                                                                      '${room.participantsCount} ${_participantsLabel(room.participantsCount)}',
                                                                      style: Theme.of(context)
                                                                          .textTheme
                                                                          .bodySmall
                                                                          ?.copyWith(
                                                                            color: Theme.of(
                                                                              context,
                                                                            ).colorScheme.onSurfaceVariant,
                                                                          ),
                                                                    ),
                                                                  ],
                                                                ),
                                                              ],
                                                            ),
                                                          ),
                                                          Icon(
                                                            Icons
                                                                .chevron_right_rounded,
                                                            color: Theme.of(context)
                                                                .colorScheme
                                                                .onSurfaceVariant,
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
                                    ),
                                  ),
                                  if (visibleRooms.isEmpty)
                                    Positioned(
                                      top: emptyStateTop,
                                      bottom: emptyStateBottom,
                                      left: 0,
                                      right: 0,
                                      child: Center(
                                        key: const ValueKey<String>(
                                          'rooms-empty-state-center',
                                        ),
                                        child: _buildInteractiveEmptyState(),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
