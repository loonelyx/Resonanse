import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:provider/provider.dart';

import 'app/app.dart';
import 'app/bootstrap.dart';
import 'core/audio/audio_player_service.dart';
import 'core/audio/local_player_controller.dart';
import 'core/network/proxy_settings_service.dart';
import 'core/utils/artwork_reload_service.dart';
import 'core/utils/auth_service.dart';
import 'core/utils/artwork_cache_manager.dart';
import 'core/utils/audio_file_picker.dart';
import 'core/utils/backend_status_service.dart';
import 'core/utils/catalog_service.dart';
import 'core/utils/device_performance_service.dart';
import 'core/utils/error_log_service.dart';
import 'core/utils/library_preferences_service.dart';
import 'core/utils/performance_mode_service.dart';
import 'core/utils/soundcloud_client.dart';
import 'features/library/library_controller.dart';
import 'features/library/models/catalog_track.dart';
import 'features/library/models/track.dart';
import 'features/rooms/room_controller.dart';

/// Created eagerly so the bootstrap device-profile step can preload the
/// persisted preference before the first frame renders.
final PerformanceModeService performanceModeService = PerformanceModeService();

/// User-configured proxy for SoundCloud traffic; wired into every
/// SoundCloud-bound HTTP client before the UI starts.
final ProxySettingsService proxySettingsService = ProxySettingsService();
late final ProxyAwareHttpClientFactory proxyHttpClientFactory;

/// Library-wide user preferences (settings sheet, "Библиотека" section).
final LibraryPreferencesService libraryPreferencesService =
    LibraryPreferencesService();

void _wireProxyFactories() {
  proxyHttpClientFactory = ProxyAwareHttpClientFactory(proxySettingsService);
  // Search, resolve and stream downloads share the tracks scope.
  soundCloudHttpClientFactory = proxyHttpClientFactory.tracksClient;
  // Artwork downloads use the covers scope.
  artworkHttpClientFactory = proxyHttpClientFactory.coversClient;
  // Direct SoundCloud playback streams follow the tracks scope as well, so
  // the proxy carries everything SoundCloud-bound, not just search and covers.
  AudioPlayerService.catalogStreamProxied = () =>
      proxySettingsService.tracksProxied;
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorLogService.installGlobalHandlers();
  _wireProxyFactories();

  runApp(
    ResonanseBootstrap(
      dependencies: AppBootstrapDependencies(
        configureSystemUi: _configureSystemUi,
        initializeDeviceProfile: () async {
          await DevicePerformanceService.initialize();
          await performanceModeService.load();
          // Measured raster time and thermal status move the shader's quality
          // rung from here on; the learned rung was just restored by load().
          performanceModeService.startAdaptiveShaderQuality();
          await proxySettingsService.load();
          await libraryPreferencesService.load();
        },
        maintainPickerCache: () async {
          await AudioPickerCacheManager.instance.reconcile(removeAll: true);
        },
        maintainArtworkCache: () async {
          await ArtworkCacheManager.instance.reconcile();
        },
        initializeAudioBackground: () => JustAudioBackground.init(
          androidNotificationChannelId: 'com.resonanse.audio.channel',
          androidNotificationChannelName: 'Resonanse Playback',
          androidNotificationOngoing: true,
        ),
        initializeAudioEngine: AudioPlayerService.instance.initialize,
        loadLocalSession: AuthService.instance.load,
        recordError: ErrorLogService.record,
      ),
      readyBuilder: _buildReadyApplication,
    ),
  );
}

Future<void> _configureSystemUi() async {
  // Edge-to-Edge: мягкий вариант без принудительных флагов
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // Прозрачные системные панели
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
}

Widget _buildReadyApplication(BuildContext context) {
  return MultiProvider(
    providers: <ChangeNotifierProvider<dynamic>>[
      ChangeNotifierProvider<BackendStatusService>(
        create: (_) {
          final BackendStatusService service = BackendStatusService();
          bool wasConnected = false;
          service.addListener(() {
            CatalogService.updateServerConnection(service.isConnected);
            AuthService.instance.updateServerConnection(service.isConnected);
            // A regained backend heartbeat is the cheapest signal that cover
            // retries (server relay or direct CDN) might succeed now.
            final LibraryController? library = _appLibraryController;
            if (service.isConnected && !wasConnected && library != null) {
              artworkReloadServiceFor(library).scheduleOnConnectivityRestored();
            }
            wasConnected = service.isConnected;
          });
          CatalogService.updateServerConnection(service.isConnected);
          AuthService.instance.updateServerConnection(service.isConnected);
          service.startMonitoring();
          return service;
        },
      ),
      ChangeNotifierProvider<RoomController>(create: (_) => RoomController()),
      ChangeNotifierProvider<LibraryController>(
        create: (_) {
          final LibraryController controller = LibraryController(
            accountId: AuthService.instance.accountId,
            libraryPreferences: libraryPreferencesService,
          );
          _appLibraryController = controller;
          AudioPlayerService.instance.setLibraryController(controller);
          unawaited(_initializeLibraryCatalogSync(controller));
          return controller;
        },
      ),
      ChangeNotifierProvider<PerformanceModeService>.value(
        value: performanceModeService,
      ),
      ChangeNotifierProvider<ProxySettingsService>.value(
        value: proxySettingsService,
      ),
      ChangeNotifierProvider<LibraryPreferencesService>.value(
        value: libraryPreferencesService,
      ),
      ChangeNotifierProvider<LocalPlayerController>.value(
        value: AudioPlayerService.instance.localPlayer,
      ),
    ],
    child: const ResonanseApp(),
  );
}

/// Re-downloads covers that failed earlier (VPN off, CDN blocked). Runs once
/// the backend heartbeat confirms connectivity again; feeds recovered paths
/// back into the library so rows repaint through notifyListeners.
LibraryController? _appLibraryController;
ArtworkReloadService? _appArtworkReloadService;

ArtworkReloadService artworkReloadServiceFor(LibraryController controller) {
  return _appArtworkReloadService ??= ArtworkReloadService(
    readTracks: () async => <Track>[...controller.tracks],
    saveArtwork: (Track track, String path) =>
        controller.setTrackArtworkPath(track.id, path),
  );
}

Future<void> _initializeLibraryCatalogSync(LibraryController controller) async {
  await controller.initialize();
  final List<CatalogTrack> pending = <CatalogTrack>[];
  for (final Track track in controller.tracks) {
    final String catalogId = track.catalogId?.trim() ?? '';
    final String sourceUrl = track.sourceUrl?.trim() ?? '';
    final bool userKeptTrack = track.lastPlayed != null || track.isDownloaded;
    if (catalogId.isEmpty || sourceUrl.isEmpty || !userKeptTrack) continue;
    pending.add(
      CatalogTrack(
        id: catalogId,
        provider: 'soundcloud',
        title: track.title,
        artist: track.artist,
        storageState: track.isStoredOnServer ? 'stored' : 'remote',
        sourceUrl: sourceUrl,
        artworkUrl: track.artworkUrl,
        duration: track.duration,
      ),
    );
  }
  await CatalogService.syncAllToServer(pending);
}
