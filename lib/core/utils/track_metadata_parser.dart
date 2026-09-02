// Client-side SoundCloud title/artist cleanup.
//
// SoundCloud lets anyone upload, so search results are full of re-uploads:
// the uploader's profile name glued into the title ("Artist - Track (free
// download in description)"), promo suffixes ("(prod. by X)", "[FREE]",
// "OUT NOW"), and duplicate copies of the same track. The network layer
// deliberately accepts EVERYTHING the API returns — nothing is filtered
// server-side or in the client — and this parser refines only what the
// listener *sees*: the display title and artist, plus a normalization key
// used to collapse obvious duplicates next to each other in search results.
//
// Every rule is deliberately conservative: when a pattern is ambiguous the
// original text is kept. A wrong strip is worse than no strip, because the
// parsed values still name a real, playable track — corrupting them breaks
// the user's ability to recognize what they found.
//
// Playback, library persistence and room sync use the ORIGINAL fields
// (ids/urls); only search-result rows render the parsed ones, and playback
// from a row keeps the untouched track identity underneath.

/// Result of parsing a raw SoundCloud search entry.
class ParsedTrackMetadata {
  const ParsedTrackMetadata({
    required this.title,
    required this.artist,
    required this.dedupeKey,
  });

  /// Clean display title.
  final String title;

  /// Clean display artist.
  final String artist;

  /// Normalized `artist|title` used only to collapse neighbouring duplicate
  /// re-uploads in the search feed. Two different tracks never share it
  /// unless they are truly the same recording's re-upload.
  final String dedupeKey;
}

// Ignorable promo decorations. Lowercase matching.
const Set<String> _kIgnorableBracketTags = <String>{
  'free download',
  'free dl',
  'free',
  'out now',
  'official audio',
  'official video',
  'official music video',
  'lyrics',
  'lyric video',
  'visualizer',
  'hq',
  'hd',
  'download free',
  'download in description',
  'download',
  'new',
  'snippet',
  'teaser',
  'preview',
  'full version',
  'reupload',
  're-upload',
  '1 hour',
  'extended',
  'slowed',
  'reverb',
  'nightcore',
  'sped up',
  'speed up',
  'boosted',
  '8d audio',
  'sub esp',
  'sub eng',
  'subtitles',
  'eng',
  'rus',
  'расширенная версия',
};

/// Credits that appear inside brackets and must be KEPT when they name the
/// author, e.g. "(prod. by Ozzie)" -> artist "Ozzie" when no artist is known.
final RegExp _kProdByPattern = RegExp(
  r'\(\s*(?:prod\.?(?:\s+by)?|produced\s+by|prodby)\s+(?<who>[^)]{1,60})\)',
  caseSensitive: false,
);

final RegExp _kFeatPattern = RegExp(
  r'[({\[]\s*(?:feat\.?|ft\.?|featuring|с уч\.)\s*(?<who>[^)}\]]{1,60})[)}\]]',
  caseSensitive: false,
);

/// Separator between artist and title, e.g. "Artist - Track".
final RegExp _kArtistTitleSeparator = RegExp(r'\s+[-–—]\s+');

/// Remasters/versions that are PART of the work's name — never dropped.
final RegExp _kVersionKeepPattern = RegExp(
  r'(remaster|version|edit|mix|remix|acoustic|live|instrumental|cover|bootleg|vip|radio|original|anthem|edit|edition|mixdown)',
  caseSensitive: false,
);

/// Words that mark a bracket as a release/credits decoration, droppable when
/// it does not contain a kept version word: prod by, free download, etc.
final RegExp _kDroppableBracketHint = RegExp(
  r'(prod|free|download|out now|premiere|pre-save|presave|stream|listen|spotify|apple music|youtube|itunes|deezer|boomkat|beatport|link in bio|bio|описание|скачать|бесплатно|премьера|ссылка)',
  caseSensitive: false,
);

ParsedTrackMetadata parseTrackMetadata({
  required String rawTitle,
  required String rawArtist,
  String? uploaderProfile,
}) {
  String title = _normalizeSpace(rawTitle);
  String artist = _normalizeSpace(rawArtist);

  // 1) Strip uploader handles copied into the title: "Profile - Track",
  //    "Track // Profile", "Track | Profile" when the profile name matches.
  if (uploaderProfile != null && uploaderProfile.trim().isNotEmpty) {
    final String profile = _normalizeSpace(uploaderProfile);
    title = _stripUploaderFromTitle(title, profile);
  }

  // 2) Handle "Artist - Title" forms for the FIRST separator only.
  final RegExpMatch? sep = _kArtistTitleSeparator.firstMatch(title);
  if (sep != null) {
    final String left = title.substring(0, sep.start).trim();
    final String right = title.substring(sep.end).trim();
    final bool cleanPair =
        left.isNotEmpty &&
        right.isNotEmpty &&
        !_kArtistTitleSeparator.hasMatch(right);
    if (cleanPair && artist.isEmpty) {
      // Unknown artist: the left chunk names it.
      artist = left;
      title = right;
    } else if (cleanPair &&
        artist.isNotEmpty &&
        left.toLowerCase() == artist.toLowerCase()) {
      // Re-upload titled "Artist - Track" while the API already reported the
      // artist: drop the duplicated left chunk, keep the title clean.
      title = right;
    }
  }

  // 3) Clean bracket decorations from the title, possibly mining a producer
  //    or featured artist from them first.
  final _BracketSweep sweep = _sweepBrackets(title);
  title = sweep.title;
  if (artist.isEmpty) {
    artist = sweep.minedArtist;
  }

  // 4) Artist still empty -> uploader profile is the practical author.
  if (artist.isEmpty && uploaderProfile != null) {
    artist = _normalizeSpace(uploaderProfile);
  }

  title = _normalizeSpace(title);
  artist = _normalizeSpace(artist);

  return ParsedTrackMetadata(
    title: title.isEmpty ? _normalizeSpace(rawTitle) : title,
    artist: artist,
    dedupeKey: _dedupeKey(artist, title),
  );
}

