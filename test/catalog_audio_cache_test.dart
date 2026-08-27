import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:resonanse/core/utils/catalog_audio_cache.dart';

void main() {
  late Directory temporaryDirectory;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'resonanse_catalog_audio_cache_',
    );
  });

  tearDown(() async {
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test('streams a SoundCloud MP3 into the private account cache', () async {
    final CatalogAudioCache cache = CatalogAudioCache(
      supportDirectoryProvider: () async => temporaryDirectory,
      httpClientFactory: () => MockClient.streaming((request, body) async {
        return http.StreamedResponse(
          Stream<List<int>>.fromIterable(<List<int>>[
            <int>[1, 2, 3],
            <int>[4, 5],
          ]),
          HttpStatus.ok,
          contentLength: 5,
          headers: const <String, String>{'content-type': 'audio/mpeg'},
          request: request,
        );
      }),
    );

    final String path = await cache.download(
      accountId: 'account-1',
      catalogId: 'soundcloud_42',
      url: 'https://cf-media.sndcdn.com/track.mp3',
    );

    expect(path, endsWith('.mp3'));
    expect(await File(path).readAsBytes(), <int>[1, 2, 3, 4, 5]);
    expect(
      temporaryDirectory
          .listSync(recursive: true)
          .whereType<File>()
          .where((File file) => file.path.endsWith('.part')),
      isEmpty,
    );
  });

  test(
    'removes the partial file when the streamed size exceeds the limit',
    () async {
      final CatalogAudioCache cache = CatalogAudioCache(
        supportDirectoryProvider: () async => temporaryDirectory,
        maxTrackBytes: 4,
        httpClientFactory: () => MockClient.streaming((request, body) async {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              <int>[1, 2, 3],
              <int>[4, 5],
            ]),
            HttpStatus.ok,
            headers: const <String, String>{'content-type': 'audio/mpeg'},
            request: request,
          );
        }),
      );

      await expectLater(
        cache.download(
          accountId: 'account-1',
          catalogId: 'soundcloud_42',
          url: 'https://cf-media.sndcdn.com/track.mp3',
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        temporaryDirectory.listSync(recursive: true).whereType<File>(),
        isEmpty,
      );
    },
  );

  test(
    'rejects unexpected media types without leaving a partial file',
    () async {
      final CatalogAudioCache cache = CatalogAudioCache(
        supportDirectoryProvider: () async => temporaryDirectory,
        httpClientFactory: () => MockClient.streaming((request, body) async {
          return http.StreamedResponse(
            Stream<List<int>>.value(<int>[1, 2, 3]),
            HttpStatus.ok,
            headers: const <String, String>{'content-type': 'text/html'},
            request: request,
          );
        }),
      );

      await expectLater(
        cache.download(
          accountId: 'account-1',
          catalogId: 'soundcloud_42',
          url: 'https://cf-media.sndcdn.com/track.mp3',
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        temporaryDirectory.listSync(recursive: true).whereType<File>(),
        isEmpty,
      );
    },
  );

  test(
    'rejects a media URL outside the SoundCloud CDN before requesting it',
    () async {
      var requested = false;
      final CatalogAudioCache cache = CatalogAudioCache(
        supportDirectoryProvider: () async => temporaryDirectory,
        httpClientFactory: () => MockClient((request) async {
          requested = true;
          return http.Response('', HttpStatus.ok);
        }),
      );

      await expectLater(
        cache.download(
          accountId: 'account-1',
          catalogId: 'soundcloud_42',
          url: 'https://example.test/track.mp3',
        ),
        throwsA(isA<FormatException>()),
      );
      expect(requested, isFalse);
    },
  );

  test('clearAccount removes only the selected account cache', () async {
    final CatalogAudioCache cache = CatalogAudioCache(
      supportDirectoryProvider: () async => temporaryDirectory,
      httpClientFactory: () => MockClient.streaming((request, body) async {
        return http.StreamedResponse(
          Stream<List<int>>.value(<int>[1]),
          HttpStatus.ok,
          headers: const <String, String>{'content-type': 'audio/mpeg'},
          request: request,
        );
      }),
    );
    final String first = await cache.download(
      accountId: 'first',
      catalogId: 'soundcloud_1',
      url: 'https://cf-media.sndcdn.com/one.mp3',
    );
    final String second = await cache.download(
      accountId: 'second',
      catalogId: 'soundcloud_2',
      url: 'https://cf-media.sndcdn.com/two.mp3',
    );

    await cache.clearAccount('first');

    expect(await File(first).exists(), isFalse);
    expect(await File(second).exists(), isTrue);
  });
}
