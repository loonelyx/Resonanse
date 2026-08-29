import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/utils/app_version.dart';
import '../../core/utils/backend_status_service.dart';
import '../../core/utils/device_performance_service.dart';
import '../../core/utils/external_link_service.dart';
import '../../core/utils/ui_color_utils.dart';
import '../../features/rooms/room_controller.dart';
import 'blurred_container.dart';

enum AppStatusOrbKind { checking, offline, syncing, slow, stable }

@visibleForTesting
AppStatusOrbKind resolveAppStatusOrbKind({
  required bool initialCheck,
  required bool checking,
  required bool connected,
  required bool hasRoom,
  required bool roomConnected,
  required bool roomInSync,
  required bool playbackSuppressed,
  required int? latencyMs,
}) {
  if (initialCheck || (checking && !connected)) {
    return AppStatusOrbKind.checking;
  }
  if (!connected) return AppStatusOrbKind.offline;
  if (hasRoom && (!roomConnected || !roomInSync || playbackSuppressed)) {
    return AppStatusOrbKind.syncing;
  }
  if (latencyMs != null && latencyMs > 350) {
    return AppStatusOrbKind.slow;
  }
  return AppStatusOrbKind.stable;
}

typedef _StatusOrbViewData = ({AppStatusOrbKind kind, bool updateAvailable});

typedef _StatusSheetViewData = ({
  BackendStatus? status,
  bool initialCheck,
  bool checking,
  bool connected,
  int? latencyMs,
  bool hasRoom,
  bool roomConnected,
  bool roomInSync,
  bool playbackSuppressed,
});

class AppStatusOrb extends StatelessWidget {
  const AppStatusOrb({
    this.accentColor = UiColorUtils.neutralTopBarAccent,
    this.onDetailsVisibilityChanged,
    super.key,
  });

  final Color accentColor;
  final ValueChanged<bool>? onDetailsVisibilityChanged;

