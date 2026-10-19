# Resonanse — полный технический, продуктовый и security-аудит

> Дата среза: 5 августа 2026 года
> Объект: текущее рабочее дерево, включая незакоммиченные файлы
> Основной продуктовый приоритет: Android APK, прямое распространение через авторский Telegram-канал
> Версия приложения: `1.0.0+6`, protocol version `1`
> Статус remediation: **68/70 технически исправлено** — все 22 P1 и 46/48 P2; риски P2-27/P2-28 приняты владельцем для неофициального direct APK, но не получили legal/governance approval

## 1. Итог в одном абзаце

Resonanse — содержательная Android-first система: локальная SQLite-медиатека и
фоновый плеер, recovery-аккаунты, публичные/приватные комнаты, WebSocket-чат и
синхронизация, загрузка аудио и production-default-off SoundCloud ingest, явно включённый в
production template по решению владельца.
Текущий срез проходит analyzer, 242 Flutter и 178 server tests; dependency audit
чист. Из 70 исходных пунктов закрыты 68. Помимо всех P1 устранены logging,
contracts, deployment baseline, локальная SQLite, Android privacy/lifecycle и
typed-error риски. Для P2-27 технически готовы consent/export/erasure/block/report/
moderation и runbooks, а для P2-28 удалены bundled FFmpeg binaries и добавлен
catalog master switch. Закрыть эти два пункта как `APPROVED` без governance/legal
решения нельзя. Владелец вместо этого зафиксировал `ACCEPTED_BY_OWNER` для
public-web, download, storage, transcode и внешней FFmpeg build. Постоянный
Android release key создан, а локальный signing candidate проверен; он использует
`.invalid` endpoint и поэтому не является рабочей сетевой сборкой. Магазины, iOS
и desktop отложены.

## 2. Решение о готовности

| Контур | Вердикт | Обоснование |
|---|---|---|
| Локальная разработка | Да | анализаторы, unit/widget/integration server tests зелёные |
| Profile APK в доверенной LAN | Да, с тестовыми данными | HTTP/WS cleartext допустим только в изолированной домашней сети |
| Закрытый Android alpha | Да, после device smoke | P1 закрыт; нужен прогон на целевых телефонах/сетях |
| Ограниченная Telegram alpha | После endpoint и device smoke | Постоянный ключ и checksum готовы; текущий APK использует нерабочий `.invalid` endpoint |
| Широкий direct APK release | Пока нет | Два риска приняты владельцем, но нет реального endpoint, device matrix, live operations drill и независимого security review |
| Google Play/App Store | Не планируются | магазинный rollout не входит в продуктовую цель |
| Несколько server instances | Нет | room runtime in-memory, shared state/pub-sub отсутствуют |
| iOS/Desktop/Web | Нет | сгенерированные host folders не равны поддерживаемому продукту |

В аудите не найден отдельный unauthenticated remote exploit уровня «мгновенное
выполнение кода/полная утечка всей базы», который сам по себе получил бы P0.
Первоначальный P1 gate закрыт. Строгий release gate по умолчанию требует
`APPROVED`. Для неофициальной сборки существует только явный режим
`owner_accepted`, который проверяет отдельную запись и не маскирует риск под
approval. Широкую сборку всё ещё нельзя считать подтверждённой без реального
endpoint, production operations drill, real-device soak и security review.

## 3. Шкала приоритетов

- **P0 — release gate:** публичное развёртывание или обновление существующей production-инсталляции запрещено.
- **P1 — до закрытого alpha/beta:** нарушение auth/state/data инварианта, реальный DoS, потеря/смешение данных или отказ upgrade.
- **P2 — до production:** устойчивость, privacy, эксплуатация, масштабирование, важный UX и глубокое тестирование.
- **P3 — плановый долг:** поддерживаемость, polish, будущие платформы и небольшие hardening-улучшения.

## 4. Методика и границы

Проведены:

- инвентаризация Flutter, Android host, Node.js, SQLite, WebSocket, каталога, тестов, зависимостей и CI;
- чтение ключевых data flow от UI до persistence/media storage;
- проверка auth, recovery, token/ticket, room membership/leadership, upload и catalog trust boundaries;
- `flutter analyze`, `flutter test --coverage`, Dart format check;
- ESLint, Jest с coverage, `npm audit`, dependency outdated checks;
- profile APK build с явными LAN URL;
- отдельные конкурентные прогоны parallel `POST /rooms` и двух WS joins;
- read-only integrity/reconciliation проверка текущей локальной SQLite и media roots;
- сравнение фактического кода с README, старым AUDIT и вспомогательной документацией.

Не проводились:

- внешний black-box penetration test из Internet;
- длительный load/soak/fuzz тест;
- MITM/edge/reverse-proxy стенд;
- Android instrumentation на реальном наборе OS/device;
- два физических телефона с измерением drift;
- звонок/Bluetooth/headset/background/battery torture test;
- юридическое заключение по SoundCloud, FFmpeg и контенту;
- восстановление из реального backup.

Следовательно, формулировка «не найдено» означает только отсутствие подтверждения в проверенном срезе, а не математическое доказательство безопасности.

## 5. Количественный срез

### 5.1 Код

| Контур | Файлы | Объём |
|---|---:|---:|
| Runtime Dart (`lib/`) | 56 | 19 679 строк |
| Flutter tests (`test/`) | 38 | 5 637 строк |
| Runtime/ops JS (`server/`, без tests/node_modules/coverage) | 24 | 9 729 строк |
| Jest (`server/tests/`) | 22 | 4 628 строк |
| Всего Dart | 94 | 25 316 строк |
| Всего JS | 46 | 14 357 строк |

Крупнейшие точки концентрации сложности:

| Файл | Примерный размер | Риск |
|---|---:|---|
| `server/index.js` | 3228 строк | HTTP, WS, rooms, upload, lifecycle |
| `lib/shared/widgets/full_player_screen.dart` | 2228 строк | playback/room/chat/UI в одном узле |
| `server/database.js` | 2247 строк | schema, queries и transactions |
| `lib/features/library/library_screen.dart` | 1362 строки | каталог, local/room playback и UI orchestration |
| `lib/features/library/library_controller.dart` | 1329 строк | persistence, scan, playlists/catalog merge |
| `lib/features/rooms/room_controller.dart` | 1413 строк | socket lifecycle, sync, player и state |
| `lib/features/rooms/rooms_screen.dart` | 989 строк | room list/create/join/UI |

### 5.2 Проверки

Это срез аудита от 2 августа 2026 года, он оставлен как доказательство того среза.
Актуальные счётчики — в таблице «Текущий статус» README (на 19 октября 2026:
Jest 251 тест, 30 suites).

| Проверка | Результат |
|---|---:|
| `flutter analyze` | 0 проблем |
| Flutter tests | 242/242, 38 файлов |
| Flutter coverage | 5137/8567 unique source lines = 59,96% |
| ESLint | 0 проблем |
| Jest | 178/178, 23 suites |
| Server statements | 77,79% |
| Server lines | 81,14% |
| Server functions | 85,89% |
| Server branches | 65,83% |
| `npm audit --audit-level=high` | 0 известных уязвимостей |
| Node license inventory | 557 package records; 2 UNKNOWN metadata |
| Debug APK | успешно, 202 870 157 bytes |

Debug APK собран после Kotlin/FileProvider/sensitive clipboard/account export
изменений. Profile/release и фактическая подпись остаются отдельным release smoke.

### 5.3 Локальные данные

Read-only проверка текущей dev SQLite показала:

- `PRAGMA integrity_check = ok`;
- 0 foreign-key violations;
- 2 пользователя и 4 неактивные комнаты;
- 26 catalog tracks/jobs;
- 26 catalog media files, 151 649 030 bytes;
- 0 missing/orphan/size mismatch в проверенном локальном срезе.

Это полезный сигнал целостности текущей машины. SQLite backup/restore теперь
проверяется автоматизированными temp-fixtures; startup media reconciliation и
production-like encrypted off-host drill всё ещё отдельные operations-задачи.

## 6. Реальная платформа и продуктовый охват

### 6.1 Android — фактическая цель

Android host реализует:

- AES-GCM secure storage с ключом в Android Keystore;
- file picker с потоковым копированием по 64 KiB и 50 MiB cap;
- audio metadata/artwork extraction;
- external link и device performance method channels;
- Android 13+ `READ_MEDIA_AUDIO` и legacy storage permission;
- foreground media service/notification;
- отдельный `.dev` application ID и cleartext только в debug/profile;
- release transport validation HTTPS/WSS.

### 6.2 Почему iOS/Desktop/Web нельзя рекламировать

- Web не компилируется/не работает из-за `dart:io`, `IOWebSocketChannel` и native file/audio assumptions.
- Windows/Linux generated plugin registrants не подтверждают нужный audio/background stack.
- `AudioMetadataService` бросает `UnsupportedError` вне Android.
- secure storage и другие MethodChannel implementations не унифицированы по hosts.
- macOS может получить `MissingPluginException`, а sandbox entitlement для user-selected file не подготовлен.
- iOS не имеет подтверждённого end-to-end build/device flow; external update link channel реализован только Android.
- Codemagic содержит только Android workflow.

Host folders следует считать scaffolding, а не support matrix.

## 7. Архитектурная карта

```text
Flutter ChangeNotifier / Provider
├─ AuthService ───────────── HTTP auth/profile ───────────────┐
├─ LibraryController ─────── local FS + SharedPreferences     │
├─ AudioPlayerService ────── just_audio / audio_session       │
├─ CatalogService ────────── HTTP catalog/play/ingest         │
└─ RoomController ────────── WS ticket + room protocol ───────┤
                                                               ▼
                                                   Express + ws monolith
                                                   ├─ HMAC auth + bcrypt
                                                   ├─ in-memory rooms/maps
                                                   ├─ SQLite single connection
                                                   ├─ room upload disk
                                                   └─ SoundCloud ingest worker
                                                       ├─ allowlisted remote media
                                                       ├─ FFmpeg/FFprobe
                                                       └─ content-addressed MP3
```

### 7.1 Источники истины

