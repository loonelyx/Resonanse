import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/models/track.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
  group('LibraryController', () {
    late LibraryController controller;

    setUp(() {
      controller = LibraryController();
    });

    test('initial state should be empty', () {
      expect(controller.tracks, isEmpty);
      expect(controller.playlists, isEmpty);
      expect(controller.isLoading, false);
      expect(controller.searchQuery, '');
    });

    test('setSearchQuery should update search query', () {
      controller.setSearchQuery('test');
      expect(controller.searchQuery, 'test');
    });

    test('filteredTracks should return all tracks when query is empty', () {
      controller.addTracks([
        Track(
          id: '1',
          title: 'Song One',
          artist: 'Artist A',
          filePath: '/path/1.mp3',
        ),
        Track(
          id: '2',
          title: 'Song Two',
          artist: 'Artist B',
          filePath: '/path/2.mp3',
        ),
      ]);

      expect(controller.filteredTracks.length, 2);
    });

    test('filteredTracks should filter by title', () {
      controller.addTracks([
        Track(
          id: '1',
          title: 'Rock Song',
          artist: 'Artist A',
          filePath: '/path/1.mp3',
        ),
        Track(
          id: '2',
          title: 'Jazz Song',
          artist: 'Artist B',
          filePath: '/path/2.mp3',
        ),
      ]);

      controller.setSearchQuery('rock');
      expect(controller.filteredTracks.length, 1);
      expect(controller.filteredTracks.first.title, 'Rock Song');
    });

    test('filteredTracks should filter by artist', () {
      controller.addTracks([
        Track(
          id: '1',
          title: 'Song One',
          artist: 'Beatles',
          filePath: '/path/1.mp3',
        ),
        Track(
          id: '2',
          title: 'Song Two',
          artist: 'Queen',
          filePath: '/path/2.mp3',
        ),
      ]);

      controller.setSearchQuery('beatles');
      expect(controller.filteredTracks.length, 1);
      expect(controller.filteredTracks.first.artist, 'Beatles');
    });

    test('toggleLike should toggle track like status', () {
      final track = Track(
        id: '1',
        title: 'Test Song',
        artist: 'Test Artist',
        filePath: '/path/1.mp3',
      );
      controller.addTracks([track]);

      expect(track.isLiked, false);

      controller.toggleLike('1');
      expect(track.isLiked, true);

      controller.toggleLike('1');
      expect(track.isLiked, false);
    });

    test('likedTracks should return only liked tracks', () {
      final track1 = Track(
        id: '1',
        title: 'Song One',
        artist: 'Artist A',
        filePath: '/path/1.mp3',
      )..isLiked = true;

      final track2 = Track(
        id: '2',
        title: 'Song Two',
        artist: 'Artist B',
        filePath: '/path/2.mp3',
      );

      controller.tracks.addAll([track1, track2]);

      expect(controller.likedTracks.length, 1);
      expect(controller.likedTracks.first.id, '1');
    });

    test('markAsPlayed should update lastPlayed timestamp', () {
      final track = Track(
        id: '1',
        title: 'Test Song',
        artist: 'Test Artist',
        filePath: '/path/1.mp3',
      );
      controller.addTracks([track]);

      expect(track.lastPlayed, isNull);

      controller.markAsPlayed('1');
      expect(track.lastPlayed, isNotNull);
    });

    test('recentlyPlayed should return tracks sorted by lastPlayed', () {
      final now = DateTime.now();
      final track1 = Track(
        id: '1',
        title: 'Song One',
        artist: 'Artist A',
        filePath: '/path/1.mp3',
        isLocal: false,
      )..lastPlayed = now.subtract(const Duration(hours: 2));

      final track2 = Track(
        id: '2',
        title: 'Song Two',
        artist: 'Artist B',
        filePath: '/path/2.mp3',
        isLocal: false,
      )..lastPlayed = now.subtract(const Duration(hours: 1));

      final track3 = Track(
        id: '3',
        title: 'Song Three',
        artist: 'Artist C',
        filePath: '/path/3.mp3',
        isLocal: false,
      );

      controller.addTracks([track1, track2, track3]);

      final recent = controller.recentlyPlayed;
      expect(recent.length, 2);
      expect(recent.first.id, '2'); // Самый недавний
      expect(recent.last.id, '1');
    });

    test('recentlyPlayed should include local and imported tracks', () {
      final now = DateTime.now();
      final localTrack = Track(
        id: 'local1',
        title: 'Local Song',
        artist: 'Local Artist',
        filePath: '/local/path.mp3',
        isLocal: true,
      )..lastPlayed = now.subtract(const Duration(hours: 1));

      final serverTrack = Track(
        id: 'server1',
        title: 'Server Song',
        artist: 'Server Artist',
        filePath: '/server/path.mp3',
        isLocal: false,
      )..lastPlayed = now.subtract(const Duration(hours: 2));

      controller.addTracks([localTrack, serverTrack]);

      final recent = controller.recentlyPlayed;
      expect(recent.length, 2);
      expect(recent.first.id, 'local1');
    });

    test('setCurrentPlaylist should set playlist and track index', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
        Track(id: '3', title: 'Song 3', artist: 'Artist', filePath: '/3.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');

      expect(controller.currentPlaylist.length, 3);
      expect(controller.currentTrackIndex, 1);
      expect(controller.currentTrack?.id, '2');
    });

    test('getNextTrack should return next track in playlist', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
        Track(id: '3', title: 'Song 3', artist: 'Artist', filePath: '/3.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');

      final next = controller.getNextTrack();
      expect(next?.id, '2');
      expect(controller.currentTrackIndex, 1);
    });

    test('getNextTrack should loop to first track at end', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');

      final next = controller.getNextTrack();
      expect(next?.id, '1');
      expect(controller.currentTrackIndex, 0);
    });

    test('getPreviousTrack should return previous track in playlist', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
        Track(id: '3', title: 'Song 3', artist: 'Artist', filePath: '/3.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');

      final prev = controller.getPreviousTrack();
      expect(prev?.id, '1');
      expect(controller.currentTrackIndex, 0);
    });

    test('getPreviousTrack should loop to last track at beginning', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');

      final prev = controller.getPreviousTrack();
      expect(prev?.id, '2');
      expect(controller.currentTrackIndex, 1);
    });

    test('hasNext should return true when not at end', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');
      expect(controller.hasNext, true);
    });

    test('hasNext should return false when at end', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');
      expect(controller.hasNext, false);
    });

    test('hasPrevious should return true when not at beginning', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '2');
      expect(controller.hasPrevious, true);
    });

    test('hasPrevious should return false when at beginning', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
        Track(id: '2', title: 'Song 2', artist: 'Artist', filePath: '/2.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');
      expect(controller.hasPrevious, false);
    });

    test('clearCurrentPlaylist should clear playlist', () {
      final tracks = [
        Track(id: '1', title: 'Song 1', artist: 'Artist', filePath: '/1.mp3'),
      ];

      controller.setCurrentPlaylist(tracks, '1');
      expect(controller.currentPlaylist.isNotEmpty, true);

      controller.clearCurrentPlaylist();
      expect(controller.currentPlaylist.isEmpty, true);
      expect(controller.currentTrackIndex, -1);
      expect(controller.currentTrack, isNull);
    });
  });
}
