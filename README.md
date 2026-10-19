# Resonanse

Resonanse — Android-first приложение для личной музыкальной библиотеки и совместного прослушивания музыки в синхронизированных комнатах. Flutter-клиент отвечает за локальные файлы, проигрыватель, профиль, каталог, комнаты и чат; Node.js-сервер — за аккаунты, WebSocket-состояние комнат, синхронизацию, загрузки, SoundCloud-каталог и SQLite.

> [!WARNING]
> Проект пригоден для разработки, локальной сети и закрытого Android alpha. Технически исправлены **68 из 70** пунктов исходного аудита от 2 августа 2026 года: все 22 P1 и 46 из 48 P2. Оставшиеся P2-27/P2-28 — не скрытые code defects, а governance/content/provider/FFmpeg риски. Владелец явно принял их для неофициальной прямой раздачи APK; это записано как `ACCEPTED_BY_OWNER`, а не как юридическое `APPROVED`. **Текущая продуктовая цель — довести Android до прямого распространения подписанного APK через авторский Telegram-канал; магазины, iOS и desktop не входят в текущую цель.** Постоянный release-ключ создан и локальный signing candidate проверен, но рабочий APK всё ещё требует реальный HTTPS/WSS endpoint, Android device/soak, production restore/proxy/load smoke и независимый security review. Полная история и доказательства находятся в [AUDIT.md](./AUDIT.md).

## Текущий статус

| Область | Состояние |
|---|---|
| Основная платформа | Android |
| Android debug/profile | Работают; допускают HTTP/WS для локальной сети |
| Android direct release | Постоянный локальный keystore создан; signing candidate проверен и имеет SHA-256, но использует `.invalid` API-заглушку. Рабочая Telegram-сборка требует реальный HTTPS/WSS endpoint и перенос ключа в CI |
| iOS | Host-проект и mandatory-update external-link channel есть, но полный пользовательский сценарий не подтверждён |
| Windows, macOS, Linux | Не поддерживаются как рабочие цели, несмотря на сгенерированные Flutter host-папки |
| Web | Не поддерживается: используются `dart:io`, нативное аудио и файловые API |
| Сервер | Один Node.js-процесс, SQLite и in-memory runtime комнат |
| Google Play/App Store | Не входят в текущую продуктовую цель |
| Широкий direct APK release | 68 технически исправлено, 2 риска приняты владельцем; остаются endpoint, device/operations и независимый security review |

Автоматизированный срез. Строки с датой **19 октября 2026** перемерены тогда же;
остальные — срез 28 августа и сохранились здесь как история, а не как текущее
состояние (счётчики тестов устаревают быстрее, чем их успевают переписать):

| Проверка | Результат |
|---|---:|
| `flutter analyze` | 0 проблем (срез 28.08, не перемерено: нужен Flutter SDK) |
| Flutter tests | 314/314, 54 test-файла (срез 28.08; на 19.10 в `test/` **97** файлов — число кейсов печатает сам запуск) |
| Flutter line coverage | 5137/8567 = 59,96% (замер 4 августа) |
| `npm run lint` | успешно (19.10.2026) |
| Jest | **251/251, 30 suites** (19.10.2026) |
| Server line / branch / function coverage | 81,14% / 65,83% / 85,89% (замер 4 августа) |
| `npm audit --omit=dev` | 0 известных уязвимостей |
| License inventory | 557 Node package records; 2 требуют ручного уточнения metadata |
| Android debug APK | собрано: 202 870 157 bytes |
| Android profile APK | `Resonanse Dev` для LAN: 89 346 134 bytes, подпись проверена |

Зелёные тесты существенно укрепляют срез, но не заменяют реальный Android/device,
production operations, governance и независимый security review.

## Реализованные возможности

### Клиент

- регистрация, вход, смена пароля, выход и удаление аккаунта;
- локальная музыкальная библиотека Android с разрешениями для старых и новых версий ОС, bounded-concurrency обработкой, отменой и fingerprint-переиспользованием метаданных неизменённых файлов;
- чтение метаданных и обложек через Android platform channel;
- account-scoped SQLite-библиотека с транзакционной миграцией старых
  SharedPreferences snapshots, incremental writes и полным wipe namespace при
  удалении аккаунта;
- сохранение локальной истории, избранного, очереди и пользовательских плейлистов;
- локальное и фоновое воспроизведение через `just_audio`, `audio_session` и `just_audio_background`;
- media notification, audio focus, позиция, перемотка и очередь;
- адаптивный shader-фон, палитра обложки и облегчённый low-RAM профиль;
- поиск SoundCloud, разрешение публичной ссылки и воспроизведение удалённого/сохранённого трека;
- публичные и приватные комнаты до четырёх участников;
- WebSocket reconnect, heartbeat, версии room/track/playback state и периодическая коррекция;
- чат и история последних 100 сообщений комнаты;
- загрузка локального MP3/WAV/OGG/M4A/FLAC лидером комнаты;
- versioned consent, ссылки на privacy/terms, экспорт данных аккаунта через
  Android share sheet и действия «Пожаловаться/Заблокировать»;
- встроенный диагностический отчёт с preview, повторной очисткой чувствительных
  данных и Android share sheet;
- статус сервера, совместимость протокола и mandatory-update UI.

### Сервер

- Express HTTP API и `ws` WebSocket на одном порту, с опциональным legacy WS-портом;
- HMAC-SHA256 access tokens с отдельным секретом пользователя, TTL 30 дней и отзывом через ротацию секрета;
- bcrypt для паролей; пароль аккаунта предварительно проходит domain-separated SHA-256, поэтому не зависит от 72-байтной границы bcrypt;
- одноразовые 256-битные WS tickets с TTL 60 секунд — access token не попадает в WebSocket URL;
- SQLite schema v6: аккаунты, профили, комнаты, участие, чат, каталог,
  ingest-задачи, блокировки, abuse reports, policy acceptance и suspension;
