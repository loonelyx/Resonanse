import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/features/rooms/rooms_screen.dart';

void main() {
  test(
    'rooms auto-refresh is allowed only for a visible authenticated page',
    () {
      expect(shouldAutoRefreshRooms(isVisible: true, hasUser: true), isTrue);
      expect(shouldAutoRefreshRooms(isVisible: false, hasUser: true), isFalse);
      expect(shouldAutoRefreshRooms(isVisible: true, hasUser: false), isFalse);
    },
  );

  test('rooms auto-refresh pauses while the app is in the background', () {
    // The tab may still be "visible" in the widget sense while the whole app
    // is paused; polling the server every minute from the background is only
    // battery and data spent on a list nobody is looking at.
    expect(
      shouldAutoRefreshRooms(isVisible: true, hasUser: true, appActive: false),
      isFalse,
    );
    expect(
      shouldAutoRefreshRooms(isVisible: true, hasUser: true, appActive: true),
      isTrue,
    );
  });
}
