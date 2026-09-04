import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User preference: whether locally scanned device tracks (isLocal) may
/// appear in the "Недавно прослушанные" section. Catalog/streaming tracks
/// are always eligible; the switch only governs device files.
///
/// Default: off — the section reflects streamed music only. The filter is
/// applied at read time (recentlyPlayed getter), so flipping the toggle never
/// destroys history: lastPlayed timestamps keep accumulating for local
/// tracks and reappear the moment it is enabled.
class LibraryPreferencesService extends ChangeNotifier {
  LibraryPreferencesService();

  static const String _deviceTracksInRecentKey =
      'library.device_tracks_in_recent';

  bool _deviceTracksInRecent = false;

  /// True when device-local tracks are allowed into "Недавно прослушанные".
  bool get deviceTracksInRecent => _deviceTracksInRecent;

  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    _deviceTracksInRecent = prefs.getBool(_deviceTracksInRecentKey) ?? false;
    notifyListeners();
  }

  Future<void> setDeviceTracksInRecent(bool value) async {
    if (value == _deviceTracksInRecent) return;
    _deviceTracksInRecent = value;
    notifyListeners();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_deviceTracksInRecentKey, value);
  }
}