- server-authoritative команды лидера после того, как лидер назначен;
- server-initiated monotonic RTT per socket, sync-расчёты, версии состояния и несколько сокетов одного пользователя;
- лимиты HTTP/WS, размеров payload, числа комнат, участников и загрузок;
- fail-closed проверка extension/MIME/magic и реального container/codec/audio stream/duration через bounded FFprobe;
- временные bearer URL room uploads и HMAC-подписанные URL постоянного каталога;
- SoundCloud через официальный API при наличии credentials либо хрупкий
  public-web bootstrap; development включает его для рабочего локального поиска,
  production остаётся default-off, а reference env включает его по решению владельца;
- bounded external `yt-dlp` fallback для публичных SoundCloud permalink:
  metadata-only resolve, фиксированные аргументы, без playlists/cookies/config и
  с повторной проверкой extractor/track ID/CDN host перед FFmpeg;
- allowlist внешних media/redirect host, staging, FFmpeg/FFprobe, content-addressed MP3 storage;
- атомарные per-user track/logical-storage/active-job и global queue quotas;
- pre-download output/artwork reservation, free-space guard, удаление из личного каталога и reference-counted/startup GC;
- origin-side media egress limits: global/per-client concurrency, per-client/token/global byte windows и single-Range validation;
- транзакционное удаление account attribution из chat/rooms/catalog с анонимизацией requester у shared ingest и GC уникальных catalog assets;
- стабильные catalog error codes/messages; upstream URL, secrets, local paths и tool diagnostics отделены в private redacted поле и не возвращаются API;
- versioned governance consent, bounded account export, account erasure,
  server-side block filtering, bounded abuse reports и закрытый moderation API;
- structured/redacted JSON logs, request/connection IDs, OpenAPI/WS schemas,
  liveness/readiness/metrics, systemd/Nginx env examples и release gate;
- production startup guard для origins, edge secret, moderation secret, policy
  version и публичного HTTPS base URL.
- single-proxy production guard: private/loopback bind, ровно один trusted hop, 32-byte edge secret, overwritten single XFF и HTTPS proto для HTTP/WS.
- media URL authority не доверяет `Host`: production использует pure canonical public origin, dev/LAN — фактический local socket address/port.

### Частично реализовано или пока является заглушкой

- shuffle и repeat в новом full player;
- часть общих настроек;
- импорт VK, Яндекс Музыки и Spotify;
- полноценный серверный CRUD плейлистов и синхронизация между устройствами;
- законченный download flow и гарантированное заполнение раздела «Скачанные»;
- дополнительные языки сверх явно поддерживаемого русского, keyboard navigation
  и полный TalkBack-аудит на устройствах;
- iOS/desktop/web поддержка;
- Android integration tests и автоматизированный multi-device sync тест.

## Архитектура

```text
Android Flutter client
├─ account-scoped SQLite: библиотека, likes, history, playlists
├─ SharedPreferences: небольшие несекретные настройки
├─ Android Keystore bridge: access token / user id, fail closed
├─ just_audio + audio_service: локальное/комнатное воспроизведение
├─ HTTP API ──────────────────────────────────────────────────────┐
└─ WebSocket после получения одноразового ticket ────────────────┤
                                                                 ▼
                                              Node.js / Express / ws
                                              ├─ auth и profile
                                              ├─ in-memory room runtime
                                              ├─ sync / chat / uploads
                                              ├─ SoundCloud ingest worker
                                              ├─ SQLite
                                              ├─ room uploads
                                              └─ catalog-media/.staging
```

### Основные потоки

1. **Auth:** signup создаёт username/password-аккаунт; сервер хранит только bcrypt-хеш пароля. Коды восстановления и приглашений удалены из продукта, поэтому единственный способ восстановить доступ — пароль. Смена пароля атомарно меняет token secret и отзывает старые токены и WS-сессии, а сессия имеет абсолютный предел 90 дней от первичного входа.
2. **WebSocket:** клиент вызывает `POST /auth/ws-ticket`, затем открывает WS без access token в URL и отправляет `join`.
3. **Room upload:** лидер запрашивает upload token по WS, загружает файл через multipart и передаёт выданный managed URL в room state.
4. **Каталог:** поиск возвращает remote metadata; play может сразу использовать временный URL провайдера и ставит deduplicated ingest в очередь; worker сохраняет MP3-копию и далее выдаёт подписанный URL.
5. **Синхронизация:** сервер хранит каноническое состояние и версии, клиенты учитывают server time/RTT и корректируют drift при расхождении.

### Важные свойства runtime

- активное состояние комнат находится в памяти одного Node.js-процесса;
- при cold start все ранее активные комнаты помечаются неактивными;
- несколько server instances/Node cluster сейчас недопустимы: общего room state/pub-sub нет;
- все события и disconnect-cleanup одной комнаты выполняются общей последовательной очередью;
- authorization/control/chat сначала записываются в SQLite и только затем меняют
  память или рассылаются; lifecycle-write failure закрывает runtime комнаты и
  помещает её ID в локальный quarantine до рестарта;
- SQLite и media roots должны сохраняться и резервироваться отдельно;
- room upload URL — случайный bearer token, а не HMAC signature;
- catalog media URL подписан HMAC и живёт 12 часов;
- room media bearer URL имеет неизменяемый абсолютный TTL 12 часов; GET не продлевает срок доступа.

