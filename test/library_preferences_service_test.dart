import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/library_preferences_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('LibraryPreferencesService', () {
    test('device tracks are excluded from recent by default', () {
      final LibraryPreferencesService service = LibraryPreferencesService();

      expect(service.deviceTracksInRecent, isFalse);
    });

    test('enabling the toggle updates the value and persists it', () async {
      final LibraryPreferencesService service = LibraryPreferencesService();
      await service.load();

      await service.setDeviceTracksInRecent(true);

      expect(service.deviceTracksInRecent, isTrue);

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('library.device_tracks_in_recent'), isTrue);
    });

    test('a persisted preference survives a reload', () async {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setBool('library.device_tracks_in_recent', true);

      final LibraryPreferencesService service = LibraryPreferencesService();
      await service.load();

      expect(service.deviceTracksInRecent, isTrue);
    });

    test('toggling notifies listeners', () async {
      final LibraryPreferencesService service = LibraryPreferencesService();
      await service.load();
      var notifications = 0;
      service.addListener(() => notifications += 1);

      await service.setDeviceTracksInRecent(true);

      expect(notifications, 1);
    });

    test('setting the same value does not notify listeners', () async {
      final LibraryPreferencesService service = LibraryPreferencesService();
      await service.load();
      var notifications = 0;
      service.addListener(() => notifications += 1);

      await service.setDeviceTracksInRecent(false);

      expect(notifications, 0);
    });
  });
}
