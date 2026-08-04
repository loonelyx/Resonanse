import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:resonanse/core/utils/account_export_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'valid account export is passed to the Android share boundary',
    () async {
      final String export = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'exportedAt': '2026-08-03T00:00:00.000Z',
        'data': <String, dynamic>{
          'profile': <String, dynamic>{'user_id': 'user-1'},
        },
      });
      String? shared;

      final AccountExportResult result =
          await AccountExportService.exportAndShare(
            getRequest: (String path) async {
              expect(path, '/account/export');
              return http.Response(export, 200);
            },
            share: (String json) async {
              shared = json;
              return true;
            },
          );

      expect(result, AccountExportResult.shared);
      expect(shared, export);
    },
  );

  test('oversized and malformed account exports never reach sharing', () async {
    var shares = 0;
    Future<bool> share(String _) async {
      shares += 1;
      return true;
    }

    expect(
      await AccountExportService.exportAndShare(
        getRequest: (_) async => http.Response('{"wrong":true}', 200),
        share: share,
      ),
      AccountExportResult.rejected,
    );
    expect(
      await AccountExportService.exportAndShare(
        getRequest: (_) async => http.Response(
          jsonEncode(<String, dynamic>{'code': 'account_export_too_large'}),
          413,
        ),
        share: share,
      ),
      AccountExportResult.tooLarge,
    );
    expect(shares, 0);
  });
}