## Структура репозитория

```text
lib/
├─ app/                         guarded bootstrap, тема, lifecycle, навигация
├─ core/
│  ├─ audio/                    AudioPlayerService и локальный контроллер
│  └─ utils/                    API, auth, Keystore bridge, catalog, metadata
├─ features/
│  ├─ auth/                     onboarding/login
│  ├─ library/                  локальная библиотека и плейлисты
│  ├─ profile/                  профиль, настройки, logout/delete
│  └─ rooms/                    комнаты, WS controller, uploads
└─ shared/widgets/              player, search, shader, status и UI primitives
android/                        основной поддерживаемый native host
server/
├─ index.js                     HTTP API, WS dispatcher, rooms и uploads
├─ auth.js                      HMAC access tokens
├─ database.js                  SQLite schema и queries
├─ database_lock.js             single-process ownership lock
├─ sqlite_maintenance.js        WAL/checkpoint/backup/verify/restore
├─ scripts/sqlite-admin.js      operator CLI
├─ BACKUP_RESTORE.md            disaster-recovery runbook
├─ security.js                  bcrypt и rate limiting
├─ sync.js                      RTT и каноническая позиция
├─ media_probe.js               bounded FFprobe для room uploads
├─ validation.js                HTTP/WS validation
├─ catalog/                     provider, ingest worker, FFmpeg, storage
└─ tests/                       Jest unit/integration tests
test/                           Flutter unit/widget tests
third_party/                    vendored adaptive_platform_ui
docker-compose.yml              контейнерный вариант базлайна: origin + один фронт
docker/                         server.Dockerfile, Caddyfile и env-примеры
docs/                           дополнительные технические заметки
docs/runbooks/DOCKER_DEPLOYMENT.md  то же развёртывание в контейнерах
AUDIT.md                        полный аудит и remediation roadmap
```

Размер среза на 19 октября 2026 (пересчёт по дереву, критерии ниже): 79 runtime
Dart-файлов в `lib/` (30 252 строк), 97 Flutter test-файлов в `test/` (13 975 строк),
61 runtime/ops JS-файл в `server/` (20 573 строк) и 30 Jest-файлов в `server/tests/`
(7 003 строк). Считалось по `lib/**/*.dart`, `test/**/*_test.dart`, `server/**/*.js`
без `node_modules/` и `coverage/`, и `server/tests/**/*.js`; срез 28 августа давал
64/54/31/26 файла — расхождение не в методах, а в том, что кода стало больше.

## Требования

- Flutter stable с Dart `>=3.9.2 <4.0.0`;
- Android Studio/Android SDK; Java 17;
- Node.js `>=20.17.0` и npm;
- PowerShell, Bash или другой терминал;
- проверенные оператором внешние FFmpeg/FFprobe из `PATH` либо абсолютных
  `FFMPEG_PATH`/`FFPROBE_PATH`; бинарники больше не входят в npm-зависимости;
- для реального Android-телефона — общая доверенная LAN/Wi-Fi сеть;
- Docker Engine и Compose plugin — только для контейнерного развёртывания сервера;
  systemd-базлайн из `server/PRODUCTION_RUNBOOK.md` их не требует.

Rust текущему Dart-коду не нужен: `metadata_god` и `flutter_rust_bridge`
отсутствуют, а Android-only Codemagic workflow Rust не устанавливает.

## Быстрый локальный запуск

```bash
git clone https://github.com/loonelyx/Resonanse.git
cd Resonanse
flutter pub get

cd server
npm ci
npm start
```

Во втором терминале из корня:

```bash
flutter run \
  --dart-define=API_BASE_URL=http://127.0.0.1:4444 \
  --dart-define=WS_URL=ws://127.0.0.1:4444
```

Для Android Emulator используйте host alias:

```bash
flutter run \
  --dart-define=API_BASE_URL=http://10.0.2.2:4444 \
  --dart-define=WS_URL=ws://10.0.2.2:4444
```

Если URL не переданы, debug/profile пробует только emulator/localhost адреса.
Широкий поиск сервера в приватной Wi-Fi/Ethernet `/24` отключён по умолчанию;
для разовой разработки его можно явно включить
`--dart-define=RESONANSE_ENABLE_LAN_DISCOVERY=true`. VPN/cellular/public ranges
исключены, повторный неуспешный поиск имеет cooldown 2 минуты. Release никогда
не сканирует LAN.

### Реальный Android-телефон

Компьютер и телефон должны быть в одной не гостевой сети без client isolation. Подставьте LAN IPv4 компьютера:

```powershell
ipconfig

flutter build apk --profile `
  --target-platform android-arm,android-arm64,android-x64 `
  --dart-define=API_BASE_URL=http://192.168.0.13:4444 `
  --dart-define=WS_URL=ws://192.168.0.13:4444