  @override
  Widget build(BuildContext context) {
    return Selector2<BackendStatusService, RoomController, _StatusOrbViewData>(
      selector:
          (
            BuildContext context,
            BackendStatusService backend,
            RoomController room,
          ) {
            final BackendStatus? status = backend.status;
            return (
              kind: resolveAppStatusOrbKind(
                initialCheck: backend.isInitialCheck,
                checking: backend.isChecking,
                connected: backend.isConnected,
                hasRoom: room.hasActiveRoom,
                roomConnected: room.isConnected,
                roomInSync: room.isLocallyInSync,
                playbackSuppressed: room.isPlaybackSuppressed,
                latencyMs: backend.latencyMs,
              ),
              updateAvailable: status?.isAppOutdated ?? false,
            );
          },
      builder: (BuildContext context, _StatusOrbViewData data, Widget? child) {
        final Color moonGlow = Color.lerp(accentColor, Colors.white, 0.16)!;
        return Tooltip(
          message: 'Центр состояния: ${_kindLabel(data.kind)}',
          child: Semantics(
            button: true,
            label: 'Открыть центр состояния. ${_kindLabel(data.kind)}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(_showStatusDetails(context)),
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: _StatusOrbVisual(
                    kind: data.kind,
                    updateAvailable: data.updateAvailable,
                    colorOverride: accentColor,
                    glowColorOverride: moonGlow,
                    highlightStrength: 0.30,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showStatusDetails(BuildContext context) async {
    onDetailsVisibilityChanged?.call(true);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (BuildContext context) => const _StatusDetailsSheet(),
      );
    } finally {
      onDetailsVisibilityChanged?.call(false);
    }
  }
}

class _StatusOrbVisual extends StatefulWidget {
  const _StatusOrbVisual({
    required this.kind,
    required this.updateAvailable,
    this.colorOverride,
    this.glowColorOverride,
    this.highlightStrength = 0.62,
  });

  final AppStatusOrbKind kind;
  final bool updateAvailable;
  final Color? colorOverride;
  final Color? glowColorOverride;
  final double highlightStrength;

  @override
  State<_StatusOrbVisual> createState() => _StatusOrbVisualState();
}

class _StatusOrbVisualState extends State<_StatusOrbVisual>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;

  bool get _shouldPulse => switch (widget.kind) {
    AppStatusOrbKind.checking ||
    AppStatusOrbKind.offline ||
    AppStatusOrbKind.syncing ||
    AppStatusOrbKind.slow => true,
    AppStatusOrbKind.stable => false,
  };

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(_StatusOrbVisual oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind) _syncAnimation();
  }

  void _syncAnimation() {
    final bool animationsEnabled = !MediaQuery.disableAnimationsOf(context);
    if (_shouldPulse && animationsEnabled) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else {
      _pulseController.stop();
      _pulseController.value = 0;
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color color = widget.colorOverride ?? _kindColor(widget.kind);
    final Color glowColor = widget.glowColorOverride ?? color;
    // The orb pulses continuously while the connection is anything but stable,
    // and it lives inside the blurred app bar. Its own layer keeps that pulse
    // from repainting the search pill and the bar's glass beside it.
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _pulseController,
        builder: (BuildContext context, Widget? child) {
          final double pulse = _pulseController.value;
          return Transform.scale(
            scale: 1 + pulse * 0.07,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: <Widget>[
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 450),
                    curve: Curves.easeOutCubic,
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        center: const Alignment(-0.38, -0.42),
                        radius: 0.92,
                        colors: <Color>[
                          Color.lerp(
                            color,
                            Colors.white,
                            widget.highlightStrength,
                          )!,
                          color,
                          Color.lerp(color, Colors.black, 0.32)!,
                        ],
                        stops: const <double>[0, 0.45, 1],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.24),
                        width: 0.7,
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: glowColor.withValues(
                            alpha: 0.24 + pulse * 0.16,
                          ),
                          blurRadius: 8 + pulse * 5,
                          spreadRadius: pulse * 1.2,
                        ),
                      ],
                    ),
                  ),
                  if (widget.updateAvailable)
                    Positioned(
                      right: 0,
                      top: 0,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFFB8A4E8),
                          border: Border.all(
                            color: const Color(0xFF17171C),
                            width: 1.2,
                          ),
                          boxShadow: const <BoxShadow>[
                            BoxShadow(color: Color(0x668B6FD1), blurRadius: 5),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _StatusDetailsSheet extends StatelessWidget {
  const _StatusDetailsSheet();

  @override
  Widget build(BuildContext context) {
    return Selector2<
      BackendStatusService,
      RoomController,
      _StatusSheetViewData
    >(
      selector:
          (
            BuildContext context,
            BackendStatusService backend,
            RoomController room,
          ) => (
            status: backend.status,
            initialCheck: backend.isInitialCheck,
            checking: backend.isChecking,
            connected: backend.isConnected,
            latencyMs: backend.latencyMs,
            hasRoom: room.hasActiveRoom,
            roomConnected: room.isConnected,
            roomInSync: room.isLocallyInSync,
            playbackSuppressed: room.isPlaybackSuppressed,
          ),
      builder:
          (BuildContext context, _StatusSheetViewData viewData, Widget? child) {
            final BackendStatus? status = viewData.status;
            final AppStatusOrbKind kind = resolveAppStatusOrbKind(
              initialCheck: viewData.initialCheck,
              checking: viewData.checking,
              connected: viewData.connected,
              hasRoom: viewData.hasRoom,
              roomConnected: viewData.roomConnected,
              roomInSync: viewData.roomInSync,
              playbackSuppressed: viewData.playbackSuppressed,
              latencyMs: viewData.latencyMs,
            );
            final bool updateAvailable = status?.isAppOutdated ?? false;
            final bool lowPerformanceGlass =
                DevicePerformanceService.isLowEndDevice;
            const BorderRadius sheetBorderRadius = BorderRadius.vertical(
              top: Radius.circular(26),
            );

            return BlurredContainer(
              sigma: lowPerformanceGlass ? 2 : UIConstants.blurSigma,
              opacity: lowPerformanceGlass ? 0.66 : 0.44,
              borderRadius: sheetBorderRadius,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.12),
                width: UIConstants.borderWidth,
              ),
              child: Container(
                constraints: const BoxConstraints(maxHeight: 680),
                decoration: const BoxDecoration(
                  color: Color(0x1A25252D),
                  borderRadius: sheetBorderRadius,
                ),
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: 38,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: <Widget>[
                          _StatusOrbVisual(
                            kind: kind,
                            updateAvailable: updateAvailable,
                          ),
                          const SizedBox(width: 13),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  'Центр состояния',
                                  style: Theme.of(context).textTheme.titleLarge
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _kindLabel(kind),
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(color: _kindColor(kind)),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Закрыть',
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      _StatusInfoRow(
                        icon: Icons.system_update_alt_rounded,
                        label: 'Версия',
                        value: _versionLabel(status),
                        accent: updateAvailable
                            ? const Color(0xFFB8A4E8)
                            : null,
                      ),
                      _StatusInfoRow(
                        icon: Icons.dns_rounded,
                        label: 'Сервер',
                        value: _connectionLabelFromState(viewData),
                        accent: _kindColor(kind),
                      ),
                      _StatusInfoRow(
                        icon: Icons.network_ping_rounded,
                        label: 'Пинг',
                        value: viewData.latencyMs == null
                            ? 'Нет данных'
                            : '${viewData.latencyMs} мс',
                      ),
                      if (viewData.hasRoom)
                        _StatusInfoRow(
                          icon: Icons.sync_rounded,
                          label: 'Комната',
                          value: _roomLabelFromState(viewData),
                        ),
                      const SizedBox(height: 18),
                      Text(
                        'Сейчас в Resonanse',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 10),
                      _UsageGrid(status: status),
                      if (updateAvailable) ...<Widget>[
                        const SizedBox(height: 18),
                        Text(
                          status?.updateMessage ??
                              'Доступна новая сборка ${status?.latestAppBuild}.',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: Colors.white70),
                        ),
                        if (status?.updateUrl != null) ...<Widget>[
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () =>
                                _openUpdate(context, status?.updateUrl),
                            icon: const Icon(Icons.open_in_new_rounded),
                            label: const Text('Открыть обновление'),
                          ),
                        ],
                      ],
                      const SizedBox(height: 20),
                      if (viewData.hasRoom) ...<Widget>[
                        FilledButton.icon(
                          onPressed: viewData.roomConnected
                              ? () => _requestRoomSync(
                                  context,
                                  context.read<RoomController>(),
                                )
                              : null,
                          icon: const Icon(Icons.sync_rounded),
                          label: const Text('Синхронизировать комнату'),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
    );
  }

  void _requestRoomSync(BuildContext context, RoomController room) {
    if (room.isPlaybackSuppressed) {
      room.resumeRoomPlayback();
    } else {
      room.requestSync();
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Запрос синхронизации отправлен')),
    );
  }

  Future<void> _openUpdate(BuildContext context, String? url) async {
    final bool opened = await ExternalLinkService.openHttpsUrl(url);
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть ссылку обновления')),
      );
    }
  }
}

class _StatusInfoRow extends StatelessWidget {
  const _StatusInfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.accent,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 19, color: accent ?? Colors.white60),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: Colors.white70),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: accent ?? Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _UsageGrid extends StatelessWidget {
  const _UsageGrid({required this.status});

  final BackendStatus? status;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: _UsageTile(value: status?.activeUsers ?? 0, label: 'активны'),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _UsageTile(
            value: status?.roomListeners ?? 0,
            label: 'слушают',
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _UsageTile(value: status?.activeRooms ?? 0, label: 'комнат'),
        ),
      ],
    );
  }
}

