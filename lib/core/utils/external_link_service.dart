import 'package:flutter/services.dart';

class ExternalLinkService {
  ExternalLinkService._();

  static const MethodChannel _channel = MethodChannel(
    'com.resonanse.app/external_links',
  );

  static Future<bool> openHttpsUrl(String? rawUrl) async {
    final Uri? uri = rawUrl == null ? null : Uri.tryParse(rawUrl);
    if (uri == null || uri.scheme != 'https') return false;

    try {
      return await _channel.invokeMethod<bool>('openHttpsUrl', <String, String>{
            'url': uri.toString(),
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