```

Direct SoundCloud доступ всегда включён (см. `directSoundCloudEnabled` в
`lib/core/utils/catalog_service.dart`) — отдельный
`RESONANSE_ENABLE_DIRECT_SOUNDCLOUD` define больше не существует и ни на что
не влияет. Подключённый сервер дополнительно принимает серверные relay-пути
для обложек (`/catalog/artwork`) и remote-аудио (подписанные
`/catalog/audio/...`), когда SoundCloud CDN недоступен с устройства.

Не сокращайте `--target-platform` до одного ABI для APK, который передаётся на
неизвестное физическое устройство. Универсальный dev APK содержит полный
Flutter runtime для `armeabi-v7a`, `arm64-v8a` и `x86_64`; это в том числе
поддерживает 32-битные прошивки Android 8. Gradle после profile/release-сборки
автоматически проверяет, что для каждого упакованного ABI присутствуют и
`libflutter.so`, и `libapp.so`, поэтому неполный APK завершит сборку ошибкой.

APK: `build/app/outputs/flutter-apk/app-profile.apk`.

```powershell
adb install -r build\app\outputs\flutter-apk\app-profile.apk
```

Debug/profile имеют package ID `com.resonanse.resonanse.dev`, label **Resonanse Dev**, debug signing и разрешённый cleartext. Их можно устанавливать рядом с release.

Проверка сервера с компьютера:

```powershell
Invoke-RestMethod http://192.168.0.13:4444/status -Headers @{
  'x-resonanse-client' = 'Resonanse'
  'x-resonanse-protocol' = '1'
}
```

Если запрос локально работает, а с телефона нет:

- убедитесь, что Windows network category — `Private` только для доверенной домашней сети;
- разрешите Node.js/TCP 4444 только для private profile;
- проверьте guest Wi-Fi/AP isolation;
- не используйте production credentials в cleartext profile-сборке.

Пример точечного Windows Firewall rule из PowerShell администратора:

```powershell
New-NetFirewallRule -DisplayName 'Resonanse dev server 4444' `
  -Direction Inbound -Action Allow -Protocol TCP -LocalPort 4444 -Profile Private
```

Не создавайте это правило для `Public` и удалите его после испытаний.

### Release-сборка

```bash
flutter build apk --release \
  --dart-define=API_BASE_URL=https://api.example.com \
  --dart-define=WS_URL=wss://api.example.com \
  --dart-define=APP_BUILD=1.0.0+6
```

Release fail-fast требует `https://` и `wss://`. Для подписи нужен локальный `android/key.properties` либо переменные `CM_KEYSTORE_PATH`, `CM_KEYSTORE_PASSWORD`, `CM_KEY_ALIAS`, `CM_KEY_PASSWORD`. Gradle запрещает release без полного набора и не подменяет подпись debug-ключом. Codemagic собирает подписанный APK и файл SHA-256 для прямого распространения. Один и тот же release key нужно хранить и резервировать вне репозитория: потеря ключа лишит пользователей возможности устанавливать обновления поверх прежней версии. Магазинная публикация и AAB не входят в текущую цель.

### Развёртывание сервера в контейнерах

Тот же одиночный хост-базлайн, что описан в [server/PRODUCTION_RUNBOOK.md](./server/PRODUCTION_RUNBOOK.md) — origin, ровно один reverse proxy перед ним, SQLite и медиа на диске, — только вместо systemd и ручной nginx-конфигурации `docker-compose.yml`:

```bash
cp docker/resonanse.env.example docker/resonanse.env   # секреты, домен, signup mode
cp docker/compose.env.example .env                     # подсеть сети edge и тег образа
cp docker/Caddyfile.example docker/Caddyfile           # имя сайта = тот же домен
docker compose build
docker compose --profile proxy up -d
```

Сервиса два: `server` и `caddy`. Origin не публикует порт: в production сервер принимает только private/loopback `HOST` (проверено — с `0.0.0.0` старт отвергается) и отвечает `404` на любой запрос без заголовков фронта — `X-Resonanse-Edge-Secret`, одиночного `X-Forwarded-For` и `X-Forwarded-Proto: https`. По этой же причине healthcheck в образе передаёт эти заголовки сам, иначе контейнер выглядел бы вечно unhealthy. `ffmpeg`/`ffprobe` и закреплённый `yt-dlp` собираются внутрь образа, хотя в systemd-базлайне они внешние — это единственное содержательное расхождение, и оно описано в ранбуке. Веб-клиента в compose нет: `flutter build web` на этом коде не проходит (21 файл в `lib/` импортируют `dart:io` без conditional-импортов), поэтому сервис раздачи бандла был бы мёртвым кодом.

Подробности — edge-матрица, поведение `database_lock.js` при пересоздании контейнера, бэкапы, обновление и откат — в [docs/runbooks/DOCKER_DEPLOYMENT.md](./docs/runbooks/DOCKER_DEPLOYMENT.md).

## Конфигурация клиента

Все параметры задаются на этапе сборки через `--dart-define`.

| Define | Назначение | Default |
|---|---|---|
| `API_BASE_URL` | публичный HTTP API base URL | пусто; dev auto-discovery, release error |
| `WS_URL` | WebSocket URL | выводится из API URL; release должен стать WSS |
| `APP_BUILD` | строка версии для server compatibility UI | `1.0.0+6` |

Домен нельзя «спрятать» внутри APK. Закрывайте origin server firewall/edge policy и публикуйте только адрес reverse proxy/CDN/WAF.

## Конфигурация сервера

### Сеть, протокол и обновления