| Данные | Источник истины | Persistence |
|---|---|---|
| Account/profile | server SQLite | да |
| Access-token validity | HMAC + per-user SQLite secret | да |
| Recovery credential | client plaintext value + server bcrypt hash | частично |
| Active room runtime | Node.js memory | нет после restart |
| Room record/history | SQLite | да, но startup деактивирует active rooms |
| Chat | SQLite, последние 100/room | до cleanup room |
| Current local library | Android filesystem + client snapshot | локально |
| Likes/history/playlists | global SharedPreferences keys | локально, не account scoped |
| Room uploads | disk + bearer token map in memory | файл есть, token state нет после restart |
| Catalog metadata/jobs | SQLite | да |
| Catalog MP3 | content-addressed filesystem | да |

### 7.2 Масштабирование

Текущий сервер должен работать строго одним процессом. Node cluster, два контейнера или blue/green одновременно создадут split-brain: runtime комнат и media/ticket maps локальны процессу, а каждый startup деактивирует комнаты в общей SQLite. Горизонтальное масштабирование требует shared presence/state, distributed lock/queue и pub-sub либо sticky ownership rooms.

## 8. Полный перечень реализованных особенностей

### 8.1 Аккаунт и профиль

- signup по username/nickname/password и client-generated recovery key;
- case-insensitive unique username;
- login с constant-work dummy bcrypt path для неизвестного пользователя;
- recovery по username + recovery key с новым паролем;
- password change, global logout и account deletion;
- HMAC access token TTL 30 дней, refresh window 7 дней;
- per-user token secret позволяет отозвать все access tokens;
- logout/password/recovery отзывают WS tickets и активные sockets;
- offline-first startup при локальной сохранённой сессии;
- профиль, nickname, registration UI и diagnostic report.

### 8.2 Локальная библиотека и player

- сканирование поддерживаемых audio files, верхняя граница 5000;
- метаданные, artwork cache, стабильные local track IDs;
- likes, recent/history, local playlists и queue;
- local playback, seek, completion, foreground/background notification;
- generation guards от части stale async audio operations;
- audio interruption suppression для room mode;
- low-RAM detection, bounded 128×128 palette decode и облегчённый shader;
- mini player и full player;
- catalog track hydration и запоминание.

### 8.3 Комнаты

- public/private room creation, bcrypt room password;
- максимум 4 участника и 100 комнат;
- одноразовый WS ticket вместо access token в URL;
- server-authoritative identity и leader-only command checks;
- несколько sockets одного user с сохранением membership до последнего disconnect;
- room/track/playback version counters;
- reconnect, heartbeat, join rejection reasons;
- server position, seek/play/pause/sync и correction threshold около 500 ms;
- profile update broadcasts;
- чат с server timestamp и историей 100 сообщений;
- leader upload token, managed media validation и playlist-ended room close.

### 8.4 Медиа и каталог

- room upload: MP3/WAV/OGG/M4A/FLAC, 50 MiB, MIME/extension/magic и bounded FFprobe container/codec/stream/duration validation;
- client file copy stream 64 KiB, не materializes full Java byte array;
- `path.basename()` и storage containment;
- room/global quotas и orphan cleanup intent;
- SoundCloud search/resolve/play/import;
- official API credentials или public-web bootstrap;
- HTTPS and hostname allowlists для SoundCloud media/redirects;
- discovery cache 15 минут/1000 entries;
- deduplicated ingestion job на catalog track;
- sequential worker с retry backoff;
- FFmpeg transcode в MP3 и FFprobe duration/codec checks;
- SHA-256 content-addressed publish;
- signed 12-hour catalog media URL;
- отдельные room upload и catalog roots.

## 9. Что сделано хорошо

### 9.1 Клиент

- Разделение `app/core/features/shared` понятно для текущего масштаба.
- `ChangeNotifier`/Provider используется последовательно и без смешения нескольких state frameworks.
- Audio source changes имеют generation protection от stale completion.
- Release transport policy проверяется до сетевой передачи credentials.
- LAN discovery отключён в release и не прикрепляет auth к probes.
- Android picker копирует content URI потоково с cap, снижая OOM-риск старых устройств.
- Ошибки логируются с redaction для token/media/path patterns в основном клиентском error log.
- Low-RAM shader и bounded artwork decode — редкая и полезная забота о слабых устройствах.

### 9.2 Сервер

- Access token не находится в WebSocket URL.
- WS tickets одноразовые, случайные и короткоживущие.
- Account password prehash корректно закрывает 72-byte bcrypt truncation.
- HMAC сравнивается constant-time, user secrets позволяют глобальный revoke.
- Все SQL values передаются параметрами.
- Managed media enforcement и allowlist снижают SSRF-риск.
- Catalog staging → validation → atomic publish лучше прямой записи в permanent root.
- Catalog/room roots разделены и проверяются lexical containment.
- Multiple sockets одного пользователя учитываются при disconnect.
- Room state versions дают основу для разрешения stale сообщений.
- Тесты создают fresh temp DB/uploads/catalog и не загрязняют рабочую базу.
- Production startup guard требует allowed origins, edge secret и public HTTPS base URL.
- `npm audit` не показывает известных dependency vulnerabilities.

## 10. P0 release gate после remediation

Первые семь технических условий исходного gate выполнены и покрыты тестами:
legacy migration, атомарная active-room reservation, owner-first лидерство,
WS upgrade admission, upload byte reservation, общий SQLite scheduler и
fail-closed client secrets/token refresh. Не выполнено прежнее условие 8 —
полный critical-room flow на двух физических устройствах.

Публичный релиз теперь блокируют:

1. real-device Android matrix и длительный multi-device sync/reconnect soak;
2. scheduled encrypted off-host backup, retention и production-like restore drill;
3. structured logs, request ID, metrics, alerts, deployment и rollback;
4. privacy/terms/export/retention/moderation и policy удаления данных из logs/backups;
5. SoundCloud/FFmpeg/content-rights решение и корневая лицензия;
6. независимый security review перед широкой публикацией.

## 11. P1 — устранённые блокеры alpha/beta (исторический baseline)

Ниже сохранены исходные доказательства и impact, чтобы аудит не терял историю.
Они описывают состояние до remediation и **не являются текущими дефектами**.
Фактический статус:

| ID | Статус и реализованное закрытие |
|---|---|
| P1-01 | `leader_id = owner_id` при создании; guest-first и owner reconnect tests |
| P1-02/03 | `active_user_rooms`, `BEGIN IMMEDIATE`, атомарные create/join/capacity tests |
| P1-04 | `PRAGMA user_version` v6 и legacy fixture migration |
| P1-05 | ticket consume до WS upgrade, admission reservation, violation budget |
| P1-06 | Content-Length/body/parts limits, per-room lock, global byte reservation, abort cleanup |
| P1-07 | единый SQLite scheduler и forced-rollback isolation test |
| P1-08/09 | secure storage fail closed, scheduled/single-flight refresh и lifecycle handling |
| P1-10 | account-scoped snapshot/artwork, crash-safe legacy claim, logout/delete policy |
| P1-11/12 | latest-wins audio operations и canonical room primary control |
| P1-13 | mandatory release signing, Codemagic signed AAB + checksum scaffolding |
| P1-14/15 | ticket retry reconnect и account-scoped normalized recovery keys |
| P1-16/17/18 | stable local IDs, safe catalog merge, primary→backup recovery/repair |
| P1-19/20/21 | idempotent leave/finally, unified source queue, leader seek |
| P1-22 | iOS external-link channel для mandatory update |

### P1-01. Первоначальное лидерство может получить не владелец

**Доказательство.** `createRoomState()` сохраняет `ownerId`, но создаёт `leaderId: null` (`server/index.js`, область 238–258). При join выполняется `if (!room.leaderId) room.leaderId = effectiveUserId` (область 1526–1529).

**Сценарий.** Владелец создаёт публичную комнату; другой пользователь видит её в `/rooms` и успевает войти первым. Он становится лидером и получает разрешение на upload/play/pause/seek/track/`playlistEnded`.

**Impact.** Authorization semantics расходится с продуктовым ожиданием «создатель управляет комнатой»; приглашённый может закрыть комнату и управлять воспроизведением.

**Исправление.** Устанавливать initial `leaderId = ownerId` в persistent/runtime state. Если owner обязан сначала подключиться, до его join комната не должна отдавать control другому. Добавить integration test: guest joins first → guest не лидер → owner joins → owner лидер.

### P1-02. Параллельное создание обходит «одна комната на владельца»

**Доказательство.** `activeRoomForUser()` вызывается до bcrypt/INSERT, а check и mutation не образуют транзакцию (`server/index.js`, 1213–1285). В схеме нет partial unique constraint/отдельной reservation table.

**Воспроизведение.** Два параллельных `POST /rooms` с одним token оба вернули `201` и создали две active rooms.

**Impact.** Нарушение глобального инварианта, обход room cap, несколько ownership/leadership состояний и orphan lifecycle.

**Исправление.** Таблица `active_user_room(user_id PRIMARY KEY, room_id UNIQUE)` или эквивалент; создание room и reservation owner выполняются в `BEGIN IMMEDIATE`; constraint conflict возвращает 409.

### P1-03. Параллельный WS join помещает пользователя в две комнаты

**Доказательство.** Проверка active room и дальнейшие in-memory/SQLite mutations разделены await boundaries (`server/index.js`, 1473–1543). Unique есть только на `(room_id, user_id)`.

**Воспроизведение.** Два sockets одного user одновременно получили `joinAccepted` в разных rooms; обе participation rows появились в SQLite.

**Impact.** Один account может иметь два room contexts, несколько leadership ролей, несовместимое RTT/state и некорректный disconnect cleanup.

**Исправление.** Та же DB-enforced active membership reservation, общая create/join transaction или per-user mutex поверх constraint; при DB error — fail closed и rollback memory.

### P1-04. Старая SQLite запускается, но auth ломается

**Доказательство.** `initDatabase()` делает `CREATE TABLE IF NOT EXISTS users` с `password_hash`, но не меняет существующую `users`. Единственный `ALTER TABLE` касается `catalog_tracks.playback_count` (`server/database.js`, 34–136). Старый tracked schema не имел `password_hash`.

