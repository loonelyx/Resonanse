# Resonanse — план завершения аудита производительности

**Статус:** выполняется вручную, без субагентов.
**Источник требований:** `AppData/Local/hermes/attachments/audit-2.txt`.
**Дата:** 2026-09-06.

## Цель

Закрыть подтверждённые high-impact пункты аудита без изменения визуального дизайна, затем прогнать полную проверку и отдельно отметить то, что требует реального устройства, production-like нагрузки или юридического решения.

## Уже реализовано в рабочем дереве

- SQLite v8: индексы для FK/query hot paths, удаление дублирующих индексов, `ANALYZE`, периодический `PRAGMA optimize`, cache/mmap/temp SQLite profile.
- Убран `last_seen_at` UPDATE на каждый WebSocket-фрейм.
- Full player: общий `BackdropGroup`/`grouped: true`, внешний selector больше не зависит от chat/participant revisions.
- Palette extraction: `compute()` + ограниченный LRU-кэш.
- Search/library: Map-индексы, инкрементальная дедупликация страниц, batch upsert вместо полной перезаписи аккаунта.
- Artwork availability: асинхронная bounded-проверка вместо синхронного sweep.
- Artwork/audio relay: running byte totals, bounded pending queues, streaming artwork body.
- SoundCloud playback: in-flight coalescing и TTL-кэш.
- Backend auth/status: один user-row lookup, кэш usage stats, индекс sockets-by-user.
- Rate limiter: in-place trimming timestamp prefixes.
- Startup copy queue: coalesced flush и backoff; catalog search batching.
- Android/CI: Jetifier выключен, `resConfigs("ru")`, adaptive dependency убрана, italic runtime font и runtime asset directory убраны из `pubspec`, Codemagic использует split-per-ABI.
- Исправлен Windows Flutter blocker: asset glob `*.svg` заменён явным списком SVG.

## Что сделано после создания плана

- Добавлены timeout cleanup callbacks для `_playCatalogTrack`, `setLocalPlaybackIntent` и `stop`.
- Frame-level `_log` в `RoomController` заграждён `assert`-режимом.
- Проверено: `flutter analyze` — clean; Dart format — clean; `npm run lint` — clean; Node — 29 suites / 244 tests; index benchmark — реальные замеры x59.5 / x450.1 / x15.0 / x3.5.
- После исправления asset manifest полный Flutter suite завершился: **433 passed, 2 skipped**.

## Следующий порядок работ

### 1. Проверить текущие изменения

```bash
git -C 'D:/.cursor/projects/Resonanse' status --short --branch
git -C 'D:/.cursor/projects/Resonanse' diff --check
```

Не делать reset/checkout и не трогать чужие изменения.

### 2. Доделать оставшиеся high-confidence client hot paths

1. Проверить focused tests для новых queue timeout callbacks; при необходимости добавить regression test в `test/latest_operation_queue_test.dart`.
2. Добавить bounded exponential backoff в `CatalogService.prepareRoomPlayback`, сохранив общий deadline и managed URL contract.
3. Ограничить `_pendingServerCopies` по размеру и проверить reconnect burst.
4. Решить судьбу `home_screen.dart` full-page `AnimatedOpacity`: удалять только при доказуемой визуальной эквивалентности; иначе оставить как device-profile candidate.
5. Проверить, что оставшиеся `AnimatedOpacity` в rooms — локальная empty-state анимация, не hot path.

Для каждого изменения: тест сначала, RED → GREEN → format/analyze.

### 3. Доделать сервер/SQLite

1. Добавить тест миграции v8: индексы, отсутствие redundant indexes, `sqlite_stat1`.
2. Проверить остаточные `getTrack` reads; JOIN делать только если сохраняется ownership/job behavior.
3. Убрать exceptional synchronous upload quota walk или документировать, почему reservation accounting недостаточен.
4. Проверить signed media route: убрать лишний `stat` только если `sendBoundedMedia` сохраняет все проверки; `immutable` использовать только при корректной expiry/security модели.
5. Добавить/проверить тесты socket index, rate limiter, relay queue и ingestion retention.
6. Для prepared statements сначала сделать benchmark. Не внедрять без измеренного выигрыша.
7. Для `VACUUM`/`auto_vacuum` выбрать безопасную operational policy; не запускать VACUUM на live DB.

### 4. Сборка и размер

```bash
flutter build apk --release \
  --split-per-abi \
  --obfuscate \
  --split-debug-info=build/app/outputs/symbols \
  --dart-define=API_BASE_URL=https://example.invalid \
  --dart-define=WS_URL=wss://example.invalid
```

Проверить реальные размеры каждого APK, ABI, наличие mapping/symbols, отсутствие `libsqlite3.so`, italic font и `icon.png` в runtime assets. Не называть `.invalid` сетевую сборку рабочей.

Проверить R8 mapping/seeds и `apksigner`, если инструмент доступен. Runtime R8 verification требует физического Android-устройства.

### 5. Финальная верификация строго последовательно

```bash
flutter analyze
dart format --output=none --set-exit-if-changed lib test
flutter test

cd server
npm run lint
npm test -- --runInBand
npm audit --audit-level=moderate
node scripts/bench-indexes.js
```

На Windows не запускать Flutter и Jest одновременно.

### 6. Финальный отчёт

Для каждого пункта аудита использовать ровно одну категорию:

- **Done — verified**: код и свежая проверка/benchmark.
- **Done — source only**: код есть, но свежей полной/device проверки нет.
- **Partial**: часть механизма исправлена, остаток существует.
- **Not done**: не реализовано.
- **Environment-gated**: нужен телефон, production-like DB/load, реальный HTTPS/WSS, Codemagic или governance/legal approval.

Обязательно указать свежие команды, test counts, benchmark values, APK paths/sizes и известные блокеры.

## Не закрывать молча

- real-device frame timeline, jank/heat measurements;
- release APK install/start/playback/R8 smoke;
- live production DB load и server soak;
- real endpoint, upgrade/rollback и operations drill;
- prepared statements без benchmark justification;
- safe VACUUM policy;
- legal/governance approval owner-accepted SoundCloud/content risks;
- dead-file cleanup, если reference search не доказал безопасность удаления.