| Переменная | Назначение | Default |
|---|---|---|
| `NODE_ENV` | `production` включает startup guard | не задано |
| `HTTP_PORT` | Express и основной WS | `4444` |
| `WS_PORT` | дополнительный legacy WS listener | `HTTP_PORT` |
| `HOST` | bind address | dev `0.0.0.0`; production `127.0.0.1` |
| `TRUST_PROXY_HOPS` | число доверенных proxy hops | dev `0`; production строго `1` |
| `RESONANSE_ALLOWED_ORIGINS` | CORS origins через запятую | пусто; обязательно production |
| `RESONANSE_EDGE_SECRET` | shared secret, который добавляет edge proxy | пусто; production минимум 32 random bytes |
| `RESONANSE_PUBLIC_BASE_URL` | pure canonical HTTPS origin без path/query/hash | пусто; обязательно production |
| `RESONANSE_AUTH_ABUSE_SECRET` | HMAC key для rate-limit digests | dev встроенный; production минимум 32 random bytes |
| `RESONANSE_MODERATION_TOKEN` | отдельный operator token moderation API | пусто; production минимум 32 символа |
| `RESONANSE_POLICY_VERSION` | версия consent/privacy/terms | `2026-08-03`; обязательна production |
| `RESONANSE_GOVERNANCE_PUBLISHED` | открыть signup и governance documents | dev `true`; production `false` до APPROVED record |
| `RESONANSE_SIGNUP_MODE` | `public` или `disabled` | dev `public`; production `disabled` |
| `SYNC_BROADCAST_INTERVAL_MS` | период room sync broadcast | `2000` |
| `MAX_WS_CLIENTS` | общий лимит WS connections | `1000` |
| `MIN_SUPPORTED_PROTOCOL_VERSION` | минимальный клиентский протокол | `1` |
| `LATEST_APP_BUILD` | последняя известная сборка | `1.0.0+6` |
| `MINIMUM_APP_BUILD` | минимально допустимая сборка | `1.0.0+1` |
| `RESONANSE_UPDATE_URL` | CTA обновления | `https://t.me/resonanse_app` |
| `RESONANSE_UPDATE_MESSAGE` | сообщение об обновлении | `null` |

### SQLite и room uploads

| Переменная | Назначение | Default |
|---|---|---|
| `RESONANSE_DB_PATH` | путь к SQLite | `server/resonanse.db` |
| `RESONANSE_DB_LOCK_PATH` | ownership lock одного server process | `<DB>.lock` |
| `RESONANSE_DB_SYNCHRONOUS` | durability level | production `FULL`, иначе `NORMAL` |
| `RESONANSE_DB_BUSY_TIMEOUT_MS` | ожидание SQLite lock | `5000` |
| `RESONANSE_DB_WAL_AUTOCHECKPOINT_PAGES` | WAL auto-checkpoint threshold | `1000` pages |
| `RESONANSE_DB_JOURNAL_SIZE_LIMIT_BYTES` | предел retained journal/WAL | `67108864` (64 MiB) |
| `RESONANSE_DB_CHECKPOINT_INTERVAL_MS` | periodic `PASSIVE` checkpoint | `300000` (5 мин) |
| `RESONANSE_BACKUP_DIR` | default каталог SQLite backup CLI | `server/backups` |
| `RESONANSE_UPLOADS_DIR` | временные room uploads | `server/uploads` |
| `MAX_UPLOADS_PER_ROOM` | media tokens/файлы на комнату | `20` |
| `MAX_UPLOAD_STORAGE_BYTES` | общая квота room uploads | `2147483648` (2 GiB) |
| `ROOM_AUDIO_PROBE_TIMEOUT_MS` | timeout FFprobe room upload | `15000` |
| `MAX_ROOM_AUDIO_DURATION_MS` | максимальная длительность room track | `21600000` (6 ч) |
| `MAX_CONCURRENT_ROOM_AUDIO_PROBES` | параллельные FFprobe-процессы | `2` |
| `MEDIA_MAX_CONCURRENT` / `MEDIA_MAX_CONCURRENT_PER_CLIENT` | одновременные media responses | `64` / `4` |
| `MEDIA_MAX_BYTES_PER_CLIENT_WINDOW` | bytes на client/window | `536870912` (512 MiB) |
| `MEDIA_MAX_BYTES_PER_TOKEN_WINDOW` | bytes на room token/catalog track | `1073741824` (1 GiB) |
| `MEDIA_MAX_BYTES_GLOBAL_WINDOW` | общий egress/window | `8589934592` (8 GiB) |
| `MEDIA_EGRESS_WINDOW_MS` | окно origin egress budget | `60000` |

Жёсткие константы: 4 участника на комнату, 100 активных комнат, 50 MiB на upload, 32 KiB на JSON/WS payload, 6 часов для upload token, 12 часов для room media token и 60 секунд для WS ticket.

### SoundCloud и постоянный каталог

| Переменная | Назначение | Default |
|---|---|---|
| `RESONANSE_CATALOG_ENABLED` | master switch всего catalog API/worker/media | dev `true`; production `false` |
| `SOUNDCLOUD_CLIENT_ID` | официальный SoundCloud client ID | пусто |
| `SOUNDCLOUD_CLIENT_SECRET` | официальный SoundCloud client secret | пусто |
| `SOUNDCLOUD_PUBLIC_WEB_ENABLED` | разрешить хрупкий public-web bootstrap | dev `true`; test/production `false` |
| `RESONANSE_YTDLP_ENABLED` | включить server-side SoundCloud fallback | `false` |
| `YTDLP_PATH` | reviewed external executable | `yt-dlp` из `PATH` |
| `YTDLP_TIMEOUT_MS` | timeout metadata resolve | `30000` |
| `YTDLP_MAX_OUTPUT_BYTES` | предел JSON stdout | `1048576` |
| `YTDLP_IMPERSONATE` | optional browser transport target | пусто |
| `RESONANSE_CATALOG_MEDIA_DIR` | content-addressed MP3 storage | `server/catalog-media` |
| `RESONANSE_CATALOG_STAGING_DIR` | staging; должен быть внутри media root | `<media>/.staging` |
| `RESONANSE_CATALOG_MEDIA_SECRET` | HMAC secret catalog media URLs | случайный на каждый process start |
| `RESONANSE_CATALOG_MAX_STORAGE_BYTES` | общая квота каталога | `21474836480` (20 GiB) |
| `RESONANSE_CATALOG_MAX_TRACKS_PER_USER` | треков в библиотеке аккаунта | `1000` |
| `RESONANSE_CATALOG_MAX_LOGICAL_BYTES_PER_USER` | logical quota аккаунта | `5368709120` (5 GiB) |
| `RESONANSE_CATALOG_MAX_ACTIVE_JOBS_PER_USER` | queued/processing jobs аккаунта | `10` |
| `RESONANSE_CATALOG_MAX_ACTIVE_JOBS` | общий queue cap | `100` |
| `RESONANSE_CATALOG_MIN_FREE_BYTES` | сохраняемый свободный запас диска | `536870912` (512 MiB) |
| `FFMPEG_PATH` | проверенный внешний ffmpeg | `ffmpeg` из `PATH` |
| `FFPROBE_PATH` | проверенный внешний ffprobe | `ffprobe` из `PATH` |
| `CATALOG_MAX_FILE_BYTES` | верхний предел скачиваемого source | `209715200` (200 MiB) |
| `CATALOG_DOWNLOAD_TIMEOUT_MS` | timeout FFmpeg/ingest | `600000` (10 мин) |