**Impact.** Обновление поверх прежней `resonanse.db` проходит startup, после чего signup/login/recovery падают с `no such column: password_hash`. Это скрытая недоступность и риск неуправляемой ручной миграции.

**Почему тесты зелёные.** Все тесты создают fresh temp DB.

**Исправление.** `PRAGMA user_version`, последовательные idempotent migrations, transactional table rebuild для tightening NOT NULL, backup перед upgrade, fixture старой схемы и upgrade integration test.

### P1-05. Неаутентифицированные WS могут исчерпать connection slots

**Доказательство.** Connection принимается до наличия/валидации ticket; без ticket `authenticated=false`, но socket остаётся открытым (`server/index.js`, 1933–1988). Текущий тест специально подключается без ticket и получает только `joinRejected`.

**Дополнительный bypass.** Invalid JSON возвращается до user rate limit; binary frame обрабатывается вне chain/rate limiter.

**Impact.** Атакующий занимает все `MAX_WS_CLIENTS=1000`, поддерживая heartbeat, и создаёт parse/response load до 32 KiB на frame.

**Исправление.** Consume ticket на HTTP upgrade либо закрывать missing/invalid/expired ticket немедленно; короткий auth deadline; per-IP/subnet/ASN edge limits; malformed budget и close после нескольких violations; byte/concurrency budgets.

### P1-06. Multipart и storage quota проверяются слишком поздно

**Доказательство.** Multer сначала пишет файл до 50 MiB, затем `uploadStorageBytes()` проверяет global quota (`server/index.js`, 666–689 и 1292–1311). `parts`, `fields`, `fieldSize`, header pairs и concurrency не ограничены достаточно.

**Impact.** Параллельные uploads проходят один precheck, временно или фактически превышают quota, заполняют диск; большое число form fields расходует RAM. Burst — до 10×50 MiB/IP/min при текущем limiter.

**Исправление.** Edge body/time/concurrency limits; Multer field/part/header limits; atomic per-room/global byte reservation до write; streaming counter; room upload mutex; cleanup in finally; disk-full tests.

### P1-07. SQLite transaction mutex не изолирует обычные writes

**Доказательство.** `transactionTail` сериализует только `enqueueTransaction()`. Обычные `db.run()` используют ту же connection и могут быть submitted между чужими `BEGIN`/`COMMIT`. Это касается account/catalog transactions и параллельных chat/profile/room writes.

**Impact.** Обычная операция может вернуть success внутри чужой transaction, а затем быть откатана чужим `ROLLBACK`; persistence расходится с уже показанным результатом.

**Исправление.** Общий scheduler для всех statements либо отдельная connection на transaction; repository API, запрещающий raw writes в обход очереди; interleaving test с forced rollback.

### P1-08. Android secret storage имеет plaintext fallback

**Доказательство.** `AuthService._readAndMigrateSecret/_writeSecret` при `PlatformException` используют обычный `SharedPreferences` (`lib/core/utils/auth_service.dart`, 55–82).

**Что может попасть.** Bearer token, user ID и recovery key.

**Impact.** Root/backup/debug extraction threat model хуже заявленного README. Runtime не проверяет, что fallback допустим только test/unsupported platform.

**Исправление.** Android release/profile — fail closed с понятным recovery UI; plaintext adapter только dependency-injected в tests; migration удаляет legacy values после подтверждённой secure write; telemetry без secrets.

### P1-09. Реализованный refresh access token нигде не вызывается

**Доказательство.** `AuthService.tryRefresh()` существует (`auth_service.dart`, 381–397), но вызовов по проекту нет. `resumeSession()` делает только `GET /profile`.

**Impact.** Через 30 дней token истекает; последние 7 дней refresh window не используются. UI может оставаться визуально authenticated до последующего restart/ошибки, а единого 401 logout/retry нет.

**Исправление.** Single-flight refresh при startup/resume и перед окном expiry; один retry на 401 для idempotent request; atomic secure token replace; logout state transition при окончательном 401.

### P1-10. Локальные данные смешиваются между аккаунтами

**Доказательство.** Library snapshot/likes/history/playlists используют глобальные SharedPreferences keys (`library_controller.dart`, 35–48, 671–749). Logout очищает session, но не библиотеку. `registrationDate`, username/nickname также имеют глобальные/local значения.

**Impact.** Второй пользователь устройства видит библиотеку, likes, history и playlists первого. Дата регистрации может относиться к предыдущему аккаунту. Account delete не очищает все локальные caches/artwork.

**Исправление.** Namespace `account/<userId>/...`; anonymous/device library отделить явно; migration текущих keys после определения owner; logout policy и delete-account wipe; тест A→logout→B.

### P1-11. Быстрые тапы создают конкурирующие playback/upload операции

**Доказательство.** `LibraryScreen` запускает длительные `playRememberedTrack`/upload/prepare room playback без общего operation generation и без disable (`library_screen.dart`, 679–873).

**Impact.** Медленный первый selection может перезаписать более новый; два uploads/ingests уходят одновременно, UI открывает неверный трек.

**Исправление.** Latest-operation generation/cancellation для полного select→resolve→upload→play flow; per-action in-flight state; stale result никогда не мутирует state.

### P1-12. Новый primary room control лидера может поставить на паузу только себя

**Доказательство.** В `_onPrimaryControl()` full player leader pause вызывает локальный suppression/pause path, а канонический `RoomController.togglePlayback()` из этого UI не вызывается (`full_player_screen.dart`, 1001–1036).

**Impact.** Лидер видит pause, остальные продолжают играть; продуктовая семантика и server state расходятся.

**Исправление.** Leader primary control всегда отправляет server command; локальная пауза только как optimistic presentation с rollback/ack. Widget test и two-client integration test.

### P1-13. Clean CI не готов подписать production release

**Доказательство.** Gradle release config всегда назначен и читает nullable `android/key.properties`. Codemagic не создаёт файл/keystore из secrets, собирает APK, не AAB.

**Impact.** Чистый runner вероятно падает на signing или выпускает не тот артефакт; отсутствует воспроизводимый публикационный канал.

**Исправление.** Codemagic encrypted keystore integration, fail-fast validation alias/password, AAB, Play signing, checksum/SBOM/provenance, разделение unsigned smoke build и signed release.

### P1-14. Reconnect прекращается после временной ошибки WS ticket

**Доказательство.** `_connectWs()` при `ticket == null` просто возвращается (`room_controller.dart`, около 285). Reconnect callback считает завершившийся Future успехом, сбрасывает attempts и не ставит новую попытку (около 406).

**Impact.** После одного временного auth/network failure пользователь остаётся в UI комнаты, но connection не восстанавливается до ручного выхода/повторного входа.

**Исправление.** `_connectWs()` возвращает явный result или бросает typed error; reconnect считается успешным только после `joinAccepted`; backoff продолжается до leave/fatal rejection.

### P1-15. Recovery key на клиенте глобален и может быть уничтожен входом в другой аккаунт

**Доказательство.** Login отправляет текущий локальный ownership key независимо от введённого username (`auth_service.dart`, около 250). Если server сообщает, что key не принят для другого account, клиент удаляет локальный key (около 271).

**Impact.** Переключение A → B уничтожает сохранённый recovery credential A. Это локальная потеря единственного recovery path.

**Исправление.** Хранить recovery keys per normalized username/userId в secure storage, никогда не прикреплять ключ другого account, удалять только по явной account-scoped операции.

### P1-16. Идентификатор local track нестабилен после редактирования тегов

**Доказательство.** Stable ID строится из path, size и modification time (`library_controller.dart`, около 277). Изменение metadata меняет size/mtime, создавая другой ID.

**Impact.** При rescan старый track исчезает вместе с like/history association, а playlists сохраняют dangling ID.

**Исправление.** Android MediaStore ID либо canonical path + content identity с migration/alias table; playlist references обновлять транзакционно.

### P1-17. Catalog hydration удаляет локально избранные remote tracks

**Доказательство.** `hydrateCatalogTracks()` удаляет remote non-downloaded item, если его нет в server library response, не учитывая `isLiked` (`library_controller.dart`, около 131).

**Impact.** Найденный/добавленный offline и отмеченный любимым track исчезает при следующей online hydration.

**Исправление.** Разделить server membership и local favorite state; merge по source ID; удалять только после явного tombstone/политики, а не отсутствия в одном response.

### P1-18. Повреждённый primary snapshot не переключается на backup

**Доказательство.** Loader выбирает строку `primary ?? backup`, затем decode выполняется один раз. Если primary существует, но JSON повреждён, catch оставляет пустую library и валидный backup не пробуется (`library_controller.dart`, около 671).

**Impact.** Одиночная незавершённая/повреждённая запись превращает защитную backup copy в бесполезную и визуально теряет библиотеку/likes/playlists.

**Исправление.** Validate/decode primary; при любой schema/decode ошибке отдельно пробовать backup; checksum/schema version; восстанавливать primary только после успешной валидации backup.

### P1-19. Ошибка audio restore оставляет RoomController в полувышедшем состоянии

**Доказательство.** `leaveRoom()` сначала закрывает WS, затем await `AudioPlayerService.leaveRoomMode`, а state cleanup выполняется после этого (`room_controller.dart`, около 968).

**Impact.** Exception audio restore оставляет `activeRoomId` и `_isLeavingRoom=true`, хотя socket уже закрыт; reconnect и повторный leave ломаются.

**Исправление.** Controller cleanup в `finally`; audio restore best-effort с отдельной ошибкой; idempotent leave state machine и тест forced player exception.

### P1-20. Room source load гоняется с leave/local source restore

**Доказательство.** `_ensureTrackLoaded()` напрямую вызывает `setAudioSource`, обходя latest-operation queue local player (`room_controller.dart`, около 804). Во время leave старый async room load может завершиться после восстановления local source.

**Impact.** После выхода начинает играть/отображаться room track либо player state расходится с mode.

**Исправление.** Все source mutations через единый mode-aware generation coordinator; room generation invalidated до leave restore; stale completion не трогает player.

### P1-21. Full-player leader seek фактически отключён

**Доказательство.** Актуальный reference layout устанавливает `canSeek = !widget.isRoomMode` (`full_player_screen.dart`, около 1311). Рабочая leader-seek ветвь осталась в перекрытом base layout.

