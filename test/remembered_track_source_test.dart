import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/audio/remembered_track_source.dart';
import 'package:resonanse/features/library/models/track.dart';

void main() {
  test(
    'uses a downloaded catalog file without resolving the network',
    () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'resonanse_remembered_track_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final File file = File(
        '${directory.path}${Platform.pathSeparator}track.mp3',
      );
      await file.writeAsBytes(<int>[1, 2, 3]);
      final Track track = Track(
        id: 'soundcloud_1',
        catalogId: 'soundcloud_1',
        title: 'Cached',
        artist: 'Artist',
        filePath: file.path,
        isLocal: false,
        isDownloaded: true,
      );
      String? playedPath;

      final bool usedCache = await playCachedRememberedTrack(
        track: track,
        playLocalFile: (String path) async => playedPath = path,
      );

      expect(usedCache, isTrue);
      expect(playedPath, file.path);
    },
  );

  test(
    'repairs a stale download marker and falls back to remote playback',
    () async {
      final Track track = Track(
        id: 'soundcloud_2',
        catalogId: 'soundcloud_2',
        title: 'Missing',
        artist: 'Artist',
        filePath: '${Directory.systemTemp.path}/missing-resonanse-track.mp3',
        isLocal: false,
        isDownloaded: true,
      );
      var repaired = false;
      var played = false;

      final bool usedCache = await playCachedRememberedTrack(
        track: track,
        playLocalFile: (String path) async => played = true,
        onMissingCache: () async => repaired = true,
      );

      expect(usedCache, isFalse);
      expect(repaired, isTrue);
      expect(played, isFalse);
    },
  );
}