Для стабильных подписей после restart задайте постоянный криптографически
случайный `RESONANSE_CATALOG_MEDIA_SECRET`. Без явного решения владельца strict
конфигурация оставляет catalog/public-web выключенными. Текущий owner-risk release
template намеренно устанавливает оба switch в `true`; это не меняет default кода
и не является provider/legal approval.

Минимальный production environment после исправления P1-блокеров должен выглядеть примерно так:

```bash
NODE_ENV=production
HOST=127.0.0.1
HTTP_PORT=4444
TRUST_PROXY_HOPS=1
RESONANSE_ALLOWED_ORIGINS=https://app.example.com
RESONANSE_EDGE_SECRET=<32+ random bytes>
RESONANSE_PUBLIC_BASE_URL=https://api.example.com
RESONANSE_AUTH_ABUSE_SECRET=<другие 32+ random bytes>
RESONANSE_MODERATION_TOKEN=<отдельные 32+ random bytes>
RESONANSE_POLICY_VERSION=2026-08-03
RESONANSE_GOVERNANCE_PUBLISHED=true
RESONANSE_SIGNUP_MODE=disabled
RESONANSE_CATALOG_ENABLED=true
SOUNDCLOUD_PUBLIC_WEB_ENABLED=true
RESONANSE_YTDLP_ENABLED=true
YTDLP_PATH=/opt/resonanse/.venv-ytdlp/bin/yt-dlp
YTDLP_IMPERSONATE=chrome
RESONANSE_CATALOG_MEDIA_SECRET=<32+ random bytes>
RESONANSE_DB_PATH=/srv/resonanse/data/resonanse.db
RESONANSE_UPLOADS_DIR=/srv/resonanse/room-uploads
RESONANSE_CATALOG_MEDIA_DIR=/srv/resonanse/catalog-media
```

Поддерживаемая production-схема — ровно один proxy перед закрытым origin. Он обязан
**перезаписывать**, а не дополнять `X-Forwarded-For`, задавать
`X-Forwarded-Proto: https`, удалять `Forwarded`/`X-Real-IP` и добавлять edge secret.
Backend отклоняет comma-separated/spoofed XFF и те же инварианты проверяет при WS
upgrade. Готовый фрагмент: [`server/deploy/nginx-resonanse.conf.example`](server/deploy/nginx-resonanse.conf.example).

## HTTP API

Product API требует эти заголовки. Infrastructure health, governance documents,
operator endpoints и media URL имеют отдельные boundaries:

```text
x-resonanse-client: Resonanse
x-resonanse-protocol: 1
```

Защищённые маршруты также требуют `Authorization: Bearer <token>`. Если задан edge secret, доверенный reverse proxy должен добавлять `x-resonanse-edge-secret`; мобильному клиенту этот секрет выдавать нельзя.

| Метод | Маршрут | Auth | Назначение |
|---|---|---:|---|
| `GET` | `/health/live`, `/health/ready` | нет | раздельные infrastructure probes |
| `GET` | `/status` | optional token | protocol/build, usage и состояние каталога |
| `GET` | `/governance`, `/governance/privacy`, `/governance/terms` | нет | versioned policy metadata/documents |
| `POST` | `/auth/signup` | зависит от signup mode | создать username/password account |
| `POST` | `/auth/login` | нет | войти по username/password |
| `POST` | `/auth/refresh` | token в body header | обновить токен в последние 7 дней TTL |
| `PUT` | `/auth/password` | да | сменить пароль, token secret и WS sessions |
| `POST` | `/auth/ws-ticket` | да | получить одноразовый 60-секундный ticket |
| `POST` | `/auth/logout` | да | глобально отозвать токены/WS пользователя |
| `DELETE` | `/account` | да + пароль | удалить аккаунт и часть связанных данных |
| `GET` | `/account/export` | да | bounded JSON export без credential hashes/secrets |
| `GET` | `/profile` | да | получить профиль |
| `PUT` | `/profile` | да | изменить username/nickname |
| `GET` | `/moderation/blocks` | да | список собственных блокировок |
| `PUT/DELETE` | `/moderation/blocks/:userId` | да | заблокировать/разблокировать пользователя |
| `POST` | `/moderation/reports` | да | bounded report на user/room/message |
| `GET/PATCH` | `/admin/moderation/reports...` | operator token | очередь и решение reports |
| `PUT/DELETE` | `/admin/moderation/users/:userId/suspension` | operator token | временная suspension/снятие |
| `GET` | `/catalog/search?q=&limit=` | да | поиск SoundCloud |
| `POST` | `/catalog/resolve-url` | да | разрешить публичный URL |
| `POST` | `/catalog/import-url` | да | добавить URL в library и ingest queue |
| `GET` | `/catalog/library` | да | личный серверный каталог |
| `GET` | `/catalog/tracks/:catalogId` | да | состояние трека/ingestion |
| `POST` | `/catalog/tracks/:catalogId/ingest` | да | добавить и поставить сохранение в очередь |
| `POST` | `/catalog/tracks/:catalogId/play` | да | remote либо managed playback descriptor |
| `DELETE` | `/catalog/tracks/:catalogId` | да | удалить из своей библиотеки; GC после последней ссылки |
| `GET` | `/rooms` | да | список активных комнат |
| `POST` | `/rooms` | да | создать комнату |
| `POST` | `/upload` | upload token | multipart upload лидером |
| `GET` | `/media/:token/:filename` | bearer URL | room media; mobile headers не нужны |
| `GET` | `/catalog/media/:expires/:signature/:catalogId/:filename` | signed URL | persistent catalog media |