**Impact.** Лидер не может выполнить обещанный seek из основного player UI, несмотря на наличие server/controller command.

**Исправление.** Один player implementation; `canSeek = !roomMode || isLeader`; server-authoritative seek и listener local-sync semantics покрыть widget/two-client test.

### P1-22. Platform update gate может быть невыходимым на iOS

**Доказательство.** Mandatory-update CTA использует custom external-links MethodChannel, реализованный Android host; iOS AppDelegate реализует только secure storage.

**Impact.** Если server требует update от iOS build, пользователь видит blocking screen, но не может открыть update URL.

**Исправление.** До заявления iOS support реализовать и протестировать channel/универсальный URL launcher; сейчас platform matrix должна оставаться Android-first/unsupported iOS.

## 12. P2 — важные технические и эксплуатационные риски

### P2-01. Команды сериализованы per-socket, но не per-room — исправлено

Добавлена `roomOperationChains`: join, все room-bound сообщения, управление,
чат, передача лидерства, account cleanup и disconnect выполняются одной
последовательной очередью комнаты. Shutdown дожидается room chains. Regression
test задерживает первый SQLite write, отправляет `play`/`pause` с двух sockets
одного leader и доказывает порядок broadcast/version и финальное
`is_playing = 0`. Monotonic state/track/playback versions сохранены.

### P2-02. RTT использует wall-clock клиента и хранится per-user — исправлено

Server сам инициирует probe с уникальным `probeId`, измеряет round trip через
`performance.now()` и хранит estimator в состоянии конкретного WebSocket.
Flutter только возвращает `probeId`; клиентский timestamp больше не может
перезаписать RTT. Heartbeat timeout также переведён на monotonic clock, а после
join probe запускается немедленно. Покрыто unit и multi-socket integration tests.

### P2-03. Room media TTL можно продлевать бесконечно — исправлено

При выдаче token фиксируется неизменяемый `expiresAt`; GET больше не обновляет
возраст. Истёкший token отклоняется и удаляется даже для активного room media,
managed URL validation также считает его недействительным. TTL настраивается
валидируемым `MEDIA_TOKEN_TTL_MS`, ответ имеет `Cache-Control: private, no-store`.
Regression test обращается к URL до и после абсолютной 12-часовой границы.

### P2-04. Recovery key — бессрочный root credential — исправлено

Успешный recovery генерирует server-side новый 256-битный key, возвращает его
один раз и одним guarded UPDATE заменяет bcrypt ownership hash. Старый key сразу
отклоняется; два конкурентных recovery с одним key дают ровно один успех.
Flutter сохраняет только новый key в account-scoped secure storage и до перехода
в приложение показывает обязательный экран сохранения. Профиль поддерживает
ручную ротацию после проверки текущего пароля через `PUT /auth/recovery-key`.

### P2-05. Password/recovery credential updates не атомарны — исправлено

Recovery обновляет `password_hash`, `ownership_hash`, `token_secret` и
`last_login_at` одним SQL statement с guard по прежнему ownership hash. Password
change одним statement обновляет password hash, token secret и timestamp с
guards по прежним password hash/token secret. Конкурентный stale request не
восстанавливает отозванные credentials. Integration tests считают `UPDATE users`,
проверяют поля, отзыв старых токенов и replay/concurrency.

### P2-06. Room upload validation — только magic prefix — исправлено

После дешёвой MIME/extension/magic-проверки сервер запускает FFprobe без shell,
с 5 MiB probe budget, 5-second analyze budget, 15-second process timeout,
64 KiB output cap и максимум двумя параллельными процессами. Проверяются
container, codec, ровно одна audio stream, отсутствие обычного video/data stream
(embedded artwork разрешён), положительная длительность и default cap 6 часов.
Missing/failed probe работает fail closed, rejected/timeout files удаляются.
Unit tests проверяют payload policy, integration test использует настоящий WAV
и доказывает, что magic-only `RIFF/WAVE` больше не проходит. OS-level sandbox,
corpus fuzzing и parser patch policy остаются production hardening, а не прежней
magic-only дырой.

### P2-07. Catalog queue/storage не имеют user quotas — исправлено

`claimCatalogTrack()` выполняется в `BEGIN IMMEDIATE` и одной транзакцией
проверяет/добавляет membership и при необходимости ingestion job. Defaults:
1000 треков и 5 GiB logical bytes на account, 10 active jobs на account и 100
active jobs глобально. Stored shared asset учитывается логически у каждого
владельца, а remote/queued track резервируется по duration либо max output.
Concurrent claims regression доказывает, что лимит нельзя обойти гонкой.
Добавлен authenticated `DELETE /catalog/tracks/:id`; metadata/job удаляются
после последней user-ссылки, content-addressed файл — только без других catalog
references. Startup pruning и filesystem reconciliation удаляют сироты.

### P2-08. Catalog quota проверяется после download — исправлено

До запроса playback URL/запуска FFmpeg worker резервирует `CATALOG_MAX_FILE_BYTES`
плюс 8 MiB artwork, одновременно проверяя global catalog quota и `statfs`
free-space с default safety reserve 512 MiB. `-fs` ограничивает output тем же
upper bound; worker последовательный, а active in-process reservation учитывается
новыми API claims. После download фактический размер повторно проверяется до
publish. Тест доказывает, что при недостаточной квоте provider/downloader вообще
не вызываются, reservation всегда освобождается в `finally`.

### P2-09. Media egress не ограничен — исправлено

Room и catalog media routes проходят общий admission до отправки файла: действуют
global/per-client concurrency slots и per-client, room-token/catalog-track и
global byte budgets на настраиваемое окно. Полная выдача и один корректный Range
резервируют ожидаемый объём заранее; invalid и multi-range запросы получают 416.
Разрыв соединения освобождает concurrency slot, но зарезервированные bytes остаются
учтёнными против churn. Catalog budget привязан к стабильному track ID, поэтому
обновление подписи URL не обнуляет лимит. Это origin-side safety boundary;
production edge/CDN всё равно должен обеспечивать bandwidth shaping и DDoS-защиту.

### P2-10. Account deletion оставляет часть attribution/PII — исправлено

Schema v3 делает `catalog_ingestion_jobs.requested_by` nullable foreign key с
`ON DELETE SET NULL`; upgrade сохраняет валидного requester и анонимизирует orphan.
`deleteUserAccount()` внутри одной `BEGIN IMMEDIATE`-транзакции удаляет authored
chat целиком (`user_id`, username, nickname и text), room participation/owned rooms,
личные catalog memberships и уникальные catalog metadata/jobs. Shared catalog asset
остаётся другим владельцам, но больше не связан с удалённым requester. Возвращённые
unreferenced filenames удаляются storage layer; worker cancellation и проверка
результата publish закрывают гонку с уже запущенным ingest. Runtime удаляет cached
username/nickname, tickets и sockets, Flutter — account-scoped local namespace.
Regression tests проверяют v0→v3 migration, все затронутые таблицы,
`foreign_key_check`, idempotent delete, shared/unique GC и publish/delete race.
Operational logs и внешние backup не могут быть переписаны live-транзакцией и
остаются предметом обязательной production retention/erasure policy.

### P2-11. Catalog errors могут утечь в DB/API/log — исправлено

Добавлен единый allowlisted catalog error contract: HTTP возвращает стабильные
`code/error`, ingestion — `errorCode/error`; неизвестные 5xx становятся
`catalog_ingestion_failed` без raw message. Schema v4 хранит публичные
`last_error_code/last_error` отдельно от private `last_error_diagnostic`, которое
не сериализуется API. Диагностика ограничена 1000 символами и очищает control chars,
HTTP(S) URL целиком, Windows/Unix local paths, Bearer/Basic credentials и известные
secret/query fields. Worker и catalog HTTP logger используют только эту redacted
форму. Migration v4 намеренно заменяет потенциально чувствительные pre-v4
`last_error` стабильным generic message и не переносит raw diagnostic. Tests
проверяют public HTTP/job payload, DB boundary, legacy scrub и отсутствие signed
query/token/path в сохранённой диагностике.

### P2-12. Reverse-proxy topology легко настроить неправильно — исправлено

Зафиксирована одна поддерживаемая production-топология: ровно один reverse proxy.
Production default `HOST=127.0.0.1`; startup отклоняет wildcard/public bind,
`TRUST_PROXY_HOPS != 1`, invalid hops и edge secret короче 32 bytes. HTTP middleware
и WS upgrade используют одну timing-safe edge admission: требуют injected secret,
ровно один валидный `X-Forwarded-For`, `X-Forwarded-Proto: https` и отсутствие
неоднозначных `Forwarded`/`X-Real-IP`. Поэтому proxy обязан overwrite-ить, а не
append-ить входящий XFF; appended spoof получает 404 до limiter/API. Express
`req.ip` подтверждён integration test как реальный single-XFF client IP, а не IP
proxy. Добавлен `server/deploy/nginx-resonanse.conf.example` с overwrite headers,
WS upgrade, buffering, body/time/concurrency/request limits. Реальный TLS/WAF/CDN
smoke/load и DDoS policy остаются operations gate, но прежняя неоднозначность
origin topology закрыта fail-closed кодом и regression tests.

### P2-13. Host-derived media origin опасен в dev/LAN — исправлено

Общий `media_origin.js` валидирует public base как абсолютный pure HTTP(S) origin:
без credentials, path, query и fragment; production дополнительно требует HTTPS.
Room и catalog URL/signature resolution больше нигде не читают `Host`. При заданном
public base используется его canonical `URL.origin`; в dev/LAN authority выводится
из фактических `req.socket.localAddress/localPort`, включая IPv4-mapped и IPv6
форматирование. Поэтому подмена Host не меняет выданный URL и не может записать в
room attacker authority, а path-prefix configuration fail-fast отклоняется вместо
тихой потери prefix. Unit/service/upload regressions подтверждают Host poisoning,
pure-origin validation и сохранение LAN flow.

### P2-14. DB ошибки в room path обрабатываются fail-open — исправлено

