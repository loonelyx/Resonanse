import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/constants.dart';
import '../../core/network/proxy_settings_service.dart';
import '../../core/utils/device_performance_service.dart';
import '../../core/utils/library_preferences_service.dart';
import '../../core/utils/performance_mode_service.dart';
import 'blurred_container.dart';

/// Opens the settings sheet ("Настройки") shown from the library tab's gear
/// button: light mode + the user-configured proxy for SoundCloud traffic.
Future<void> showPerformanceSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (BuildContext sheetContext) {
      return const PerformanceSettingsSheet();
    },
  );
}

class PerformanceSettingsSheet extends StatelessWidget {
  const PerformanceSettingsSheet({super.key});

  static const BorderRadius sheetBorderRadius = BorderRadius.vertical(
    top: Radius.circular(26),
  );

  @override
  Widget build(BuildContext context) {
    final PerformanceModeService service = context
        .watch<PerformanceModeService>();
    final bool lowPerformanceGlass = DevicePerformanceService.isLowEndDevice;

    return BlurredContainer(
      sigma: lowPerformanceGlass ? 2 : UIConstants.blurSigma,
      opacity: lowPerformanceGlass ? 0.66 : 0.44,
      borderRadius: sheetBorderRadius,
      border: Border.all(
        color: Colors.white.withValues(alpha: 0.12),
        width: UIConstants.borderWidth,
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: Color(0x1A25252D),
          borderRadius: sheetBorderRadius,
        ),
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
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
                  Expanded(
                    child: Text(
                      'Настройки',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: service.lightModeEnabled,
                onChanged: (bool value) => service.setLightMode(value),
                title: const Text(
                  'Для слабых устройств',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Отключает анимированный фон и размытия, заменяя их тёмной '
                  'заливкой. Экономит заряд и ускоряет работу на слабых '
                  'телефонах.',
                ),
              ),
              const SizedBox(height: 12),
              const _LibrarySection(),
              const SizedBox(height: 12),
              const _ProxySection(),
            ],
          ),
        ),
      ),
    );
  }
}

class _LibrarySection extends StatelessWidget {
  const _LibrarySection();

  @override
  Widget build(BuildContext context) {
    final LibraryPreferencesService preferences = context
        .watch<LibraryPreferencesService>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Divider(color: Colors.white.withValues(alpha: 0.08), height: 32),
        Text(
          'Библиотека',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: preferences.deviceTracksInRecent,
          onChanged: (bool value) => preferences.setDeviceTracksInRecent(value),
          title: const Text(
            'Добавлять треки с устройства в Недавно прослушанные',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: const Text(
            'История копится в любом случае — переключатель лишь показывает '
            'локальные файлы в разделе.',
          ),
        ),
      ],
    );
  }
}

class _ProxySection extends StatefulWidget {
  const _ProxySection();

  @override
  State<_ProxySection> createState() => _ProxySectionState();
}

class _ProxySectionState extends State<_ProxySection> {
  late final TextEditingController _urlController;
  bool _testing = false;
  ProxyProbeResult? _probeResult;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(
      text: context.read<ProxySettingsService>().url,
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _testProxy() async {
    setState(() {
      _testing = true;
      _probeResult = null;
    });
    try {
      final ProxyProbeResult result = await probeProxy(_urlController.text);
      if (!mounted) return;
      setState(() => _probeResult = result);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ProxySettingsService proxy = context.watch<ProxySettingsService>();
    final String? validationError = validateProxyUrl(_urlController.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Divider(color: Colors.white.withValues(alpha: 0.08), height: 32),
        Row(
          children: <Widget>[
            Text(
              'Прокси',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.1),
                  width: 1,
                ),
              ),
              child: Text(
                // Shows the type detected from the address; the proxy can be
                // HTTP CONNECT, HTTPS CONNECT or SOCKS5 (with a login).
                proxy.endpoint?.type.label ?? 'HTTP · SOCKS5',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Colors.white.withValues(alpha: 0.45),
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                ),
              ),
            ),
            const Spacer(),
            Switch(
              value: proxy.enabled,
              onChanged: (bool value) => proxy.setEnabled(value),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Если треки и обложки SoundCloud не загружаются без VPN, укажите '
          'адрес прокси — весь трафик каталога, включая воспроизведение, '
          'пойдёт через него. Сервер Resonanse остаётся прямым. Форматы: '
          'http://хост:порт, https://хост:порт, socks5://хост:порт, при '
          'необходимости с логин:пароль@ перед хостом.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Colors.white.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _urlController,
          enabled: proxy.enabled,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Адрес прокси',
            hintText: 'socks5://192.168.1.2:1080',
            errorText: validationError,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (String value) {
            proxy.setUrl(value);
            setState(() => _probeResult = null);
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed:
                    (proxy.enabled && validationError == null && !_testing)
                    ? _testProxy
                    : null,
                icon: _testing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering_rounded, size: 18),
                label: Text(_testing ? 'Проверяю…' : 'Проверить подключение'),
              ),
            ),
          ],
        ),
        if (_probeResult != null) ...<Widget>[
          const SizedBox(height: 6),
          _ProbeResultRow(result: _probeResult!),
        ],
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: proxy.proxyCovers,
          onChanged: proxy.isActive
              ? (bool value) => proxy.setProxyCovers(value)
              : null,
          title: const Text(
            'Проксировать обложки',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: proxy.proxyTracks,
          onChanged: proxy.isActive
              ? (bool value) => proxy.setProxyTracks(value)
              : null,
          title: const Text(
            'Проксировать треки и поиск',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

class _ProbeResultRow extends StatelessWidget {
  const _ProbeResultRow({required this.result});

  final ProxyProbeResult result;

  @override
  Widget build(BuildContext context) {
    if (!result.validFormat) {
      return _row(
        Icons.error_outline_rounded,
        Colors.orangeAccent,
        'Неверный формат адреса',
      );
    }
    if (result.reachable) {
      return _row(
        Icons.check_circle_outline_rounded,
        Colors.greenAccent,
        'Прокси работает (HTTP ${result.httpStatus ?? "ок"})',
      );
    }
    return _row(
      Icons.cancel_outlined,
      Colors.redAccent,
      'Прокси недоступен${result.error == null ? '' : ': ${result.error}'}',
    );
  }

  Widget _row(IconData icon, Color color, String text) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: color.withValues(alpha: 0.9)),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}
