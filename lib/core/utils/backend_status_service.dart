import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'app_version.dart';
import 'error_log_service.dart';
import 'resonanse_api_client.dart';

class BackendStatus {
  const BackendStatus({
    required this.ok,
    required this.protocolVersion,
    required this.minSupportedProtocolVersion,
    required this.latestAppBuild,
    required this.serverTime,
    this.updateUrl,
  });

  final bool ok;
  final int protocolVersion;
  final int minSupportedProtocolVersion;
  final String latestAppBuild;
  final int serverTime;
  final String? updateUrl;

  bool get isProtocolSupported =>
      AppVersion.protocolVersion >= minSupportedProtocolVersion;

  bool get isAppOutdated => latestAppBuild != AppVersion.build;

  factory BackendStatus.fromJson(Map<String, dynamic> json) {
    return BackendStatus(
      ok: json['ok'] as bool? ?? false,
      protocolVersion: (json['protocolVersion'] as num?)?.round() ?? 0,
      minSupportedProtocolVersion:
          (json['minSupportedProtocolVersion'] as num?)?.round() ?? 1,
      latestAppBuild: json['latestAppBuild']?.toString() ?? AppVersion.build,
      updateUrl: json['updateUrl']?.toString(),
      serverTime: (json['serverTime'] as num?)?.round() ?? 0,
    );
  }
}

class BackendStatusService extends ChangeNotifier {
  BackendStatus? _status;
  String? _error;
  bool _isChecking = false;
  bool _isUpdateNoticeDismissed = false;

  BackendStatus? get status => _status;
  String? get error => _error;
  bool get isChecking => _isChecking;
  bool get isReady => _status?.isProtocolSupported ?? true;
  bool get shouldShowUpdateNotice =>
      (_status?.isAppOutdated ?? false) &&
      (_status?.isProtocolSupported ?? true) &&
      !_isUpdateNoticeDismissed;

  void dismissUpdateNotice() {
    _isUpdateNoticeDismissed = true;
    notifyListeners();
  }

  Future<void> check() async {
    if (_isChecking) return;

    _isChecking = true;
    _error = null;
    notifyListeners();

    try {
      final response = await ResonanseApiClient.get('/status');
      if (response.statusCode != 200) {
        throw Exception('Status HTTP ${response.statusCode}');
      }
      final Map<String, dynamic> json =
          jsonDecode(response.body) as Map<String, dynamic>;
      _status = BackendStatus.fromJson(json);
      _isUpdateNoticeDismissed = false;

      if (!_status!.isProtocolSupported) {
        _error = 'Эта сборка больше не поддерживается сервером. Обновите приложение.';
      }
    } catch (e, stackTrace) {
      _error = 'Не удалось проверить состояние сервера';
      await ErrorLogService.record('BackendStatusService.check', e, stackTrace);
    } finally {
      _isChecking = false;
      notifyListeners();
    }
  }
}
