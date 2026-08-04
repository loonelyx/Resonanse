import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/models/catalog_track.dart';

void main() {
  test('CatalogTrack parses server storage metadata', () {
    final CatalogTrack track = CatalogTrack.fromJson(<String, dynamic>{
      'id': 'soundcloud_42',
      'provider': 'soundcloud',
      'providerTrackId': '42',
      'sourceUrl': 'https://soundcloud.com/artist/track',
      'title': 'Track',
      'artist': 'Artist',
      'storageState': 'stored',
      'durationMs': 123456,
      'bitrate': 320000,
      'playbackCount': 1500000,
      'playbackUrl': 'https://example.test/catalog/media/signed',
    });

    expect(track.id, 'soundcloud_42');
    expect(track.providerTrackId, '42');
    expect(track.sourceUrl, 'https://soundcloud.com/artist/track');
    expect(track.isStored, isTrue);
    expect(track.duration, const Duration(milliseconds: 123456));
    expect(track.bitrate, 320000);
    expect(track.playbackCount, 1500000);

    final CatalogTrack updated = track.copyWith(storageState: 'processing');
    expect(updated.providerTrackId, '42');
    expect(updated.sourceUrl, 'https://soundcloud.com/artist/track');
  });

  test('CatalogTrack tolerates missing optional fields', () {
    final CatalogTrack track = CatalogTrack.fromJson(<String, dynamic>{});

    expect(track.id, isEmpty);
    expect(track.isStored, isFalse);
    expect(track.artworkUrl, isNull);
    expect(track.duration, isNull);
    expect(track.playbackCount, isNull);
  });
}