`activeRoomForUser()` больше не превращает SQLite exception в «комнаты нет»:
create возвращает 500 до `createRoom`, join — `joinRejected/server_error` до runtime
mutation. Исходная формулировка про принятый join после `addParticipant` уже не
соответствовала промежуточному коду: participant insert был транзакционным и
join отклонялся; теперь это отдельно зафиксировано fault-injection regression.

Explicit leadership и play/pause/seek/track вычисляют следующее состояние без
мутации, сначала вызывают guarded `UPDATE ... WHERE is_active = 1`, и только
после успеха меняют версии/память и делают broadcast. Chat insert+retention стали
одной транзакцией; незафиксированное сообщение не рассылается. Выход последнего
socket лидера одной `BEGIN IMMEDIATE` транзакцией удаляет membership и назначает
оставшегося участника с минимальным `joined_at`, с deterministic `id` tie-break.
Тем самым owner/текущий лидер не меняется при ошибке и прежний longest-present
инвариант сохранён.

Для disconnect/deactivate ошибка после физического закрытия socket не имеет
безопасного пользовательского rollback. Поэтому runtime комнаты закрывается с
`persistence_error`, tokens отзываются, а room ID попадает в process-local
quarantine: повторный join получает `server_error`. После рестарта общий startup
reconciliation деактивирует все оставшиеся active rooms. Это сознательный
availability trade-off: при неопределённом lifecycle-write сервер прекращает
authorization/control, а не продолжает split-brain. Семь новых regressions
принудительно ломают active-room lookup, participant insert/remove, room-state,
chat, succession и deactivate writes.

### P2-15. Auth abuse controls недостаточны для public signup — исправлено

Production больше не поддерживает публичную саморегистрацию: default
`RESONANSE_SIGNUP_MODE=disabled`, а явный `public` завершает startup ошибкой.
Поддерживаемый production onboarding — `invite`: 24–256-символьные bootstrap
codes HMAC-хешируются отдельным 32+ byte `RESONANSE_AUTH_ABUSE_SECRET`, в SQLite
plaintext не попадает, код имеет TTL и погашается одной `BEGIN IMMEDIATE`
транзакцией с user INSERT. Username conflict откатывает погашение, параллельное
использование принимает ровно одного account, missing/unknown/used invite
отклоняется до bcrypt. Flutter signup получил необязательное поле invite code.

Signup/login/recovery до дорогой криптографии атомарно потребляют persistent
SQLite buckets по HMAC(username) и HMAC(client IP); raw identity/IP не хранится.
Лимиты переживают рестарт и синхронизируются общей SQLite, `Retry-After` и stable
`auth_rate_limited` возвращаются при блокировке, успешный login/recovery очищает
identity bucket. Process-local Express limiter сохранён как быстрый первый слой;
live edge/WAF/DDoS shaping всё ещё operations gate, но больше не единственный
контроль. Account password policy отделена от room password: 8–128 символов,
NFKC-normalized common-password denylist и прежний SHA-256 prehash+bcrypt.
Два signup bcrypt выполняются последовательно, не занимая два libuv worker одновременно.

Полная email/CAPTCHA self-service registration сознательно не заявлена как
поддерживаемая production-функция. Если она понадобится, это новый продуктовый
trust flow с внешним proof provider, а не снятие текущего fail-closed gate.

### P2-16. SQLite production profile отсутствовал — исправлено

Добавлен проверяемый профиль каждого соединения: WAL, `foreign_keys=ON`,
configurable busy timeout/auto-checkpoint/journal cap; production требует
`synchronous=FULL` или `EXTRA`, dev/test использует `NORMAL`. Server выполняет
periodic `PASSIVE` и shutdown `TRUNCATE` checkpoint. Эксклюзивный JSON lock
захватывается до migrations/startup mutations; live/unknown owner отклоняется,
stale PID атомарно заменяется. На POSIX production directory/files harden-ятся до
`0700`/`0600`, Windows ACL явно оставлен operator boundary.

`sqlite-admin` создаёт online DB-only snapshot через SQLite Backup API либо
offline DB+media bundle под тем же lock. Manifest содержит size/SHA-256/schema и
per-media-file inventory; verify запускает `integrity_check`,
`foreign_key_check`, schema/hash и media reconciliation. Restore требует
manifest + `--force`, отказывается при live process, staging проверяется до
установки, а старые DB/WAL/SHM сохраняются/возвращаются при ошибке. Тесты
покрывают настоящий второй child process, stale lock, PRAGMA profile, writes во
время online backup, повреждение/hash mismatch, media bundle и restore старой
базы. Operator runbook — `server/BACKUP_RESTORE.md`.

### P2-17. Startup мог зависнуть до `runApp` — исправлено

`runApp` теперь вызывается сразу с observable bootstrap state machine. System UI
и device performance profile являются optional/degraded steps; background audio,
audio engine и local secure session — critical. У optional/critical этапов есть
5/20-секундные timeout, безопасный diagnostic screen без raw exception/secret,
стабильный stage code и retry. Timeout сохраняет исходный native Future: retry
ждёт его, а не запускает второй plugin init параллельно. Завершённые шаги не
повторяются. `AudioPlayerService.initialize()` сериализован, очищает player и
subscriptions после частичного failure и допускает повторную инициализацию.
Четыре новых теста покрывают degraded optional failure, critical retry без
повторного background init, hung Future без duplication и widget recovery UI.

### P2-18. RoomController создавал слишком частые rebuilds — исправлено

Position/duration вынесены из широкого `ChangeNotifier` в отдельный
`ValueListenable<RoomPlaybackProgress>`. Full-player selector больше не содержит
mutable room lists/duration; сообщения, участники и playlist получили отдельные
revision-счётчики, а текущий playlist является immutable snapshot. Widget-тест
доказывает, что пять position ticks и duration update не вызывают ни одного
широкого rebuild `RoomController`.

### P2-19. Local scan был последовательным и часто уведомлял UI — исправлено

Кандидаты дедуплицируются и обрабатываются bounded worker pool с лимитом четыре;
отмена перестаёт планировать новую работу, дожидается уже начатых операций и не
публикует частичный snapshot. Размер и `mtime` файла сохраняются как fingerprint:
неизменённый трек переиспользует метаданные, а изменение одного файла перечитывает
только его. Ошибка metadata не сохраняет fingerprint и повторяется при следующем
сканировании; наличие artwork проверяется до reuse. Progress notifications
ограничены по времени и количеству. Тесты покрывают порядок/лимит параллелизма,
отмену, первый/повторный/точечно изменённый filesystem scan, JSON round-trip и
ограниченное число UI notifications на 120 файлах.

### P2-20. Artwork/cache storage рос без quota — исправлено

Добавлен единый `ArtworkCacheManager`, ограниченный только app-owned room и
catalog artwork: 16 МиБ room, 64 МиБ catalog и 72 МиБ суммарно. Запись атомарна
через temporary+rename; текущая обложка защищена от eviction, повторный catalog
hit переиспользуется и обновляет LRU `mtime`. Reconciliation при bootstrap и
после записи удаляет stale room/catalog entries через 7/30 дней, partial/empty
files и самые старые записи сверх per-kind/общей квоты. Account deletion очищает
оба volatile cache, не затрагивая пользовательскую музыку и account-scoped
local-library artwork. Ошибка startup maintenance optional/degraded и не блокирует
приложение. Пять deterministic filesystem tests покрывают reuse/touch,
LRU/quota, TTL/partials/pin, общую квоту и границу account wipe.

### P2-21. Accessibility и large-text coverage были недостаточны — исправлено

Primary/onPrimary contrast поднят с ~3,21:1 до AA ≥4,5:1 для обычного текста.
Глобальные `IconButton`, `TextButton` и `OutlinedButton` получили padded 48×48
Android tap targets; прежняя 36×36 стрелка раздела увеличена и подписана.
Search category bar вырос до 48 px, категории, поиск и contextual top action
получили явные semantics labels. Text scale 3× обнаружил и затем закрепил
regression-тестами реальные overflow: fixed-height header и duration row full
player, заголовок/identity/action rows профиля. Ключевые onboarding/profile/full
player/navigation сценарии проходят на экране 320×568 при 3×, а отдельные тесты
проверяют AA-контраст и минимальную область нажатия. Полный TalkBack/device review
всё ещё входит в real-device release matrix, но подтверждённые code-level дефекты
этого пункта закрыты.

### P2-22. Не была определена языковая политика — исправлено продуктовым решением

Текущий Android-релиз явно объявлен русскоязычным. `flutter_localizations`
подключён, Material/Cupertino widgets закреплены за `Locale('ru')`, а server
machine codes отделены от отображаемых русских сообщений. Это не обещание
перевода: дополнительные языки остаются feature request и потребуют ARB/locales,
но прежняя неоднозначность внешнего product claim закрыта.

### P2-23. Диагностический отчёт создавал privacy-риск — исправлено

Обычное копирование отчёта в clipboard удалено. Перед отправкой показывается
scrollable preview и явное предупреждение о технических данных; только после
подтверждения Android-native `ACTION_SEND` открывает системный chooser. Export
повторно применяет redaction даже к legacy-записям, ограничен 96 КиБ, а platform
channel отклоняет пустой/свыше 128 КиБ payload. Dart service и widget tests
доказывают отсутствие platform-вызова до подтверждения и отсутствие известных
token/path данных в preview/share payload; Kotlin channel подтверждён debug APK.

### P2-24. Plain-text logs содержали стабильные identifiers — исправлено

`structured_logger.js` пишет JSONL с level/event/timestamp, server-generated
request ID и connection ID. User/room/leader/catalog/file/track values, bearer,
ticket/signature query и private paths редактируются до stdout; chat/body/secrets
не логируются. `LOGGING.md` фиксирует доступ, rotation и 14/30-дневную retention
policy. Tests проверяют correlation и отсутствие исходных identifiers/secrets.

### P2-25. Не было formal contract schemas — исправлено

Добавлены OpenAPI 3.1 HTTP contract и JSON Schema WebSocket protocol v1,
machine error-code policy и compatibility rules. Contract tests парсят схемы и
сверяют route/event inventory. Изменение обязательного поля/auth/семантики теперь
явно требует protocol v2 и одновременного обновления server/client/tests.

