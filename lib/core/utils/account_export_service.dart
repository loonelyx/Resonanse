import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'resonanse_api_client.dart';

enum AccountExportResult { shared, tooLarge, rejected, unavailable }

typedef AccountExportGet = Future<http.Response> Function(String path);
typedef AccountExportShare = Future<bool> Function(String json);

class AccountExportService {
  AccountExportService._();

  static const int maxExportBytes = 8 * 1024 * 1024;
  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/account_export',
  );

  static Future<AccountExportResult> exportAndShare({
    AccountExportGet? getRequest,
    AccountExportShare? share,
  }) async {
    try {
      final http.Response response =
          await (getRequest ?? ResonanseApiClient.get)('/account/export');
      if (response.statusCode == 413) return AccountExportResult.tooLarge;
      if (response.statusCode != 200) return AccountExportResult.rejected;
      final List<int> bytes = utf8.encode(response.body);
      if (bytes.isEmpty || bytes.length > maxExportBytes) {
        return AccountExportResult.tooLarge;
      }
      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map ||
          decoded['schemaVersion'] != 1 ||
          decoded['data'] is! Map) {
        return AccountExportResult.rejected;
      }
      final bool shared = await (share ?? _shareJson)(response.body);
      return shared
          ? AccountExportResult.shared
          : AccountExportResult.unavailable;
    } catch (_) {
      return AccountExportResult.unavailable;
    }
  }

  static Future<bool> _shareJson(String json) async {
    try {
      return await _channel.invokeMethod<bool>('shareJson', <String, String>{
            'json': json,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
