import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'api_config.dart';
import 'soundcloud_client.dart' show soundCloudHttpClientFactory;

typedef ApplicationSupportDirectoryProvider = Future<Directory> Function();
typedef CatalogHttpClientFactory = http.Client Function();

class CatalogAudioCache {
  CatalogAudioCache({
    ApplicationSupportDirectoryProvider supportDirectoryProvider =
        getApplicationSupportDirectory,
    CatalogHttpClientFactory? httpClientFactory,
    this.maxTrackBytes = 256 * 1024 * 1024,
  }) : _supportDirectoryProvider = supportDirectoryProvider,
       // Stream downloads share the tracks proxy scope with search/resolve.
       _httpClientFactory = httpClientFactory ?? soundCloudHttpClientFactory;

  static final CatalogAudioCache instance = CatalogAudioCache();

  final ApplicationSupportDirectoryProvider _supportDirectoryProvider;
  final CatalogHttpClientFactory _httpClientFactory;
  final int maxTrackBytes;

  Future<String> download({
    required String accountId,
    required String catalogId,
    required String url,
  }) async {
    final String normalizedAccountId = accountId.trim();
    final String normalizedCatalogId = catalogId.trim();
    if (normalizedAccountId.isEmpty || normalizedCatalogId.isEmpty) {
      throw const FormatException('Не указан аккаунт или трек для загрузки');
    }

    final Uri mediaUri = Uri.parse(url);
    if (!_isAllowedMediaUri(mediaUri)) {
      throw const FormatException('SoundCloud вернул недопустимый аудиофайл');
    }

    final Directory accountDirectory = await _accountDirectory(
      normalizedAccountId,
      create: true,
    );
    final String stem = _storageSegment(normalizedCatalogId);
    final File temporaryFile = File(
      p.join(
        accountDirectory.path,
        '.$stem-${DateTime.now().microsecondsSinceEpoch}.part',
      ),
    );
    final http.Client client = _httpClientFactory();
    IOSink? sink;
    try {
      final http.Request request = http.Request('GET', mediaUri)
        ..headers.addAll(const <String, String>{
          'accept': 'audio/mpeg,audio/mp4,audio/aac,audio/ogg,*/*;q=0.1',
          'user-agent': 'Resonanse/1.0 Android',
        });
      final http.StreamedResponse response = await client
          .send(request)
          .timeout(const Duration(seconds: 20));
      final Uri reportedUri = response.request?.url ?? mediaUri;
      if (!_isAllowedMediaUri(reportedUri)) {
        throw const FormatException(
          'SoundCloud перенаправил загрузку на недопустимый адрес',
        );
      }
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'SoundCloud не отдал аудиофайл (${response.statusCode})',
          uri: reportedUri,
        );
      }

      final int? contentLength = response.contentLength;
      if (contentLength != null && contentLength > maxTrackBytes) {
        throw const FileSystemException('Трек слишком большой для офлайн-кэша');
      }
      final String extension = _extensionFor(
        response.headers['content-type'],
        reportedUri,
      );
      if (extension.isEmpty) {
        throw const FormatException(
          'SoundCloud не предоставил загружаемый аудиоформат',
        );
      }

      sink = temporaryFile.openWrite(mode: FileMode.writeOnly);
      var receivedBytes = 0;
      await for (final List<int> chunk in response.stream.timeout(
        const Duration(seconds: 30),
      )) {
        receivedBytes += chunk.length;
        if (receivedBytes > maxTrackBytes) {
          throw const FileSystemException(
            'Трек слишком большой для офлайн-кэша',
          );
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (receivedBytes == 0) {
        throw const FileSystemException('SoundCloud вернул пустой аудиофайл');
      }

      final File targetFile = File(
        p.join(accountDirectory.path, '$stem.$extension'),
      );
      for (final String candidateExtension in _supportedExtensions) {
        final File candidate = File(
          p.join(accountDirectory.path, '$stem.$candidateExtension'),
        );
        if (await candidate.exists()) await candidate.delete();
      }
      await temporaryFile.rename(targetFile.path);
      return targetFile.path;
    } finally {
      try {
        await sink?.close();
      } catch (_) {
        // Preserve the original download failure.
      }
      client.close();
      try {
        if (await temporaryFile.exists()) await temporaryFile.delete();
      } catch (_) {
        // A stale partial is ignored and never referenced by the library.
      }
    }
  }

  Future<void> clearAccount(String accountId) async {
    final String normalized = accountId.trim();
    if (normalized.isEmpty) return;
    final Directory directory = await _accountDirectory(
      normalized,
      create: false,
    );
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  Future<Directory> _accountDirectory(
    String accountId, {
    required bool create,
  }) async {
    final Directory root = await _supportDirectoryProvider();
    final Directory result = Directory(
      p.join(
        root.path,
        'catalog_audio',
        'accounts',
        _storageSegment(accountId),
      ),
    );
    if (create && !await result.exists()) await result.create(recursive: true);
    return result;
  }

  static String _storageSegment(String value) =>
      base64Url.encode(utf8.encode(value.trim())).replaceAll('=', '');

  static String _extensionFor(String? rawContentType, Uri uri) {
    final String contentType = (rawContentType ?? '')
        .split(';')
        .first
        .trim()
        .toLowerCase();
    switch (contentType) {
      case 'audio/mpeg':
      case 'audio/mp3':
        return 'mp3';
      case 'audio/mp4':
      case 'audio/x-m4a':
        return 'm4a';
      case 'audio/aac':
        return 'aac';
      case 'audio/ogg':
      case 'application/ogg':
        return 'ogg';
    }
    if (contentType == 'application/octet-stream') {
      final String extension = p.extension(uri.path).replaceFirst('.', '');
      if (_supportedExtensions.contains(extension.toLowerCase())) {
        return extension.toLowerCase();
      }
    }
    return '';
  }

  static bool _isAllowedMediaUri(Uri uri) {
    // Release builds pin the API to https, so relay URLs are https too; dev
    // builds talk to a LAN server over http and must accept relay URLs on the
    // same transport.
    final bool requireHttps = kReleaseMode;
    if (uri.userInfo.isNotEmpty) return false;
    if (requireHttps ? uri.scheme != 'https' : uri.scheme.isEmpty) return false;
    if (!requireHttps && uri.scheme != 'https' && uri.scheme != 'http') {
      return false;
    }
    final String host = uri.host.toLowerCase();
    if (host == 'sndcdn.com' ||
        host.endsWith('.sndcdn.com') ||
        host == 'playback.media-streaming.soundcloud.cloud') {
      return true;
    }
    // Signed server relay URLs are first-party media: only the configured
    // Resonanse server's origin is accepted, never an arbitrary host that
    // merely mimics the /catalog/audio path.
    final Uri? base = Uri.tryParse(apiBaseUrl);
    return base != null &&
        base.host.toLowerCase() == host &&
        (uri.path.contains('/catalog/audio/') ||
            uri.path.contains('/catalog/media/'));
  }

  static const Set<String> _supportedExtensions = <String>{
    'mp3',
    'm4a',
    'aac',
    'ogg',
  };
}