### P2-26. Не было production observability/deployment package — исправлено

`/health/live` и `/health/ready` отделены от product `/status`; закрытый
`/admin/metrics` отдаёт Prometheus counters. Добавлены request IDs, JSON logs,
Nginx single-proxy example, systemd unit, env template, production smoke,
deployment/rollback/alerts/capacity runbook. Реальный live load/restore —
operator evidence gate, но отсутствие code/config baseline закрыто.

### P2-27. Privacy/product governance — техническая часть реализована, риск принят владельцем

Schema v6 хранит versioned consent, blocks, bounded abuse reports и suspension.
Signup production fail-closed до `RESONANSE_GOVERNANCE_PUBLISHED=true`; Android
требует checkbox и открывает privacy/terms. Реализованы bounded account export,
полное erasure с moderation redaction, block/unblock с server-side history/live
filtering, report user/room/message, закрытый operator moderation API, retention
cleanup и socket/ticket revocation при suspension. Добавлены draft policy/terms,
data-rights/moderation/takedown runbooks и fail-closed release gate.

Формальный пункт остаётся **не APPROVED**, пока владелец не заполнит и не подпишет
`docs/release/GOVERNANCE_APPROVAL.json`, не опубликует документы по HTTPS, не
назначит moderation owner и не подтвердит применимое право/retention. Код не
может выдать это внешнее разрешение сам себе. Для неофициального Telegram APK
владелец явно принял остаточный риск в `OWNER_RISK_ACCEPTANCE.json`.

### P2-28. SoundCloud/FFmpeg/content legal review — риск снижен и принят владельцем

`ffmpeg-static` и `ffprobe-static` удалены из dependencies: сервер использует
проверенные оператором внешние binaries из `PATH`/`FFMPEG_PATH`/`FFPROBE_PATH`.
Production master switch `RESONANSE_CATALOG_ENABLED` по умолчанию false: worker
не стартует, catalog API возвращает `catalog_disabled`, media route закрыт;
public-web provider включён по умолчанию только в development; test/production
остаются default false. Добавлены third-party notices, 557-row
license inventory и отдельный `CONTENT_LEGAL_APPROVAL.json`/release gate.
Дополнительно внедрён default-off external yt-dlp fallback: только metadata-only
SoundCloud permalink resolve, фиксированные CLI arguments, bounded stdout/timeout,
совпадение numeric track ID и повторная CDN allowlist-проверка. Он не обходит
preview-only и не заменяет FFmpeg/FFprobe/quota/staging границы.

Пункт остаётся **не APPROVED**, пока не решены scope официального SoundCloud API,
допустимость public-web/download/storage/transcode, takedown/content rights и
лицензии/configure flags конкретной внешней FFmpeg build. MP3 320 kbps не
улучшает качество источника. Владелец явно разрешил включить эти возможности в
release env на собственный риск; это не юридическое заключение.

### P2-29. Chat draft терялся при disconnected send — исправлено

`RoomController.sendMessage()` теперь возвращает результат и отклоняет пустой,
слишком длинный, disconnected или не привязанный к комнате/user payload. Поле
очищается только после успешной передачи в активный WebSocket; при отсутствии
соединения текст остаётся видимым, а snackbar прямо сообщает, что черновик
сохранён. Unit и widget regression tests закрепляют оба уровня поведения.

### P2-30. Клиентская история chat не была ограничена — исправлено

Клиентское состояние теперь, как и сервер, жёстко ограничено последними 100
сообщениями. History и live-события объединяются хронологически, одинаковый
history/live tuple устраняется, более новый live-tail переживает reconnect, а
старые элементы вытесняются. Полный список уже строился лениво через
`ListView.builder`, компактный экран рендерит только последние 12. Два новых
regression tests проверяют cap, deduplication, порядок и reconnect overlap.

### P2-31. Upload UI допускал disconnected workflow — исправлено

Полный плеер блокирует upload action без active connection/leadership ещё до
picker. `RoomTrackUploadService` повторяет этот guard перед чтением/HTTP send и
token retry, а library flow проверяет его до подготовки трека. Если соединение
оборвалось уже после успешного HTTP upload, URL и метаданные сохраняются в
`RoomController.pendingRoomTrack`: после reconnect лидер публикует их без
повторной загрузки файла. Guards применены к обоим upload entry points; три
regression tests покрывают early rejection, pending retry и disabled UI.

### P2-32. Picker temp cache не чистился после process death — исправлено

Native picker уже писал только в app-owned `cache/audio_picker`; теперь Flutter
startup удаляет оттуда все orphan entries до доступного пользователю flow. Перед
каждым новым Android picker выполняется дополнительная reconciliation: пустые и
старше 24 часов файлы удаляются, свежие ограничены 100 МиБ с oldest-first
eviction. Ошибка maintenance optional/degraded и не блокирует запуск. Три
filesystem tests доказывают containment, TTL/empty cleanup и quota order; ещё
один bootstrap test покрывает отказ очистки.

### P2-33. SharedPreferences snapshot не масштабировался — исправлено

Android default `SqliteLibraryStore` хранит account-scoped tracks, playlists и
memberships с индексами/FK/cascade; memory store остаётся только для tests и
unsupported platforms. Scan/hydration/migration заменяют account snapshot одной
транзакцией, а like/play выполняют incremental row upsert. Primary/backup legacy
JSON импортируется безопасно: ключи удаляются только после commit, empty marker
не позволяет повторно воскресить stale snapshot. Account deletion дожидается
queued writes и удаляет namespace. SQLite FFI tests проверяют round-trip, schema,
cascade, account isolation, backup recovery и отсутствие full replacement.

### P2-34. Filesystem scan имел неограниченный просмотр directories — исправлено

Помимо отдельного cap в 5000 найденных audio files, обход теперь ограничен 25 000
filesystem entries и 30 секундами. При достижении entry/time budget незавершённый
результат не заменяет предыдущий полный snapshot, а UI получает точную причину
остановки. Диагностика содержит фактические counters и все применённые пределы;
два детерминированных теста проверяют entry и time budget.

### P2-35. Permission UX не различал permanently denied — исправлено

Результат Android audio permission теперь отдельно хранит `permanentlyDenied`.
Медиатека показывает понятное объяснение, CTA `Открыть настройки` и повторную
проверку после возврата. Контроллер не предлагает settings path при обычном
отказе и сообщает, если системные настройки открыть не удалось. Unit/widget
regressions проверяют различение состояний и settings callback. Заодно устранён
27 px overflow длинного заголовка секции на Android-экране шириной 320 px.

### P2-36. Scan охватывал privacy-sensitive folders — исправлено

Android default scope ограничен `Music`, `Download` и `Downloads`; DCIM, Alarms,
Notifications и Ringtones больше не обходятся. Пользовательский picker не
подменяется скрытым broad scan. Regression test фиксирует allowlist/exclusions.

### P2-37. Cross-platform basename parsing было неверным — исправлено

Общий helper принимает и `/`, и `\\` независимо от host OS, после чего удаляет
extension. Тесты закрепляют Android и Windows-style paths; это также защищает
metadata fallback, хотя desktop пока не является поддерживаемой целью.

### P2-38. `userId` дублировался plaintext — исправлено

`AuthService`/secure storage теперь единственный source of truth для identity.
Load/logout/account cleanup удаляют legacy SharedPreferences `userId`, новые
writes его не создают. Username/nickname остаются классифицированными как
несекретные display cache. State test проверяет migration/removal.

### P2-39. Recovery key попадал в обычный clipboard — исправлено

Android MethodChannel ставит sensitive clip flag и планирует clear через 60
секунд, причём удаляет значение только если пользователь не скопировал что-то
новее. UI предупреждает о credential, а service валидирует формат и fail-closed
обрабатывает missing platform. Unit tests проверяют lifetime/boundary.

### P2-40. Access token передавался в WS handshake — исправлено

Handshake теперь использует только client/protocol headers и одноразовый ticket
в query; `Authorization` исключён через `webSocketHandshakeHeaders()`. Server
по-прежнему связывает ticket с user identity и погашает его один раз. State test
явно проверяет отсутствие Bearer header.

### P2-41. Bearer media URL был Android MediaItem ID — исправлено

Room MediaItem получает opaque local ID `resonanse-room-track-<revision>`;
подписанный URL живёт только во внутреннем audio source. Regression test
проверяет, что media notification/session ID не содержит scheme/token/query.

### P2-42. `/status` опрашивался в background — исправлено

`BackendStatusService` наблюдает app lifecycle: timer останавливается в paused/
detached и выполняет immediate check после resume. Ошибки используют capped
exponential backoff, стабильное соединение — более редкий интервал; outage не
возвращается к misleading initial UI. Fake-clock tests покрывают pause/resume и
последовательность retry.

### P2-43. Dev LAN discovery мог сканировать VPN `/24` — исправлено

Broad discovery теперь compile-time explicit opt-in, по умолчанию false.
Allowlist принимает private IPv4 только с Wi-Fi/Ethernet-like interfaces,
отбрасывает tun/rmnet/public адреса и повторный failed scan на 2 минуты. Unit
tests проверяют interface/address filters и cooldown.

### P2-44. Direct SoundCloud расширял privacy/ToS поверхность — исправлено технически

Клиент использует всегда включённый direct SoundCloud путь (`directSoundCloudEnabled`
захардкожен `true`); build define `RESONANSE_ENABLE_DIRECT_SOUNDCLOUD` удалён
из кода и документации, документация больше его не упоминает. Сторонний `wsrv.nl`
удалён: artwork остаётся на allowlisted SoundCloud CDN и app cache. Когда
подключён сервер, обложки и remote-аудио дополнительно доступны через
серверные relay-пути (`/catalog/artwork`, подписанные `/catalog/audio/...`),
что устраняет зависимость обложек от прямой доступности CDN. Legal scope
самого каталога остаётся в P2-28.

### P2-45. HTTP response size проверялся после materialization — исправлено

Provider JSON и artwork загружаются через `http.Request`/`StreamedResponse` с
проверкой status/content type/declared length, timeout и фактическим byte cap во
время чтения. Oversized stream прерывается до полной materialization. Tests
проверяют oversized chunked body и неподдерживаемый content type.

