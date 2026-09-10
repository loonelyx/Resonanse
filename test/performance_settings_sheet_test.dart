import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/network/proxy_settings_service.dart';
import 'package:resonanse/core/utils/library_preferences_service.dart';
import 'package:resonanse/core/utils/performance_mode_service.dart';
import 'package:resonanse/shared/widgets/performance_settings_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(
  PerformanceModeService service,
  ProxySettingsService proxyService, {
  LibraryPreferencesService? libraryPreferences,
}) {
  return MultiProvider(
    providers: <ChangeNotifierProvider<dynamic>>[
      ChangeNotifierProvider<PerformanceModeService>.value(value: service),
      ChangeNotifierProvider<ProxySettingsService>.value(value: proxyService),
      if (libraryPreferences != null)
        ChangeNotifierProvider<LibraryPreferencesService>.value(
          value: libraryPreferences,
        ),
    ],
    child: MaterialApp(
      home: Builder(
        builder: (BuildContext context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => showPerformanceSettingsSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<PerformanceModeService> _serviceWithMode(bool lightMode) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'performance.light_mode': lightMode,
  });
  final PerformanceModeService service = PerformanceModeService();
  await service.load();
  return service;
}

Future<ProxySettingsService> _proxyService() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final ProxySettingsService service = ProxySettingsService();
  await service.load();
  return service;
}

Future<LibraryPreferencesService> _libraryPreferences() async {
  final LibraryPreferencesService service = LibraryPreferencesService();
  await service.load();
  return service;
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

/// The weak-devices toggle, distinct from the proxy toggles added later in
/// the same sheet.
Finder get _lightModeToggle =>
    find.widgetWithText(SwitchListTile, 'Для слабых устройств');

Finder get _deviceTracksToggle => find.widgetWithText(
  SwitchListTile,
  'Добавлять треки с устройства в Недавно прослушанные',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sheet shows the weak-devices toggle bound to the service', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);
    final ProxySettingsService proxyService = await _proxyService();
    final LibraryPreferencesService libraryPreferences =
        await _libraryPreferences();

    await tester.pumpWidget(
      _wrap(service, proxyService, libraryPreferences: libraryPreferences),
    );
    await _openSheet(tester);

    expect(_lightModeToggle, findsOneWidget);
    expect(tester.widget<SwitchListTile>(_lightModeToggle).value, isFalse);
  });

  testWidgets('toggling updates the service immediately', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);
    final ProxySettingsService proxyService = await _proxyService();
    final LibraryPreferencesService libraryPreferences =
        await _libraryPreferences();

    await tester.pumpWidget(
      _wrap(service, proxyService, libraryPreferences: libraryPreferences),
    );
    await _openSheet(tester);

    await tester.tap(_lightModeToggle);
    await tester.pump();

    expect(service.lightModeEnabled, isTrue);
    expect(service.effectsDisabled, isTrue);
  });

  testWidgets('sheet reflects an already-enabled light mode', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(true);
    final ProxySettingsService proxyService = await _proxyService();
    final LibraryPreferencesService libraryPreferences =
        await _libraryPreferences();

    await tester.pumpWidget(
      _wrap(service, proxyService, libraryPreferences: libraryPreferences),
    );
    await _openSheet(tester);

    expect(tester.widget<SwitchListTile>(_lightModeToggle).value, isTrue);
  });

  testWidgets('proxy section exposes address field and scope toggles', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);
    final ProxySettingsService proxyService = await _proxyService();
    final LibraryPreferencesService libraryPreferences =
        await _libraryPreferences();

    await tester.pumpWidget(
      _wrap(service, proxyService, libraryPreferences: libraryPreferences),
    );
    await _openSheet(tester);

    expect(find.text('Прокси'), findsOneWidget);
    // No address yet: the badge lists what can be entered.
    expect(find.text('HTTP · SOCKS5'), findsOneWidget);
    expect(find.text('Проксировать обложки'), findsOneWidget);
    expect(find.text('Проксировать треки и поиск'), findsOneWidget);
    // Disabled by default: the address field is visible but inert.
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
  });

  testWidgets(
    'enabling the proxy activates the address field and persists the URL',
    (WidgetTester tester) async {
      final PerformanceModeService service = await _serviceWithMode(false);
      final ProxySettingsService proxyService = await _proxyService();
      final LibraryPreferencesService libraryPreferences =
          await _libraryPreferences();

      await tester.pumpWidget(
        _wrap(service, proxyService, libraryPreferences: libraryPreferences),
      );
      await _openSheet(tester);

      // The proxy master switch sits next to the section title.
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(Row, 'Прокси'),
          matching: find.byType(Switch),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'http://192.168.1.2:8080');
      await tester.pump();

      expect(proxyService.enabled, isTrue);
      expect(proxyService.isActive, isTrue);
      expect(proxyService.url, 'http://192.168.1.2:8080');
      expect(proxyService.coversProxied, isTrue);
      expect(proxyService.tracksProxied, isTrue);
      expect(find.text('HTTP'), findsOneWidget);

      // The badge follows the address type.
      await tester.enterText(
        find.byType(TextField),
        'socks5://me:pw@192.168.1.2:1080',
      );
      await tester.pump();
      expect(find.text('SOCKS5'), findsOneWidget);
      expect(proxyService.endpoint?.username, 'me');
      expect(proxyService.isActive, isTrue);
    },
  );

  testWidgets(
    'library section shows the device-tracks toggle, off by default',
    (WidgetTester tester) async {
      final PerformanceModeService service = await _serviceWithMode(false);
      final ProxySettingsService proxyService = await _proxyService();
      final LibraryPreferencesService libraryPreferences =
          await _libraryPreferences();

      await tester.pumpWidget(
        _wrap(service, proxyService, libraryPreferences: libraryPreferences),
      );
      await _openSheet(tester);

      expect(find.text('Библиотека'), findsOneWidget);
      expect(_deviceTracksToggle, findsOneWidget);
      expect(tester.widget<SwitchListTile>(_deviceTracksToggle).value, isFalse);
    },
  );

  testWidgets('toggling the device-tracks switch persists the preference', (
    WidgetTester tester,
  ) async {
    final PerformanceModeService service = await _serviceWithMode(false);
    final ProxySettingsService proxyService = await _proxyService();
    final LibraryPreferencesService libraryPreferences =
        await _libraryPreferences();

    await tester.pumpWidget(
      _wrap(service, proxyService, libraryPreferences: libraryPreferences),
    );
    await _openSheet(tester);

    await tester.tap(_deviceTracksToggle);
    await tester.pump();

    expect(libraryPreferences.deviceTracksInRecent, isTrue);

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('library.device_tracks_in_recent'), isTrue);
  });
}
