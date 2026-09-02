import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/track_metadata_parser.dart';

void main() {
  group('uploader name is stripped from the title', () {
    test('prefix "Profile - Track"', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Night FM - Azonia',
        rawArtist: 'Night FM',
        uploaderProfile: 'Night FM',
      );
      expect(parsed.title, 'Azonia');
      expect(parsed.artist, 'Night FM');
    });

    test('suffix "Track // Profile" is removed', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Azonia // some repost guy',
        rawArtist: 'some repost guy',
        uploaderProfile: 'some repost guy',
      );
      expect(parsed.title, 'Azonia');
    });

    test('profile that is NOT delimited stays untouched', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'DJ Song',
        rawArtist: 'DJ',
        uploaderProfile: 'DJ',
      );
      expect(parsed.title, 'DJ Song');
    });

    test('pipe-suffixed profile "Track | Profile"', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Midnight Drive | Loose Ends',
        rawArtist: 'Loose Ends',
        uploaderProfile: 'Loose Ends',
      );
      expect(parsed.title, 'Midnight Drive');
      expect(parsed.artist, 'Loose Ends');
    });
  });

  group('promo decorations are dropped, versions kept', () {
    test('(FREE DOWNLOAD) removed', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Azonia (FREE DOWNLOAD)',
        rawArtist: 'Night FM',
      );
      expect(parsed.title, 'Azonia');
    });

    test('[OUT NOW] removed', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Hyperion [OUT NOW]',
        rawArtist: 'Artist',
      );
      expect(parsed.title, 'Hyperion');
    });

    test('(prod. by X) mines artist when none is known', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Thunder (prod. by Ozzie)',
        rawArtist: 'some uploader',
      );
      expect(parsed.title, 'Thunder');
      // The uploader is kept as artist: prod-by only fills an EMPTY slot.
      expect(parsed.artist, 'some uploader');
    });

    test('(prod. by X) fills artist when artist is empty', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Thunder (prod. by Ozzie)',
        rawArtist: '',
      );
      expect(parsed.title, 'Thunder');
      expect(parsed.artist, 'Ozzie');
    });

    test('(Remastered 2011) is KEPT — different recording', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Bohemian Nights (Remastered 2011)',
        rawArtist: 'Queen',
      );
      expect(parsed.title, contains('Remastered 2011'));
    });

    test('(Remix) is KEPT', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Duality (Remix)',
        rawArtist: 'Slipknot',
      );
      expect(parsed.title, 'Duality (Remix)');
    });

    test('feat. credits are KEPT', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Sunset (feat. Ava)',
        rawArtist: 'Nero',
      );
      expect(parsed.title, 'Sunset (feat. Ava)');
    });

    test('download-in-description junk removed', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Rave (download in description)',
        rawArtist: 'Act',
      );
      expect(parsed.title, 'Rave');
    });

    test('a bracket that is part of the name survives', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Chapter (I) — The Beginning',
        rawArtist: 'Bard',
      );
      // "The Beginning" has no droppable hint; "(I)" neither. Both kept —
      // conservative by design.
      expect(parsed.title, 'Chapter (I) — The Beginning');
    });
  });

  group('"Artist - Title" splitting when artist unknown', () {
    test('splits on the first separator', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Persephone - Blood Moon',
        rawArtist: '',
      );
      expect(parsed.artist, 'Persephone');
      expect(parsed.title, 'Blood Moon');
    });

    test('no split when the right side contains another separator', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'A - B - C',
        rawArtist: '',
      );
      // "B - C" contains a separator: not a clean artist-title pair.
      expect(parsed.title, 'A - B - C');
    });
  });

  group('dedupe keys collapse re-uploads', () {
    test('same recording, different decorations', () {
      final ParsedTrackMetadata a = parseTrackMetadata(
        rawTitle: 'NIGHT CLUB - Azonia (FREE DL)',
        rawArtist: 'NIGHT CLUB',
      );
      final ParsedTrackMetadata b = parseTrackMetadata(
        rawTitle: 'Night Club — Azonia',
        rawArtist: 'night club',
      );
      expect(a.dedupeKey, b.dedupeKey);
    });

    test('different tracks never share a key', () {
      final ParsedTrackMetadata a = parseTrackMetadata(
        rawTitle: 'Azonia',
        rawArtist: 'Night FM',
      );
      final ParsedTrackMetadata b = parseTrackMetadata(
        rawTitle: 'Hyperion',
        rawArtist: 'Night FM',
      );
      expect(a.dedupeKey, isNot(b.dedupeKey));
    });

    test('remix vs original stay separate', () {
      final ParsedTrackMetadata a = parseTrackMetadata(
        rawTitle: 'Duality',
        rawArtist: 'Slipknot',
      );
      final ParsedTrackMetadata b = parseTrackMetadata(
        rawTitle: 'Duality (Remix)',
        rawArtist: 'Slipknot',
      );
      expect(a.dedupeKey, isNot(b.dedupeKey));
    });
  });

  group('edge cases', () {
    test('empty title falls back to the raw value', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: '   ',
        rawArtist: 'X',
      );
      expect(parsed.title, '');
      expect(parsed.artist, 'X');
    });

    test('cyrillic titles are handled and deduped', () {
      final ParsedTrackMetadata a = parseTrackMetadata(
        rawTitle: 'Молчат Дома - Судно',
        rawArtist: '',
      );
      final ParsedTrackMetadata b = parseTrackMetadata(
        rawTitle: 'молчат дома — судно (бесплатно)',
        rawArtist: 'Молчат Дома',
      );
      expect(a.artist, 'Молчат Дома');
      // Note: "(бесплатно)" is not on the ignorable list; the hint regex has
      // "бесплатно" though — it should be dropped, making the keys equal.
      expect(a.dedupeKey, b.dedupeKey);
    });

    test('uploader profile fills an empty artist', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'Untitled',
        rawArtist: '',
        uploaderProfile: 'Basement Tapes',
      );
      expect(parsed.artist, 'Basement Tapes');
    });
  });

  group('hashtags, symbols and unicode survive untouched', () {
    test('georgian/mixed alias splits from the title, unicode kept', () {
      // Real-world shape: SoundCloud reports the uploader profile as artist,
      // and the re-upload title glues "alias — title" together.
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'VZk1ll Turbo 2000 — what for რის',
        rawArtist: 'VZk1ll Turbo 2000',
        uploaderProfile: 'VZk1ll Turbo 2000',
      );
      expect(parsed.title, 'what for რის');
      expect(parsed.artist, 'VZk1ll Turbo 2000');
    });

    test(
      'a title with no uploader/artist duplication stays byte-identical',
      () {
        final ParsedTrackMetadata parsed = parseTrackMetadata(
          rawTitle: 'VZk1ll Turbo 2000 — what for რის',
          rawArtist: 'someone else',
        );
        // Nothing matches: the title is the artist's own naming, kept as-is.
        expect(parsed.title, 'VZk1ll Turbo 2000 — what for რის');
        expect(parsed.artist, 'someone else');
      },
    );

    test('hashtags in the title are kept', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: 'bass #hardcore #acid forever',
        rawArtist: 'Act',
      );
      expect(parsed.title, 'bass #hardcore #acid forever');
    });

    test('unicode symbols are kept', () {
      final ParsedTrackMetadata parsed = parseTrackMetadata(
        rawTitle: r'100% $WAG & x@y',
        rawArtist: 'Act',
      );
      expect(parsed.title, r'100% $WAG & x@y');
    });
  });
}