### P2-46. Local player ticks массово rebuild-или library — исправлено

Position/duration вынесены в `ValueNotifier<LocalPlaybackProgress>` и больше не
вызывают широкий `LocalPlayerController.notifyListeners()`. Tiles/mini/full
progress слушают узкий listenable, а track/play/loading изменения остаются
широкими. Regression считает broad/progress notifications на серии ticks.

### P2-47. `RoomController.dispose()` не завершал lifecycle — исправлено

Добавлен idempotent async `shutdown()`: он завершает pending join/upload,
отменяет reconnect/timers/subscriptions, закрывает socket, ждёт serialized leave
и гарантированно восстанавливает local audio mode. App owner вызывает shutdown
до dispose; синхронный dispose остаётся финальной страховкой. Tests покрывают
idempotence, pending completers и room audio restore.

### P2-48. Rooms REST errors превращались в пустой список — исправлено

Выделены `RoomsApi`, `RoomsApiException` и типы unauthorized/validation/conflict/
rate-limit/unavailable/malformed/unexpected. Screen хранит отдельные loading,
error+retry и genuine empty states; malformed JSON/401/network больше не выглядят
как «комнат нет». Unit/widget tests проверяют mapping и recovery после retry.

## 13. P3 — поддерживаемость и низкоприоритетный hardening

1. `server/index.js`, `database.js`, full player, room/library screens и controllers слишком велики; разделять после фиксации поведения integration tests.
2. `just_audio_background` остаётся beta dependency.
3. Room name/nickname допускают control/bidi/newline-like characters; возможны UI/log spoofing.
4. Room password использует raw bcrypt и подвержен 72-byte UTF-8 truncation, в отличие от account password.
5. WS ticket expires за 60 секунд, но map cleanup выполняется значительно реже.
6. `activeUsers` очищается только при `/status`, не независимым timer.
7. Числовые env values почти не проверяются на positive/safe ranges.
8. `/status` публично раскрывает versions и usage counters; отделить public health от admin metrics.
9. Sync quota scans используют synchronous `readdirSync/statSync` и блокируют event loop.
10. Catalog search может сделать до 50 последовательных SQLite round trips.
11. Catalog library не имеет pagination.
12. Catalog published file может стать orphan при crash между publish и DB commit; startup чистит только staging.
13. Нет dependency update automation/Renovate/Dependabot.
14. Нет golden/screenshot/performance regression tests.
15. Нет release crash reporting/ANR/performance telemetry с privacy controls.
16. Shuffle/repeat являются заглушками.
17. General settings содержит незавершённую ветвь.
18. VK/Yandex/Spotify import показывает «появится позже».
19. Playlist backend CRUD/sync отсутствует.
20. Downloaded section не имеет законченного source of truth.
21. Debug `debugPrint` calls стоит централизовать и выключить в release.
22. `registrationDate` должна приходить из server `created_at`, не из глобального local key.
23. Нет корневого `LICENSE`.
24. `server/package.json` всё ещё описывает backend как только in-memory room server.

## 14. Security model и trust boundaries

### 14.1 Что является security control

- bearer access token + per-user HMAC secret;
- server-side auth verification;
- one-time WS ticket;
- room leader/owner state, когда он корректно назначен;
- bcrypt hashes;
- TLS requirement в release;
- reverse proxy isolation + edge secret;
- SQL parameterization;
- media host/path/signature validation;
- quotas/rate limits как defense in depth.

### 14.2 Что не является authentication

- `x-resonanse-client: Resonanse` — легко повторить;
- `x-resonanse-protocol: 1` — compatibility marker;
- CORS — browser policy, не защита native clients/curl;
- скрытый API domain в APK — невозможен;
- random room media URL — bearer capability, не user-bound authorization;
- edge secret внутри мобильного клиента — запрещённая архитектура, его должен добавлять proxy.

### 14.3 Recovery key

Recovery key эквивалентен владению аккаунтом. Его потеря лишает recovery, компрометация позволяет повторный захват даже после смены пароля, пока hash не ротирован. UI должен объяснять это до копирования/экспорта; серверу нужны rotation и security event history.

### 14.4 Threat model, который пока не закрыт

- Internet attacker с большим числом WS connections;
- authenticated abusive user, заполняющий media/catalog quotas;
- concurrency двух sockets/requests одного account;
- disk full/SQLite I/O failure/process crash;
- compromised recovery key;
- shared Android device с разными accounts;
- malicious/malformed polyglot media;
- leaked signed/bearer media URL;
- misconfigured reverse proxy/XFF;
- provider response/error с sensitive query data.

## 15. Persistence, retention и cleanup

### 15.1 SQLite

Таблицы: users, rooms, room participants, chat messages, catalog tracks, user
catalog tracks, catalog ingestion jobs, persistent auth buckets, signup invites,
user blocks и abuse reports. Users также хранят policy acceptance и suspension.
Schema управляется `PRAGMA user_version` v6 и последовательными транзакционными
migrations с pre-migration online backup. WAL/profile проверяется при startup и
на transaction connections; один process удерживает DB ownership lock.

### 15.2 Room lifecycle

- runtime room in memory;
- SQLite room record сохраняется;
- cold start деактивирует active rooms;
- inactive rooms удаляются примерно через 7 дней;
- chat ограничен последними 100 сообщениями на комнату;
- multiple sockets сохраняют membership до последнего socket.

### 15.3 Room media

- max 50 MiB/file;
- nominal 20 uploads/room и 2 GiB global;
- upload token 6 часов;
- bearer media token имеет абсолютный TTL 12 часов; GET не продлевает срок;
- token state in memory, поэтому URL перестаёт работать после process restart, даже если файл остался;
- startup удаляет orphaned room uploads; crash/disk-full reconciliation требует
  дальнейшего production soak.

### 15.4 Catalog media

- persistent content-addressed `<sha256>.mp3`;
- 20 GiB global default;
- staging чистится при startup;
- jobs восстанавливаются/requeue;
- global physical quota, per-user track/logical-byte quota и active-job caps;
- reservation выполняется до expensive ingest/download;
- user deletion удаляет membership; последний reference запускает guarded GC,
  shared asset остаётся другим владельцам;
- startup staging cleanup и DB/filesystem reconciliation остаются fail-safe
  boundary, но multi-process catalog не поддержан.

### 15.5 Backup requirement

На уровне кода выполнены:

1. documented online DB-only и offline DB+media consistency boundaries;
2. SQLite Backup API/WAL-aware procedure;
3. DB + room/catalog media bundle (без staging и config secrets);
4. SHA-256/size/schema/integrity/FK/media reconciliation;
5. automated restore drill во временную target DB с сохранением старого набора;
6. fail-closed process lock и POSIX permission profile.

До production deployment остаются operator-owned encrypted off-host copies,
отдельный backup секретов/config, численные retention/RPO/RTO, периодический
restore drill на чистой машине и backup-erasure policy.

Простое копирование live `.db` без режима backup не следует считать доказанно корректным.

## 16. Тесты и coverage

### 16.1 Flutter

242 теста покрывают validators, config, auth/session state, SQLite account-scoped
library/migration, audio operation ordering, palette/UI utilities, onboarding,
responsive UI, player chrome, consent/export/moderation actions, guarded
bootstrap, selective progress, bounded provider HTTP и typed rooms API.
Общий line coverage 59,96% распределён
неравномерно.

Особенно низкое покрытие критических файлов:

| Файл | Line coverage |
|---|---:|
| `lib/core/utils/resonanse_api_client.dart` | 21,85% |
| `lib/features/profile/profile_screen.dart` | 35,81% |
| `lib/core/utils/catalog_service.dart` | 0% |
| `lib/features/rooms/room_track_upload_service.dart` | 11,54% |
| `lib/core/audio/audio_player_service.dart` | 20,94% |
| `lib/features/rooms/room_controller.dart` | 48,46% |
| `lib/core/utils/auth_service.dart` | 50,96% |

Главные пробелы:

- Android MethodChannel + Keystore corruption/missing key/reinstall/backup;
- HTTP 401 refresh/retry/logout через реальный transport и app lifecycle;
- catalog/upload error and cancellation flows;
- lifecycle startup/resume/background;
- full auth→room→upload→play→reconnect integration;
- screen reader/large text/touch guidelines;
- real filesystem/media permissions across Android versions.

### 16.2 Server

178 tests/23 suites покрывают auth, validation, security, sync, schema v6 migrations,
transaction isolation, status, catalog, HTTP/WS, leadership/ordering и upload
admission/probing, media egress admission, account erasure, catalog error boundary
и fail-closed room persistence, persistent throttling, atomic invite redemption,
SQLite profile/process lock/online backup/media bundle/corruption/restore,
contracts, structured logs, governance consent/export, block/report/moderation и
suspension revocation. Coverage: lines 81,14%, branches 65,83%, functions 85,89%,
statements 77,79%.

Критические отсутствующие сценарии:

- rate limits в production mode: в `NODE_ENV=test` Express limiters отключены;
- live Nginx/TLS/WAF/CDN topology, slowloris/load и DDoS policy;
- disk full, slowloris и cross-process upload quota;
- hostile media corpus/fuzz, FFprobe timeout and OS-level sandbox policy;
- production off-host backup/log retention и erasure drill после live account deletion;
- catalog multi-process reservation и crash-during-delete reconciliation;
- real ffmpeg/HLS/redirect/network failures;
- load, soak и fuzz tests.

### 16.3 Не гнаться только за процентом

Следующая цель — не условные 80%, а тесты инвариантов. Один deterministic concurrency test на DB constraint полезнее десятков widget snapshots, не затрагивающих state/security boundary.

## 17. Dependencies, build и CI

### 17.1 Flutter outdated

- `permission_handler`: constraint 12.0.3, доступен 13.0.0;
- vendored `adaptive_platform_ui`: 0.1.104, upstream 0.1.111;
- есть lockfile/transitive updates;
- `just_audio_background` — `0.0.1-beta.17`.

Major upgrades требуют platform/device regression, особенно permissions и audio lifecycle.

### 17.2 npm outdated

- Express 4 → 5;
- Multer 1.4 LTS → 2;
- ESLint 9 → 10;
- globals 16 → 17;
- express-rate-limit patch update.

