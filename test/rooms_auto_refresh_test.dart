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
}