class _UsageTile extends StatelessWidget {
  const _UsageTile({required this.value, required this.label});

  final int value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Column(
        children: <Widget>[
          Text(
            '$value',
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: Colors.white70),
          ),
        ],
      ),
    );
  }
}

Color _kindColor(AppStatusOrbKind kind) => switch (kind) {
  AppStatusOrbKind.checking => const Color(0xFF91A7D4),
  AppStatusOrbKind.offline => const Color(0xFFD97A7F),
  AppStatusOrbKind.syncing => const Color(0xFF86ACD6),
  AppStatusOrbKind.slow => const Color(0xFFE0B16F),
  AppStatusOrbKind.stable => const Color(0xFF7FC6A4),
};

String _kindLabel(AppStatusOrbKind kind) => switch (kind) {
  AppStatusOrbKind.checking => 'Проверяем соединение',
  AppStatusOrbKind.offline => 'Сервер недоступен',
  AppStatusOrbKind.syncing => 'Требуется синхронизация',
  AppStatusOrbKind.slow => 'Высокая задержка',
  AppStatusOrbKind.stable => 'Соединение стабильно',
};

String _versionLabel(BackendStatus? status) {
  if (status == null) return AppVersion.build;
  if (status.requiresUpdate) return 'Требуется обновление';
  if (status.isAppOutdated) return 'Доступна ${status.latestAppBuild}';
  return 'Текущая версия актуальна';
}

String _connectionLabelFromState(_StatusSheetViewData state) {
  if (state.initialCheck || (state.checking && !state.connected)) {
    return 'Проверяем сервер';
  }
  if (!state.connected) return 'Соединение отсутствует';
  final int? latency = state.latencyMs;
  if (latency == null || latency <= 180) return 'Соединение стабильно';
  if (latency <= 350) return 'Соединение приемлемое';
  return 'Соединение медленное';
}

String _roomLabelFromState(_StatusSheetViewData state) {
  if (!state.roomConnected) return 'Переподключение';
  if (state.playbackSuppressed) {
    return 'Воспроизведение приостановлено системой';
  }
  if (!state.roomInSync) return 'Требуется синхронизация';
  return 'Синхронизирована';
}