`npm audit` чист, поэтому обновлять major следует отдельными PR после фиксации behavior tests, а не одновременно с security invariant rewrite.

### 17.3 Codemagic

Плюсы:

- format/analyze/test;
- ESLint/Jest/npm audit;
- Android release APK с обязательными API/WS env, mandatory signing и checksum.

Пробелы:

- существование/ротация внешнего `resonanse_release` keystore не доказаны из repo;
- нет emulator integration stage;
- нет server artifact/deploy;
- нет SBOM/provenance (SHA-256 checksum уже создаётся);
- нет dependency automation;
- нет проверенного Telegram publish/rollback/release-notes процесса.

## 18. UI, UX и accessibility

### Готовое

- современный visual system, shader/palette, shimmer/status UI;
- compact/responsive branches;
- mini/full player и room sections;
- low-RAM mitigation;
- понятные основные auth/room/library flows.

### Нюансы

- слишком крупный full player содержит reference/legacy-like code paths и несколько responsibilities;
- room primary control исправлен и покрыт canonical playback widget-тестом;
- top-right GestureDetector и некоторые icon controls не имеют достаточных Tooltip/Semantics;
- категории/стрелки могут иметь 32–36 px touch targets;
- reduced motion применяется непоследовательно;
- fixed typography и контраст требуют WCAG проверки;
- profile registration row может overflow при large text;
- UI только русский;
- часть buttons/TODO создаёт ожидание функции, которой нет.

## 19. Документация до аудита

Обнаруженные несоответствия:

- старый `AUDIT.md` утверждал 97 Flutter и 65 server tests; исходный повторный
  срез дал 150/87, текущий remediation-срез — 242/178;
- старое Flutter coverage 16,96%; текущий показатель 59,96%;
- старый аудит утверждал, что room race/invariant исправлен; воспроизведение доказало обратное;
- README обещал iOS/Windows/macOS/Linux и iOS CI; фактически Android workflow;
- README упоминал `metadata_god`, Rust и `flutter_rust_bridge`, которых нет;
- room media URL назывался signed, хотя это bearer token;
- API/env reference был неполным;
- security statement про Keystore скрывало plaintext fallback;
- `server/README.md` указывал 76/76 server tests;
- `AGENTS.md` указывал 97/65;
- `docs/SECURE_BACKEND_APP_FLOW.md` ошибался в default `TRUST_PROXY_HOPS=1`; код использует 0;
- username visual doc описывал несуществующий `GET /api/check-username/...`;
- `server/LEADERSHIP.md` не описывал initial leader hijack/races и показывал опасно сокращённый update state example.

Корневые README/AUDIT, `AGENTS.md`, `server/README.md` и
`server/LEADERSHIP.md` синхронизированы с текущим кодом и тестами.

## 20. Рекомендуемый roadmap

### Итерации 0–3 — завершённый remediation

Выполнены deterministic regression tests и исправления для всех 22 P1 и 46 P2.
Закрыты room/auth/SQLite/media concurrency и trust boundaries, guarded Android
bootstrap/lifecycle, SQLite local library, resource-bounded scan/cache/network,
accessibility/privacy UX, structured logs, OpenAPI/WS contracts, production
deployment baseline, typed errors и server/client moderation mechanics. Полный
список — раздел 12; повторять 68 пунктов в roadmap нет смысла.

P2-27/P2-28 остаются approval gaps, но их остаточный риск принят владельцем.
`npm run release:gate` намеренно падает при `PENDING` в строгом режиме и проходит
только с explicit `RESONANSE_RELEASE_RISK_MODE=owner_accepted` и проверенной
owner-risk записью. Отдельно остаются endpoint, operator evidence и real-device
проверки: они не являются возвратом закрытых code-level дефектов.

### Итерация 4 — Android integration and audio quality (1–2 недели)

- instrumentation happy path auth→room→upload→play;
- two physical Android devices;
- Android 8/10/12/13/14/15/16 matrix;
- call/audio focus/Bluetooth/headset/media notification;
- background, Doze, battery restriction, network switch;
- 1–2 hour drift/reconnect soak;
- accessibility and large-text guideline tests;
- APK/ABI size analysis.

### Итерация 5 — production operations evidence (1–2 недели)

Repository baseline для proxy topology, loopback bind, env/secrets, JSON logs,
request ID, metrics, alerts, readiness/liveness, systemd, smoke и rollback уже
есть. На реальном staging/host нужно:

- scheduled encrypted off-host backup/retention и clean-host restore drill;
- live Nginx/TLS/firewall/CDN bandwidth shaping;
- capacity/load/security test с зафиксированным saturation point;
- перенос созданного постоянного ключа в CI, его offline backup,
  checksum/SBOM/provenance и реальный upgrade/rollback drill.

### Итерация 6 — внешние approvals и принятый риск

- заполнить/подписать governance record, опубликовать privacy/terms по HTTPS;
- назначить moderation owner и подтвердить retention/erasure/takedown process;
- принять SoundCloud ToS/content rights/API/download/storage/transcode решение;
- review конкретной внешней FFmpeg build и third-party notices;
- выбрать корневую лицензию проекта.

На 4 августа 2026 года владелец разрешил не ждать эти approvals для
неофициального APK. Это продуктовая risk acceptance, а не закрытие legal gaps.

### Итерация 7 — архитектурный рефакторинг

После фиксации tests/contracts:

- Express routers/services вместо монолитного index;
- Room service + per-room actor/queue;
- repositories/migrations для DB;
- protocol schemas/generated models;
- разделение full player и room/library orchestration;
- immutable scoped state/listenables;
- при необходимости отделить catalog/media service от app/room service.

## 21. С чем можно работать прямо сейчас

### Лучший следующий пакет

**Android device-readiness**:

- два физических устройства и целевая Android OS matrix;
- auth→room→upload→play→leadership transfer→reconnect end-to-end;
- audio focus, Bluetooth/headset/calls, background/Doze/network switch;
- 1–2 hour drift/reconnect soak, TalkBack и слабое устройство/jank;
- profile/release APK, ABI/size и upgrade поверх предыдущей подписи.

### Параллельный эксплуатационный пакет

**Production Operations & Approvals**:

- расписание encrypted off-host backup и production-like restore drill;
- startup filesystem reconciliation и disk-space alerts;
- live log/metrics/alerts pipeline и capacity/load smoke;
- formal governance/content approvals либо сохранение явного owner-risk record;
- reverse proxy/deployment/rollback и Telegram checksum drill.

### Если цель — быстрый продуктовый результат

Для продуктовой ветки параллельно можно выбирать:

- закончить playlists/downloads/shuffle/repeat;
- улучшить SoundCloud ingestion UX/retry/delete;
- accessibility/localization;
- Android real-device quality matrix;
- production deployment/monitoring;
- split catalog service — только после contract/invariant stabilization.

## 22. Критерии production-ready

Проект можно переоценить как production candidate, когда:

- [x] все P1 закрыты regression tests;
- [x] legacy DB upgrade доказан fixture-тестом;
- [x] invalid WS не держит authenticated slots;
- [x] SQLite profile и automated temp backup/restore drill доказаны;
- [ ] scheduled encrypted off-host backup и production-like clean-host restore
  доказаны операционно;
- [ ] concurrent room/upload invariants выдерживают отдельный load/soak, не
  только deterministic integration tests;
- [ ] два Android devices проходят полный flow и soak;
- [x] token refresh/secure storage/account isolation доказаны unit/state tests;
- [x] локальный placeholder APK подписан постоянным ключом, проверен `apksigner`,
  SHA-256 лежит рядом с файлом;
- [ ] тот же ключ импортирован в реальный CI, APK собран с настоящим endpoint,
  Telegram release/upgrade/rollback процесс проверен;
- [x] reverse proxy/systemd/env/metrics/alerts baseline находится в repository;
- [ ] этот baseline проверен на live host с firewall/TLS/secrets;
- [ ] governance approval заполнен, privacy/terms/retention/moderation опубликованы
  (сейчас риск только принят владельцем);
- [ ] content/legal/FFmpeg decision подписан либо каталог продолжает работать в
  явно принятом owner-risk режиме;
- [x] Android-only platform claim зафиксирован, iOS/desktop не обещаются;
- [ ] проведён независимый security review перед широкой публикацией.

## 23. Команды воспроизведения среза

```bash
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test --coverage

flutter build apk --profile \
  --dart-define=API_BASE_URL=http://192.168.0.13:4444 \
  --dart-define=WS_URL=ws://192.168.0.13:4444

cd server
npm ci
npm run lint
npm test -- --coverage
npm audit --audit-level=high
npm run licenses:report
npm run release:gate # strict mode: PENDING должен падать
RESONANSE_RELEASE_RISK_MODE=owner_accepted \
RESONANSE_CATALOG_RELEASE_ENABLED=true npm run release:gate

flutter pub outdated
npm outdated
```

## 24. Финальная оценка

Resonanse имеет сильную техническую основу и заметно больше готового функционала,
чем отражала прежняя документация. Одноразовый WS ticket, per-user token
revocation, owner-first/explicit leadership, DB-enforced room membership,
per-room ordering, upload reservation, media containment, versioned room state,
account isolation и stale-operation protection теперь не только заявлены, но и
подкреплены regression-тестами. Главный исходный разрыв между задуманными
инвариантами и конкурентным поведением monolith/SQLite/WS закрыт на уровне P1.

Результат remediation — не «идеальный и автоматически production-ready» проект,
но уже существенно более уверенный Android pre-release: 68/70 исходных пунктов
технически исправлены, два внешних риска честно отмечены как принятые владельцем,
analyzer/tests/build зелёные, критические auth/room/media/persistence инварианты
имеют regressions, а постоянный signing key и проверенный placeholder APK созданы.

Правильная следующая стратегия: не добавлять новые платформы и музыкальные
интеграции, а настроить реальный HTTPS/WSS endpoint, доказать Android flow/soak
на двух устройствах и выполнить live operations/security review. Formal
approvals по-прежнему желательны: owner acceptance не уменьшает сам риск. Только
после endpoint и этих проверок сборку можно честно считать кандидатом для раздачи.