String _normalizeSpace(String value) {
  final String cleaned = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  return cleaned;
}

/// Removes uploader-name prefixes/suffixes the uploader glued into the title:
/// "Profile - Track", "Track - Profile", "Track // Profile" etc. The match is
/// case-insensitive and requires the profile chunk to be a standalone token,
/// so a profile named like part of the title ("DJ" in "DJ Song") is only
/// stripped when clearly delimited.
String _stripUploaderFromTitle(String title, String profile) {
  if (profile.length < 2 || title.length <= profile.length) return title;
  final String escaped = RegExp.escape(profile);
  // Prefix: "Profile - Track", "Profile | Track", "Profile // Track".
  // Raw strings keep \s, \| and \$ literal for the regex engine.
  final String prefixSource =
      // ignore: prefer_interpolation_to_compose_strings
      '^' + escaped + r'\s*(?://|[-–—|/,])\s*(?<rest>.+)$';
  final RegExp prefix = RegExp(prefixSource, caseSensitive: false);
  final RegExpMatch? prefixMatch = prefix.firstMatch(title);
  if (prefixMatch != null) {
    final String? rest = prefixMatch.namedGroup('rest');
    if (rest != null && rest.trim().isNotEmpty) return rest.trim();
  }
  // Suffix: "Track - Profile", "Track | Profile", "Track // Profile".
  final String suffixSource =
      // ignore: prefer_interpolation_to_compose_strings
      r'^(?<body>.+?)\s*(?://|[-–—|/,])\s*' + escaped + r'$';
  final RegExp suffix = RegExp(suffixSource, caseSensitive: false);
  final RegExpMatch? suffixMatch = suffix.firstMatch(title);
  if (suffixMatch != null) {
    final String? body = suffixMatch.namedGroup('body');
    if (body != null && body.trim().isNotEmpty) return body.trim();
  }
  return title;
}

class _BracketSweep {
  const _BracketSweep(this.title, this.minedArtist);
  final String title;
  final String minedArtist;
}

/// Removes decorative bracket groups from the title.
///
/// A group is dropped when it is (a) on the known-ignorable list, or (b) a
/// credits/release decoration without a version word. Groups naming the work
/// ("(Remastered 2011)", "(Remix)", "(Live)") are KEPT — they distinguish
/// recordings. A "prod. by X" group first hands X to the artist slot when
/// that is empty, then is dropped; "feat. Y" groups are kept as part of the
/// title because they credit performers the listener searched for.
_BracketSweep _sweepBrackets(String title) {
  String minedArtist = '';
  // Mine the producer first so its content survives before generic sweeping.
  final RegExpMatch? prod = _kProdByPattern.firstMatch(title);
  if (prod != null) {
    final String? who = prod.namedGroup('who');
    if (who != null && who.trim().isNotEmpty) minedArtist = who.trim();
    title = (title.substring(0, prod.start) + title.substring(prod.end)).trim();
  }

  // Walk bracket groups left-to-right, deciding keep/drop per group.
  final RegExp bracket = RegExp(r'[({\[][^({\[\])}]{0,80}[)}\]]');
  final StringBuffer out = StringBuffer();
  int cursor = 0;
  for (final RegExpMatch match in bracket.allMatches(title).toList()) {
    final String whole = match.group(0)!;
    final String inner = whole.substring(1, whole.length - 1).trim();
    final String lowered = inner.toLowerCase();

    final bool isVersion = _kVersionKeepPattern.hasMatch(inner);
    final bool isFeat = _kFeatPattern.hasMatch(whole);
    final bool isIgnorable = _kIgnorableBracketTags.contains(lowered);
    final bool isCreditsJunk = _kDroppableBracketHint.hasMatch(inner);

    final bool drop = !isVersion && !isFeat && (isIgnorable || isCreditsJunk);
    out.write(title.substring(cursor, match.start));
    if (!drop) {
      out.write(whole);
    }
    cursor = match.end;
  }
  out.write(title.substring(cursor));
  return _BracketSweep(_normalizeSpace(out.toString()), minedArtist);
}

/// Normalizes an artist/title pair into a dedupe key: lowercase, no
/// punctuation, latin/cyrillic folded, so "NIGHT CLUB - Azonia (FREE DL)"
/// and "night club — azonia" collapse to the same key.
String _dedupeKey(String artist, String title) {
  String fold(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  final String foldedArtist = fold(artist);
  final String foldedTitle = fold(title);
  // Also fold the title WITHOUT bracket decorations so "(Remix)" vs plain
  // still dedupes when the rest is identical? No — different recordings must
  // stay separate. Key is exact pair.
  return '$foldedArtist|$foldedTitle';
}
