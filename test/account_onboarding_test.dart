import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonanse/core/utils/auth_service.dart';
import 'package:resonanse/features/auth/account_onboarding_screen.dart';

void main() {
  Future<void> pumpOnboarding(
    WidgetTester tester, {
    AccountOnboardingMode mode = AccountOnboardingMode.signUpDetails,
    SignUpCallback? signUp,
    RecoveryCallback? recover,
    PendingRecoveryKeyCallback? takePendingRecoveryKey,
    VoidCallback? onAuthenticated,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AccountOnboardingScreen(
          initialMode: mode,
          onAuthenticated: onAuthenticated ?? () {},
          signUp: signUp,
          recover: recover,
          takePendingRecoveryKey: takePendingRecoveryKey,
        ),
      ),
    );
  }

  Future<void> enterSignUpDetails(WidgetTester tester) async {
    await tester.enterText(
      find.byKey(const Key('auth_username')),
      'music_user',
    );
    await tester.enterText(find.byKey(const Key('auth_nickname')), 'Музыкант');
    await tester.ensureVisible(find.text('Продолжить'));
    await tester.tap(find.text('Продолжить'));
    await tester.pump();
  }

  Future<void> acceptPolicies(WidgetTester tester) async {
    final Finder acceptance = find.byKey(const Key('auth_policy_acceptance'));
    await tester.ensureVisible(acceptance);
    await tester.tap(acceptance);
    await tester.pump();
  }

  testWidgets('registration uses separate profile and password steps', (
    WidgetTester tester,
  ) async {
    await pumpOnboarding(tester);

    final Image brandLogo = tester.widget<Image>(
      find.byKey(const Key('auth_brand_logo')),
    );
    expect(brandLogo.width, 256);
    expect(brandLogo.height, 256);
    expect(find.text('Придумайте юзернейм и отображаемое имя'), findsNothing);
    await enterSignUpDetails(tester);

    expect(find.text('Придумайте пароль'), findsOneWidget);
    expect(find.byKey(const Key('auth_invite_code')), findsNothing);
    expect(find.byKey(const Key('auth_password')), findsOneWidget);
    expect(find.byKey(const Key('auth_password_repeat')), findsOneWidget);

    await tester.tap(find.text('Вернуться к профилю'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('auth_username')))
          .controller!
          .text,
      'music_user',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('auth_nickname')))
          .controller!
          .text,
      'Музыкант',
    );
  });

  testWidgets('password mismatch is shown before a server request', (
    WidgetTester tester,
  ) async {
    int requests = 0;
    await pumpOnboarding(
      tester,
      signUp: (String username, String nickname, String password) async {
        requests += 1;
        return AuthenticationResult.success;
      },
    );
    await enterSignUpDetails(tester);
    await tester.enterText(
      find.byKey(const Key('auth_password')),
      'strong-password',
    );
    await tester.enterText(
      find.byKey(const Key('auth_password_repeat')),
      'different-pass',
    );
    await tester.tap(find.text('Создать аккаунт'));
    await tester.pump();

    expect(find.text('Пароли не совпадают'), findsOneWidget);
    expect(requests, 0);
  });

  testWidgets(
    'account password shorter than 12 characters is rejected locally',
    (WidgetTester tester) async {
      int requests = 0;
      await pumpOnboarding(
        tester,
        signUp: (String username, String nickname, String password) async {
          requests += 1;
          return AuthenticationResult.success;
        },
      );
      expect(find.byKey(const Key('auth_invite_code')), findsOneWidget);
      await enterSignUpDetails(tester);
      await tester.enterText(
        find.byKey(const Key('auth_password')),
        'strong-pass',
      );
      await tester.enterText(
        find.byKey(const Key('auth_password_repeat')),
        'strong-pass',
      );
      await tester.tap(find.text('Создать аккаунт'));
      await tester.pump();

      expect(find.text('Минимум 12 символов'), findsOneWidget);
      expect(requests, 0);
    },
  );

  testWidgets('username collision keeps both profile fields', (
    WidgetTester tester,
  ) async {
    await pumpOnboarding(
      tester,
      signUp: (String username, String nickname, String password) async =>
          AuthenticationResult.usernameTaken,
    );
    await enterSignUpDetails(tester);
    await tester.enterText(
      find.byKey(const Key('auth_password')),
      'strong-password',
    );
    await tester.enterText(
      find.byKey(const Key('auth_password_repeat')),
      'strong-password',
    );
    await acceptPolicies(tester);
    await tester.tap(find.text('Создать аккаунт'));
    await tester.pumpAndSettle();

    expect(find.text('Добро пожаловать'), findsOneWidget);
    expect(find.text('Это имя пользователя уже занято'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('auth_username')))
          .controller!
          .text,
      'music_user',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('auth_nickname')))
          .controller!
          .text,
      'Музыкант',
    );
  });

  testWidgets('registration requires explicit policy acceptance', (
    WidgetTester tester,
  ) async {
    var requests = 0;
    await pumpOnboarding(
      tester,
      signUp: (String username, String nickname, String password) async {
        requests += 1;
        return AuthenticationResult.success;
      },
    );
    await enterSignUpDetails(tester);
    await tester.enterText(
      find.byKey(const Key('auth_password')),
      'strong-password',
    );
    await tester.enterText(
      find.byKey(const Key('auth_password_repeat')),
      'strong-password',
    );
    await tester.ensureVisible(find.text('Создать аккаунт'));
    await tester.tap(find.text('Создать аккаунт'));
    await tester.pump();

    expect(requests, 0);
    expect(find.textContaining('Примите политику'), findsOneWidget);
  });

  testWidgets('switching to login and back keeps profile input', (
    WidgetTester tester,
  ) async {
    await pumpOnboarding(tester);
    await tester.enterText(
      find.byKey(const Key('auth_username')),
      'music_user',
    );
    await tester.enterText(find.byKey(const Key('auth_nickname')), 'Музыкант');
    await tester.ensureVisible(find.text('Уже есть аккаунт? Войти'));
    await tester.pump();
    await tester.tap(find.text('Уже есть аккаунт? Войти'));
    await tester.pump();
    expect(find.text('С возвращением'), findsOneWidget);

    await tester.tap(find.text('Создать новый аккаунт'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('auth_username')))
          .controller!
          .text,
      'music_user',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('auth_nickname')))
          .controller!
          .text,
      'Музыкант',
    );
  });

  testWidgets('recovery shows the rotated key before opening the account', (
    WidgetTester tester,
  ) async {
    bool authenticated = false;
    int pendingKeyReads = 0;
    final String rotatedKey = 'n' * 43;
    await pumpOnboarding(
      tester,
      mode: AccountOnboardingMode.recovery,
      recover: (String username, String recoveryKey, String password) async =>
          AuthenticationResult.success,
      takePendingRecoveryKey: () {
        pendingKeyReads += 1;
        return rotatedKey;
      },
      onAuthenticated: () => authenticated = true,
    );

    await tester.enterText(
      find.byKey(const Key('auth_username')),
      'recover_user',
    );
    await tester.enterText(
      find.byKey(const Key('auth_recovery_key')),
      'o' * 43,
    );
    await tester.enterText(
      find.byKey(const Key('auth_password')),
      'new secure password',
    );
    await tester.enterText(
      find.byKey(const Key('auth_password_repeat')),
      'new secure password',
    );
    await tester.ensureVisible(find.text('Восстановить аккаунт'));
    await tester.tap(find.text('Восстановить аккаунт'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(pendingKeyReads, 1);
    expect(authenticated, isFalse);
    expect(find.text('Новый код восстановления'), findsOneWidget);
    expect(find.byKey(const Key('rotated_recovery_key')), findsOneWidget);
    expect(find.text(rotatedKey), findsOneWidget);

    await tester.tap(find.text('Я сохранил'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(authenticated, isTrue);
  });
}
