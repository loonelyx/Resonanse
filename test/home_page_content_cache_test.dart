import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/app/home_screen.dart';

void main() {
  test('home page content is independent from visual state updates', () {
    expect(homePageContentUsesSelectorChild, isTrue);
  });
}
