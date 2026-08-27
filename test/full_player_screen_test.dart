import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonanse/core/audio/audio_player_service.dart';
import 'package:resonanse/core/audio/local_player_controller.dart';
import 'package:resonanse/features/library/library_controller.dart';
import 'package:resonanse/features/library/models/track.dart';
import 'package:resonanse/features/rooms/room_controller.dart';
import 'package:resonanse/shared/widgets/full_player_screen.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await AudioPlayerService.instance.initialize();

  late RoomController room;
  late LibraryController library;
  late LocalPlayerController local;

  setUp(() {
    room = RoomController();
    library = LibraryController();
    local = AudioPlayerService.instance.localPlayer;
    local.clear();
  });

  tearDown(() {
    room.dispose();
    local.clear();
  });

  Future<void> pumpPlayer(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<dynamic>>[
          ChangeNotifierProvider<RoomController>.value(value: room),
          ChangeNotifierProvider<LibraryController>.value(value: library),
          ChangeNotifierProvider<LocalPlayerController>.value(value: local),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const Scaffold(
            body: Stack(
              children: <Widget>[
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: <Color>[Color(0xFFC84F7A), Color(0xFF432A88)],
                    ),
                  ),
                  child: SizedBox.expand(),
                ),
                FullPlayerScreen(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder playerScrollable() {
    return find
        .descendant(
          of: find.byKey(const ValueKey<String>('full-player-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
  }

  testWidgets(
    'local glass player fits a narrow Android screen and shows queue',
    (WidgetTester tester) async {
      final List<Track> tracks = <Track>[
        Track(
          id: 'one',
          title: 'Первый трек',
          artist: 'Исполнитель',
          filePath: '/music/one.mp3',
        ),
        Track(
          id: 'two',
          title: 'Второй трек',
          artist: 'Другой исполнитель',
          filePath: '/music/two.mp3',
        ),
      ];
      library.setCurrentPlaylist(tracks, 'one');
      local.setTrack(
        trackId: 'one',
        title: 'Первый трек',
        artist: 'Исполнитель',
        filePath: '/music/one.mp3',
      );
      local.updateDuration(const Duration(minutes: 3));

      await pumpPlayer(tester);

      final ScrollPhysics? physics = tester
          .widget<Scrollable>(playerScrollable())
          .physics;
      expect(physics, isA<AlwaysScrollableScrollPhysics>());
      expect(physics?.parent, isA<BouncingScrollPhysics>());

      expect(find.text('Локальный плеер'), findsOneWidget);
      expect(find.text('Первый трек'), findsWidgets);
      expect(find.text('03:00'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Текущий плейлист'),
        280,
        scrollable: playerScrollable(),
      );
      expect(find.text('Текущий плейлист'), findsOneWidget);
      expect(find.text('Второй трек'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('catalog favorite survives an empty playback queue', (
    WidgetTester tester,
  ) async {
    final Track soundCloudTrack = Track(
      id: 'soundcloud_42',
      catalogId: 'soundcloud_42',
      title: 'SoundCloud track',
      artist: 'Artist',
      filePath: '',
      isLocal: false,
    );
    library.addTracks(<Track>[soundCloudTrack]);
    library.setCurrentPlaylist(<Track>[soundCloudTrack], soundCloudTrack.id);
    library.clearCurrentPlaylist();
    local.setTrack(
      trackId: soundCloudTrack.id,
      title: soundCloudTrack.title,
      artist: soundCloudTrack.artist,
      filePath: '',
    );

    await pumpPlayer(tester);

    expect(find.text('SC'), findsNothing);
    final Finder favorite = find.byTooltip('Избранное');
    final Finder favoriteButton = find.ancestor(
      of: favorite,
      matching: find.byType(IconButton),
    );
    final VoidCallback? onPressed = tester
        .widget<IconButton>(favoriteButton)
        .onPressed;
    expect(onPressed, isNotNull);
    onPressed!();
    await tester.pump();
    expect(library.trackById(soundCloudTrack.id)?.isLiked, isTrue);
  });

  testWidgets('remote catalog track exposes an offline download action', (
    WidgetTester tester,
  ) async {
    final Track soundCloudTrack = Track(
      id: 'soundcloud_77',
      catalogId: 'soundcloud_77',
      title: 'Remote track',
      artist: 'Artist',
      filePath: '',
      isLocal: false,
      sourceUrl: 'https://soundcloud.com/artist/remote-track',
    );
    library.addTracks(<Track>[soundCloudTrack]);
    local.setTrack(
      trackId: soundCloudTrack.id,
      title: soundCloudTrack.title,
      artist: soundCloudTrack.artist,
      filePath: '',
    );

    await pumpPlayer(tester);
    await tester.scrollUntilVisible(
      find.byTooltip('Сохранить для офлайн-прослушивания'),
      260,
      scrollable: playerScrollable(),
    );

    expect(
      find.byTooltip('Сохранить для офлайн-прослушивания'),
      findsOneWidget,
    );
  });

  testWidgets('downloaded catalog track reports that it is available offline', (
    WidgetTester tester,
  ) async {
    final Track soundCloudTrack = Track(
      id: 'soundcloud_78',
      catalogId: 'soundcloud_78',
      title: 'Cached track',
      artist: 'Artist',
      filePath: '/private/cache/track.mp3',
      isLocal: false,
      isDownloaded: true,
    );
    library.addTracks(<Track>[soundCloudTrack]);
    local.setTrack(
      trackId: soundCloudTrack.id,
      title: soundCloudTrack.title,
      artist: soundCloudTrack.artist,
      filePath: soundCloudTrack.filePath,
    );

    await pumpPlayer(tester);
    await tester.scrollUntilVisible(
      find.byTooltip('Трек уже доступен офлайн'),
      260,
      scrollable: playerScrollable(),
    );

    expect(find.byTooltip('Трек уже доступен офлайн'), findsOneWidget);
  });

  testWidgets('room overlay exposes owner, participants, chat and R sync', (
    WidgetTester tester,
  ) async {
    room
      ..activeRoomId = 'room_test'
      ..isConnected = true
      ..isPlaying = true
      ..isLocallyInSync = false
      ..currentTrackUrl = 'http://example.test/current.mp3'
      ..currentTrackTitle = 'Комнатный трек'
      ..currentTrackArtist = 'Автор'
      ..ownerId = 'owner'
      ..ownerNickname = 'Создатель'
      ..participants = <String>['owner', 'guest']
      ..participantProfiles = const <RoomParticipant>[
        RoomParticipant(
          userId: 'owner',
          username: 'owner_name',
          nickname: 'Создатель',
        ),
        RoomParticipant(
          userId: 'guest',
          username: 'guest_name',
          nickname: 'Гость',
        ),
      ]
      ..messages = <ChatMessage>[
        ChatMessage(
          userId: 'guest',
          nickname: 'Гость',
          text: 'Привет комнате',
          timestamp: DateTime(2026),
        ),
      ];

    await pumpPlayer(tester);

    expect(find.text('Комната'), findsOneWidget);
    expect(find.text('СОЗДАТЕЛЬ'), findsOneWidget);
    expect(find.text('R'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Текущий плейлист'),
      280,
      scrollable: playerScrollable(),
    );
    expect(find.text('Текущий плейлист'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Участники'),
      280,
      scrollable: playerScrollable(),
    );
    await tester.scrollUntilVisible(
      find.text('Чат'),
      280,
      scrollable: playerScrollable(),
    );

    expect(find.text('Участники'), findsOneWidget);
    expect(find.text('Создатель'), findsOneWidget);
    expect(find.text('Гость'), findsWidgets);
    expect(find.text('Чат'), findsOneWidget);
    expect(find.text('Привет комнате'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disconnected chat send keeps the draft visible', (
    WidgetTester tester,
  ) async {
    room
      ..activeRoomId = 'offline_room'
      ..isConnected = false
      ..currentTrackTitle = 'Комнатный трек';

    await pumpPlayer(tester);
    await tester.scrollUntilVisible(
      find.text('Чат'),
      320,
      scrollable: playerScrollable(),
    );
    final Finder chatField = find.widgetWithText(
      TextField,
      'Написать сообщение…',
    );
    await tester.enterText(chatField, 'Важный черновик');
    await tester.tap(find.byTooltip('Отправить'));
    await tester.pump();

    expect(find.text('Важный черновик'), findsOneWidget);
    expect(
      find.text('Нет подключения к комнате. Черновик сохранён.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('disconnected room disables upload before opening a picker', (
    WidgetTester tester,
  ) async {
    room
      ..activeRoomId = 'offline_room'
      ..isConnected = false
      ..currentTrackTitle = 'Комнатный трек';

    await pumpPlayer(tester);
    await tester.tap(find.byTooltip('Настройки комнаты'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final Finder uploadTile = find.widgetWithText(ListTile, 'Загрузить трек');
    expect(uploadTile, findsOneWidget);
    expect(tester.widget<ListTile>(uploadTile).enabled, isFalse);
    expect(tester.widget<ListTile>(uploadTile).onTap, isNull);
    expect(find.text('Нет подключения к комнате'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('room leader primary control changes canonical playback intent', (
    WidgetTester tester,
  ) async {
    room
      ..activeRoomId = 'leader_room'
      ..isConnected = true
      ..isPlaying = true
      ..isLocallyInSync = true
      ..currentTrackUrl = 'http://example.test/current.mp3'
      ..currentTrackTitle = 'Комнатный трек';

    await pumpPlayer(tester);

    expect(find.byTooltip('Пауза в комнате'), findsOneWidget);
    await tester.tap(find.byTooltip('Пауза в комнате'));
    await tester.pump();

    expect(room.displayIsPlaying, isFalse);
    expect(find.byTooltip('Воспроизвести в комнате'), findsOneWidget);

    // The optimistic room command intentionally expires after three seconds
    // when no server acknowledgement arrives. Advance the fake clock so this
    // production timer cannot leak past the widget-test boundary.
    await tester.pump(const Duration(seconds: 3));
  });
}