Формальные контракты находятся в [`docs/api/openapi.json`](docs/api/openapi.json)
и [`docs/api/websocket.schema.json`](docs/api/websocket.schema.json). Изменять
payload нужно вместе с protocol version, схемами и server/client tests.

## WebSocket protocol

WS работает на основном HTTP-порту; путь специально не фиксируется. После handshake клиент отправляет `join` с ticket-bound identity и room credentials.

Клиент → сервер:

- `join`, `ping`, `pong`;
- `requestUploadToken`;
- leader-only `play`, `pause`, `seek`, `track`, `transferLeadership`, `playlistEnded`;
- `chat`, `sync`, `profileUpdate`.

Сервер → клиент:

- `joinAccepted`, `joinRejected`, `error`;
- `roomState`, `roomCredentials`, `leaderChanged`, `roomClosed`;
- `play`, `pause`, `seek`, `track`, `sync`;
- `chat`, `chatHistory`, `profileUpdate`;
- `ping`, `pong`, `authRevoked`, `shutdown`.

Ограничения: 32 KiB на WS payload, 20 сообщений за 10 секунд на user и 5 join-попыток за минуту. Ticket проверяется и одноразово consume-ится до принятия upgrade; invalid JSON/binary frames считаются protocol violations, после трёх нарушений socket закрывается. События всех сокетов комнаты и disconnect-cleanup сериализуются per-room.

## Данные, очистка и резервное копирование

По умолчанию сервер пишет состояние рядом с исходниками:

- `server/resonanse.db` — аккаунты, rooms, chat, catalog metadata/jobs;
- `server/uploads/` — временные room uploads;
- `server/catalog-media/` — постоянные MP3-копии;
- `server/catalog-media/.staging/` — незавершённый ingest;
- `server.log` — локальный plain-text log, если его создаёт способ запуска.

Не коммитьте эти данные. SQLite работает в WAL; production использует
`synchronous=FULL`, один process удерживает `<DB>.lock`, periodic checkpoint —
`PASSIVE`, graceful shutdown — `TRUNCATE`. `npm run db:backup` создаёт online
SQLite snapshot через Backup API, manifest с SHA-256/schema/integrity metadata;
`--include-media` требует остановленного сервера и добавляет проверяемую копию
uploads/catalog media. `db:restore` требует manifest и `--force`, отказывается
при живом server lock и сохраняет прежние DB/WAL/SHM. Полный runbook:
[`server/BACKUP_RESTORE.md`](server/BACKUP_RESTORE.md). Production всё равно
требует зашифрованных off-host copies, численных RPO/RTO, retention и регулярного
операторского restore drill.

Клиентская библиотека, likes, история, плейлисты и artwork разделены namespace `library/account/<base64-user-id>/...`. Logout очищает память/player, но сохраняет durable namespace для следующего входа; удаление аккаунта стирает его namespace. Signed-out состояние пустое и не персистентно.

На сервере удаление аккаунта одной транзакцией стирает authored chat messages,
участие, owned rooms и личные catalog memberships. Не разделяемые catalog
metadata/jobs/files удаляются; у shared ingestion job поле `requested_by`
становится `NULL`, а shared asset сохраняется другим владельцам. Локальный runtime
также забывает username/nickname. Plain-text operational logs и внешние backup
копии не входят в live-транзакцию и до production требуют отдельной retention и
backup-erasure policy.

## Проверки

```bash
# Flutter
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter test --coverage

# Server
cd server
npm ci
npm run lint
npm test -- --runInBand
npm test -- --coverage
npm audit --audit-level=high

# Containers
docker compose build
docker compose --profile proxy up -d
docker compose ps                       # server должен стать healthy
docker compose logs --since 5m server | grep -E "listening|migrated|ERROR"
# smoke — против публичного https-адреса фронта, а не origin: edge-заголовок
# подставляет прокси, а scripts/production-smoke.js его не добавляет
docker compose exec -T server npm run smoke:production -- https://api.example.com

# Android profile smoke build
flutter build apk --profile \
  --dart-define=API_BASE_URL=http://192.168.0.13:4444 \
  --dart-define=WS_URL=ws://192.168.0.13:4444
```

Наиболее важные оставшиеся проверки: FFprobe fuzz/corpus и OS-level sandbox profile, disk-full/cross-process storage race, Android instrumentation с реальным Keystore, token refresh через lifecycle/401 на устройстве, audio focus/Bluetooth/headset/calls, production-like encrypted off-host restore drill, live proxy/CDN smoke/load, multi-device drift/reconnect и длительный soak.

## Безопасность: что действительно есть

