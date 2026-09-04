import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/models/track.dart';

void main() {
  test('playlist lookup cache is reused until a library notification', () {
    final LibraryController library = LibraryController(
      accountId: 'playlist-cache-test',
    );
    addTearDown(library.dispose);

    final Track track = Track(
      id: 'track-1',
      title: 'Track',
      artist: 'Artist',
      filePath: '/music/track.mp3',
    );
    final Playlist playlist = Playlist(
      id: 'playlist-1',
      name: 'Playlist',
      trackIds: <String>[track.id],
    );
    library.addTracks(<Track>[track]);
    library.playlists.add(playlist);
    library.notifyListeners();

    final List<Track> first = library.tracksForPlaylist(playlist);
    final List<Track> second = library.tracksForPlaylist(playlist);

    expect(first, same(second));

    library.addTracks(<Track>[]);
    final List<Track> afterNotification = library.tracksForPlaylist(playlist);
    expect(afterNotification, isNot(same(first)));
  });
}
