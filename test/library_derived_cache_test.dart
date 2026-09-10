import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/models/track.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The derived collections are memoised, so they must stay correct after every
/// mutation as well as identical between reads.
///
/// Each getter filters the whole track list and builds a de-duplication map;
/// `recentlyPlayed` also sorts. The library screen reads four of them per build,
/// so an uncached frame walked the list four times. The cache is invalidated in
/// [LibraryController.notifyListeners], which is the invariant these tests pin:
/// a mutation the UI can observe always notifies, so it always invalidates.
Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Track track(String id, {bool liked = false, bool local = true}) => Track(
    id: id,
    title: 'Track $id',
    artist: 'Artist',
    filePath: '/tmp/$id.mp3',
    isLiked: liked,
    isLocal: local,
  );

  test('repeated reads return the same cached instance', () async {
    final LibraryController library = LibraryController();
    addTearDown(library.dispose);
    await library.initialize();

    expect(library.likedTracks, same(library.likedTracks));
    expect(library.deviceTracks, same(library.deviceTracks));
    expect(library.downloadedTracks, same(library.downloadedTracks));
    expect(library.recentlyPlayed, same(library.recentlyPlayed));
  });

  test('a notification invalidates every derived collection', () async {
    final LibraryController library = LibraryController();
    addTearDown(library.dispose);
    await library.initialize();

    final List<Track> before = library.deviceTracks;
    expect(before, isEmpty);

    library.addTracks(<Track>[track('a'), track('b', liked: true)]);

    final List<Track> after = library.deviceTracks;
    expect(after, isNot(same(before)));
    expect(after, hasLength(2));
    expect(library.likedTracks, hasLength(1));
    expect(library.uniqueLibraryTrackCount, 2);
  });

  test('toggling a like is reflected immediately', () async {
    final LibraryController library = LibraryController();
    addTearDown(library.dispose);
    await library.initialize();

    library.addTracks(<Track>[track('a'), track('b')]);
    expect(library.likedTracks, isEmpty);

    await library.toggleLike('a');
    expect(library.likedTracks.map((Track t) => t.id), <String>['a']);

    await library.toggleLike('a');
    expect(library.likedTracks, isEmpty);
  });

  test('marking a track as played refreshes recentlyPlayed', () async {
    final LibraryController library = LibraryController();
    addTearDown(library.dispose);
    await library.initialize();

    // Catalog tracks: device files are governed by the library preference
    // and excluded from the section by default.
    library.addTracks(<Track>[
      track('a', local: false),
      track('b', local: false),
    ]);
    expect(library.recentlyPlayed, isEmpty);

    await library.markAsPlayed('b');
    expect(library.recentlyPlayed.map((Track t) => t.id), <String>['b']);

    await library.markAsPlayed('a');
    // Most recent first: 'a' was played after 'b'.
    expect(library.recentlyPlayed.map((Track t) => t.id), <String>['a', 'b']);
  });
}