- release требует HTTPS/WSS;
- access token не передаётся в WS URL;
- одноразовый WS ticket содержит 256 бит случайности и живёт 60 секунд;
- account passwords: 8–128 символов, local common-password denylist и SHA-256 prehash + bcrypt;
- signup/login имеют persistent HMAC-keyed SQLite buckets без raw username/IP;
- production signup по умолчанию `disabled`; открытая регистрация — осознанный выбор оператора;
- refresh-цепочка ограничена 90 днями от первичного входа, а не продлевается бесконечно;
- SQL values параметризованы;
- server-authoritative user ID берётся из проверенного токена/ticket;
- CORS allowlist, edge header и production startup guard;
- media paths нормализуются через `path.basename()` и containment checks;
- SoundCloud media/redirect hosts ограничены allowlist; yt-dlp не получает
  client arguments и его JSON не доверяется без повторной проверки;
- room и catalog storage разделены;
- один process владеет SQLite lock; WAL backup проверяется по SHA-256,
  `integrity_check`, `foreign_key_check` и schema version;
- npm audit не показывает известных уязвимостей.

## Статус 68/70, принятые риски и оставшиеся release-gates

Все 22 P1 и 46 из 48 P2 закрыты. Помимо room/auth/media/SQLite hardening,
закрыты structured logging, protocol contracts, production deployment baseline,
русский-only product policy, SQLite local library, Android privacy defaults,
ticket-only WS handshake, opaque MediaItem IDs,
lifecycle-aware status polling, bounded LAN discovery/provider HTTP, selective
player ticks, async room shutdown и typed rooms errors. Полная матрица с
доказательствами по каждому пункту — в [AUDIT.md](./AUDIT.md).

Два пункта нельзя закрыть техническим патчем:

1. **P2-27 governance approval.** Код, drafts, consent, export/erasure,
   block/report/moderation и retention runbooks готовы. Формальное approval,
   опубликованные HTTPS privacy/terms и назначенный оператор модерации всё ещё
   отсутствуют; владелец принял риск для неофициального APK.
2. **P2-28 content/legal approval.** Bundled FFmpeg удалён, catalog production
   default в коде выключен, однако release env включает public-web, download,
   storage и transcode без official API scope/review внешней FFmpeg build — также
   по явно принятому владельцем риску.

Решение зафиксировано в `docs/release/OWNER_RISK_ACCEPTANCE.json`. Строгий
`npm run release:gate` продолжает падать при `PENDING`; только явные
`RESONANSE_RELEASE_RISK_MODE=owner_accepted` и
`RESONANSE_CATALOG_RELEASE_ENABLED=true` разрешают owner-risk выпуск с заметным
warning. Это не превращает риск в legal approval.

Перед рабочим direct APK release остаются не кодовые доказательства:
два реальных Android-устройства, audio-focus/network-switch/reconnect/soak,
production-like proxy/load/restore drill, реальный HTTPS/WSS endpoint, перенос
release key в CI/проверка rollback и независимый security review.

## Правовые и лицензионные замечания

- В корне нет `LICENSE`; без неё сторонние лица не получают стандартного разрешения использовать/изменять/распространять код.
- `ffmpeg-static`/`ffprobe-static` удалены; операторская системная FFmpeg build и
  её configure flags всё равно требуют LGPL/GPL/patent review и notices.
- `yt-dlp`/`curl-cffi` подключаются как pinned внешние server tools и не входят в
  APK; их version/license inventory хранится отдельно от npm lockfile.
- Public-web SoundCloud discovery, скачивание, долговременное хранение и перекодирование чужого контента могут нарушать ToS или права правообладателей.
- Перекодирование в MP3 320 kbps не повышает качество исходника.
- До публичного каталога нужны понятные правила прав, takedown/удаления, retention и ответственность пользователя.

## Приоритет ближайшей работы

1. Поднять реальный VPS HTTPS/WSS endpoint и пересобрать APK вместо `.invalid`
   заглушки; вопрос домена по решению владельца пока отложен.
2. Провести Android integration на двух физических устройствах: Android matrix,
   audio focus/Bluetooth/headset/calls, network switch, reconnect/drift и soak.
3. Провести production-like deploy/proxy/load, encrypted off-host backup и
   clean-host restore/rollback drill; перенести постоянный signing key в CI и
   сделать защищённую offline backup ключа и пароля.
4. Заказать независимый security review и исправить найденное.
5. По возможности закрыть formal governance/content approval; принятый риск не
   заменяет модерацию, takedown и защиту пользователей.
6. Только после доведения Android до целевого качества возвращаться к iOS и desktop.

Подробная матрица рисков, evidence, coverage, архитектурный долг и поэтапный roadmap: [AUDIT.md](./AUDIT.md).

## CI

`codemagic.yaml` содержит только Android workflow:

1. Flutter dependencies;
2. format/analyze/Flutter tests;
3. npm ci/ESLint/Jest/npm audit;
4. явный owner-risk `npm run release:gate` (строгий режим сохранён как default);
5. signed release APK с URL из environment и SHA-256 checksum.

Текущие пробелы: локальный постоянный ключ ещё не импортирован в Codemagic,
нет cache/dependency bot, Android emulator/instrumentation stage, проверенного
Telegram release/rollback процесса, SBOM/provenance и server deployment pipeline.
Локальный ключ, certificate fingerprints, backup caveat и команды проверки
описаны в [Android signing runbook](./docs/release/ANDROID_SIGNING.md).

## Лицензия

Лицензия пока не выбрана. До появления корневого `LICENSE` сохраняются стандартные исключительные права автора; автоматически считать проект MIT/Apache/GPL нельзя.
