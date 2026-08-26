import '../../features/library/models/catalog_track.dart';
import '../../features/library/models/track.dart';
import '../utils/catalog_service.dart';

typedef RememberedCatalogPlay =
    Future<CatalogPlayback> Function(String catalogId, {CatalogTrack? track});
typedef RememberedCatalogSearch =
    Future<List<CatalogTrack>> Function(String query, {int limit});

/// Resolves a durable playback URL for a catalog entry stored in the library.
///
/// New entries retain their canonical source URL. Legacy entries only have a
/// catalog ID, so a failed direct resolution is followed by one exact-ID search
/// before the original error is restored.
Future<CatalogPlayback> resolveRememberedCatalogPlayback({
  required Track track,
  required RememberedCatalogPlay play,
  required RememberedCatalogSearch search,
}) async {
  final String catalogId = track.catalogId ?? track.id;
  final CatalogTrack rememberedTrack = CatalogTrack(
    id: catalogId,
    provider: 'soundcloud',
    title: track.title,
    artist: track.artist,
    storageState: track.isStoredOnServer ? 'stored' : 'remote',
    sourceUrl: track.sourceUrl,
    artworkUrl: track.artworkUrl,
    duration: track.duration,
  );

  try {
    return await play(catalogId, track: rememberedTrack);
  } catch (initialError, initialStackTrace) {
    CatalogTrack? recoveredTrack;
    try {
      final List<CatalogTrack> matches = await search(
        '${track.artist} ${track.title}',
        limit: 50,
      );
      for (final CatalogTrack match in matches) {
        if (match.id == catalogId) {
          recoveredTrack = match;
          break;
        }
      }
    } catch (_) {
      Error.throwWithStackTrace(initialError, initialStackTrace);
    }

    if (recoveredTrack == null) {
      Error.throwWithStackTrace(initialError, initialStackTrace);
    }
    return play(catalogId, track: recoveredTrack);
  }
}
