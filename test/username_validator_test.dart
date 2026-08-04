import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/validation/username_validator.dart';

void main() {
  group('UsernameValidator', () {
    test('should accept valid usernames', () {
      expect(UsernameValidator.isValid('user123'), true);
      expect(UsernameValidator.isValid('test_user'), true);
      expect(UsernameValidator.isValid('user1234'), true);
      expect(UsernameValidator.isValid('a1b2c3'), true);
    });

    test('should reject usernames that are too short', () {
      expect(UsernameValidator.isValid('ab'), false);
      expect(UsernameValidator.isValid('a'), false);
      expect(UsernameValidator.isValid(''), false);
      expect(
        UsernameValidator.isValid('abc'),
        false,
      ); // 3 символа - тоже короткое
    });

    test('should reject usernames that are too long', () {
      expect(UsernameValidator.isValid('a' * 33), false);
      expect(UsernameValidator.isValid('a' * 32), true);
    });

    test('should reject usernames with invalid characters', () {
      expect(UsernameValidator.isValid('user@name'), false);
      expect(UsernameValidator.isValid('user name'), false);
      expect(UsernameValidator.isValid('user#123'), false);
      expect(UsernameValidator.isValid('user!'), false);
      expect(UsernameValidator.isValid('user.name'), false);
      expect(UsernameValidator.isValid('user-name'), false);
    });

    test('should accept usernames starting with letters and numbers', () {
      expect(UsernameValidator.isValid('user123'), true);
      expect(
        UsernameValidator.isValid('123user'),
        true,
      ); // Цифры в начале разрешены
      expect(UsernameValidator.isValid('1test'), true);
    });

    test('should reject usernames that are only digits', () {
      expect(UsernameValidator.isValid('1234'), false);
      expect(UsernameValidator.isValid('999999'), false);
    });

    test('should reject usernames starting or ending with underscore', () {
      expect(UsernameValidator.isValid('_username'), false);
      expect(UsernameValidator.isValid('username_'), false);
    });

    test('should reject usernames with double underscores', () {
      expect(UsernameValidator.isValid('user__name'), false);
      expect(UsernameValidator.isValid('test__123'), false);
    });

    test('validateSync should return correct error for short username', () {
      final error = UsernameValidator.validateSync('ab');
      expect(error, contains('занято')); // Фейковая ошибка для безопасности
    });

    test('validateSync should return correct error for long username', () {
      final error = UsernameValidator.validateSync('a' * 33);
      expect(error, contains('32'));
    });

    test('validateSync should return correct error for invalid characters', () {
      final error = UsernameValidator.validateSync('user@name');
      expect(error, isNotNull);
    });

    test('validateSync should return null for valid username', () {
      final error = UsernameValidator.validateSync('validuser');
      expect(error, isNull);
    });

    test('normalize should trim and lowercase username', () {
      expect(UsernameValidator.normalize('  TestUser  '), 'testuser');
      expect(UsernameValidator.normalize('UPPERCASE'), 'uppercase');
      expect(UsernameValidator.normalize('MixedCase123'), 'mixedcase123');
    });
  });
}
