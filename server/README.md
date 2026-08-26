# Resonanse Server

Локальный Node.js/Express/WebSocket-сервер для разработки Android-клиента
Resonanse. Сейчас он объединяет аутентификацию, профили, комнаты,
синхронизацию, чат, временную раздачу комнатных uploads и первый модуль
постоянного музыкального каталога SoundCloud. Позднее catalog-модуль можно
вынести на независимый сервер без изменения клиентского API.

> Сервер предназначен для разработки и закрытого alpha. В корневом аудите
> технически исправлены 68/70 пунктов; два governance/content gap приняты
> владельцем для неофициального APK, но не имеют статуса legal `APPROVED`.
> Schema v6, moderation/export/erasure, contracts, structured logs и deployment
> baseline реализованы. Production signup остаётся disabled, а reference env
> явно включает catalog/public-web в owner-risk режиме. Перед широким запуском
> нужны реальный endpoint, live operations/device soak и security review.

## Запуск

Требуется Node.js 20.17+.

```bash
npm ci
npm start
```

В development catalog master switch и public-web provider включены, чтобы
локальный SoundCloud-поиск работал сразу после `npm start`. В test provider
выключен для детерминированности, а production остаётся fail-closed без явных
switches. Явный `SOUNDCLOUD_PUBLIC_WEB_ENABLED=false` отключает dev-default;
owner-risk env устанавливает `RESONANSE_CATALOG_ENABLED=true` и
`SOUNDCLOUD_PUBLIC_WEB_ENABLED=true`. Официальный API зарегистрированного
приложения вместо public-web требует обе переменные:

```powershell
$env:SOUNDCLOUD_CLIENT_ID = 'ваш-client-id'
$env:SOUNDCLOUD_CLIENT_SECRET = 'ваш-client-secret'
```

По умолчанию HTTP API и WebSocket слушают `0.0.0.0:4444`. Для Android-телефона
используйте LAN IPv4 компьютера, например `http://192.168.0.13:4444` и
`ws://192.168.0.13:4444`. Подробная инструкция по profile APK и Windows
Firewall находится в корневом `README.md`.

Проверка статуса в PowerShell:

```powershell
Invoke-RestMethod http://127.0.0.1:4444/status -Headers @{
  'x-resonanse-client' = 'Resonanse'
  'x-resonanse-protocol' = '1'
}
```

## Обязательные заголовки

Product API требует эти заголовки. Исключения: infrastructure health,
governance documents, operator endpoints и media URL имеют отдельные boundaries.

```text
x-resonanse-client: Resonanse
x-resonanse-protocol: 1
```

Защищённые маршруты дополнительно требуют
`Authorization: Bearer <access-token>`. Если настроен
`RESONANSE_EDGE_SECRET`, доверенный reverse proxy должен добавлять
`x-resonanse-edge-secret`; секрет не встраивается в мобильный клиент.

## HTTP API

| Метод | Маршрут | Авторизация | Назначение |
|---|---|---:|---|
| `GET` | `/health/live`, `/health/ready` | нет | Liveness/readiness probes |
| `GET` | `/status` | нет | Совместимость протокола и версия приложения |
| `GET` | `/governance...` | нет | Versioned privacy/terms metadata и документы |
| `POST` | `/auth/signup` | invite в production | Создание username/password-аккаунта |
| `POST` | `/auth/login` | нет | Вход по username и паролю |
| `POST` | `/auth/recover` | recovery key | Атомарная смена пароля/key/token secret; новый key возвращается один раз |
| `PUT` | `/auth/password` | Bearer + текущий пароль | Смена пароля |
| `PUT` | `/auth/recovery-key` | Bearer + текущий пароль | Отзыв старого и выдача нового recovery key |
| `POST` | `/auth/refresh` | Bearer | Обновление токена в refresh-окне |
| `POST` | `/auth/ws-ticket` | Bearer | Одноразовый WS ticket, TTL 60 секунд |
| `POST` | `/auth/logout` | Bearer | Ротация server secret, отзыв токенов и WS |
| `DELETE` | `/account` | Bearer + пароль или recovery key | Удаление аккаунта и связанных комнат |
| `GET` | `/account/export` | Bearer | Bounded JSON export без credential hashes/secrets |
| `GET` | `/profile` | Bearer | Получение своего профиля |
| `PUT` | `/profile` | Bearer | Обновление username/nickname |
| `GET` | `/moderation/blocks` | Bearer | Список собственных блокировок |
| `PUT/DELETE` | `/moderation/blocks/:userId` | Bearer | Block/unblock пользователя |
| `POST` | `/moderation/reports` | Bearer | Bounded report user/room/message |
| `GET/PATCH` | `/admin/moderation/reports...` | moderation token | Operator queue/status |
| `PUT/DELETE` | `/admin/moderation/users/:userId/suspension` | moderation token | Временная suspension |
| `GET` | `/rooms` | Bearer | Безопасный список активных комнат |
| `POST` | `/rooms` | Bearer | Создание одной комнаты владельца |
| `POST` | `/upload` | upload token | Загрузка аудио только текущим лидером комнаты |
| `GET` | `/media/:token/:filename` | bearer URL | Временная раздача managed room media |
| `GET` | `/catalog/search?q=...` | Bearer | Поиск доступных треков SoundCloud |
| `POST` | `/catalog/resolve-url` | Bearer | Получить метаданные публичной ссылки без загрузки |
| `POST` | `/catalog/import-url` | Bearer | Импорт публичной ссылки SoundCloud в очередь каталога |
| `POST` | `/catalog/tracks/:id/play` | Bearer | Поток + фоновое добавление в каталог |
| `POST` | `/catalog/tracks/:id/ingest` | Bearer | Явно поставить трек в очередь |
| `GET` | `/catalog/tracks/:id` | Bearer | Состояние трека/ingestion |
| `DELETE` | `/catalog/tracks/:id` | Bearer | Удалить из личного каталога; GC после последней ссылки |
| `GET` | `/catalog/library` | Bearer | Личный каталог пользователя |
| `GET` | `/catalog/media/...` | signed URL | Постоянная серверная MP3-копия |

`ownerId` из тела запроса на создание комнаты не используется: владельцем
всегда становится аутентифицированный пользователь. Список комнат не раскрывает
пароли, хеши и signed media URL.

## Аутентификация и восстановление

- Каждый аккаунт создаётся атомарно с уникальным username и обязательным
  паролем; passwordless/legacy-регистрации в API нет.
- Account password должен содержать 12–128 символов и не входить в локальный
  common-password denylist. Перед bcrypt по-прежнему используется SHA-256 prehash.
- Dev signup по умолчанию `public`. Production default — `disabled`; production
  `public` fail-fast запрещён. Режим `invite` требует 24–256-символьный код,
  который хранится только как HMAC и погашается одной транзакцией с user INSERT.
- Signup требует явное согласие с текущим `RESONANSE_POLICY_VERSION`; production
  возвращает `governance_unavailable`, пока документы не опубликованы оператором.
- Signup/login/recovery используют persistent SQLite buckets отдельно по HMAC
  username и client IP. Raw username/IP в operational limit table не пишутся;
  успешный login/recovery очищает identity bucket. Process-local Express limiter
  остаётся дополнительным быстрым слоем, а edge/WAF — обязательным внешним.
- Access token подписывается HMAC-SHA256 уникальным server secret пользователя.
- Пароль перед bcrypt проходит доменно разделённый SHA-256, поэтому длинные и
  Unicode-пароли не обрезаются на 72-байтной границе bcrypt.
- Первый recovery key генерируется клиентом при signup; после recovery или
  ручной ротации новый 256-битный key генерирует сервер и возвращает один раз.
  В SQLite всегда хранится только bcrypt-хеш, а предыдущий key сразу перестаёт
  действовать. Параллельное повторное использование блокируется guarded UPDATE.
- Logout ротирует server secret, отзывает WS tickets и закрывает активные WS.
- Recovery, смена пароля и token secret записываются одним атомарным UPDATE;
  recovery и password change отзывают прежние access tokens, WS tickets и WS.
- Recovery key является дополнительным ключом восстановления и подтверждением
  удаления аккаунта; потерянный текущий key сервер повторно показать не может.
- `DELETE /account` одной SQLite-транзакцией удаляет authored chat, memberships,
  owned rooms и личные catalog references. У shared ingestion job requester
  анонимизируется в `NULL`; уникальные catalog metadata/jobs и физические assets
  удаляются, включая гонку с уже запущенным worker publish. Runtime profile cache,
  WS tickets и sockets также отзываются. Logs/backups требуют отдельной retention
  и erasure policy.
- Основной access token никогда не передаётся в WebSocket URL. Клиент сначала
  получает одноразовый ticket через `/auth/ws-ticket`.

Сгенерировать invite с 256 битами случайности можно локально на сервере:

```bash
node -e "console.log(require('crypto').randomBytes(32).toString('base64url'))"
```

Добавьте код в `RESONANSE_SIGNUP_INVITES` и перезапустите server. Список env
является source of truth для неиспользованных кодов: удалённый код при следующем
startup отключается. Погашенный код остаётся tombstone в SQLite и не оживает,
даже если его забыли убрать из env. Замена `RESONANSE_AUTH_ABUSE_SECRET`
инвалидирует все ранее импортированные invites и сбрасывает адресуемость старых
rate-limit buckets; такую ротацию нужно планировать как security event.

## WebSocket

WebSocket работает на том же адресе, что HTTP. При подключении обязательны
клиентские заголовки и query-параметр `ticket`.

Основные client → server события:

- `join` — вход в активную комнату с `roomId`, `userId` и опциональным паролем;
- `requestUploadToken` — выдача/ротация upload capability текущему лидеру;
- `play`, `pause`, `seek`, `track` — управление лидером;
- `transferLeadership` — явная передача текущим лидером участнику комнаты;
- `chat` — сообщение чата;
- `sync` — запрос актуального состояния;
- `ping`, `pong` — server-initiated RTT probe и heartbeat;
- `playlistEnded` — завершение комнаты лидером;
- `profileUpdate` — рассылка обновлённого профиля.

Основные server → client события:

- `joinAccepted`, `joinRejected`, `roomCredentials`;
- `roomState`, `sync`, `play`, `pause`, `seek`, `track`;
- `chat`, `chatHistory`, `profileUpdate`;
- `leaderChanged`, `roomClosed`, `shutdown`, `authRevoked`, `error`.

Room authorization и durable события работают write-before-publish: create/join,
explicit leadership, play/pause/seek/track и chat не подтверждаются и не меняют
runtime до успешной записи SQLite. Выход текущего лидера атомарно удаляет его
membership и назначает самого давно присутствующего участника. Если remove,
succession или deactivate нельзя надёжно записать, сервер закрывает runtime
комнаты с `reason: persistence_error` и блокирует повторный join к этому room ID
до рестарта, вместо продолжения с расходящимися памятью и БД. Обычная ошибка
control/chat возвращает `error.code = room_persistence_failed` без broadcast.

События каждого сокета и все room-bound операции разных сокетов проходят через
общую последовательную очередь комнаты. Поэтому persistence и broadcast для
`play/pause/seek/track`, чата, передачи лидерства, join и disconnect-cleanup
сохраняют порядок. Один пользователь может иметь несколько сокетов без
преждевременного удаления membership или передачи лидерства. Управляющие
события дополнительно используют версии состояния, трека и воспроизведения.
RTT измеряется через `performance.now()` отдельно для каждой WebSocket-сессии;
клиент только возвращает `probeId`, поэтому его wall-clock не влияет на sync.

## Медиа и ограничения

- Принимаются только MP3/WAV/OGG/M4A/FLAC с допустимым расширением, MIME и
  сигнатурой файла. После записи bounded FFprobe проверяет реальный container,
  единственную поддерживаемую audio stream, codec и длительность; обычное video
  отклоняется, embedded cover art допускается.
- Максимальный размер одного файла — 50 MiB.
- Обязателен корректный `Content-Length`; multipart envelope ограничен до записи.
- По умолчанию сохраняется не более 20 uploads на комнату.
- Общая квота uploads по умолчанию — 2 GiB.
- На комнату разрешена одна одновременная загрузка; глобальные байты
  резервируются до Multer write, partial-файлы удаляются при abort/reject.
- В комнатах разрешены только URL, выданные этим сервером; произвольные
  внешние и локальные URL отклоняются.
- Для путей используется `path.basename()`, orphan uploads очищаются при
  старте, истёкшие bearer media удаляются. Срок действия абсолютный: неизменяемый
  `expiresAt` по умолчанию наступает через 12 часов, а GET его не продлевает.
- Room и catalog downloads проходят общий origin egress admission: global и
  per-client concurrency, per-client/token/global bytes на окно. Разрешён один
  корректный Range; multi-range отклоняется. Aborted response освобождает slot,
  но зарезервированные bytes остаются учтёнными как защита от churn.

### SoundCloud-каталог

- `RESONANSE_CATALOG_ENABLED` — master switch. В production default false:
  worker не стартует, API отвечает `catalog_disabled`, catalog media закрыт.
- Public-web bootstrap доступен только при явном
  `SOUNDCLOUD_PUBLIC_WEB_ENABLED=true`. При заданных `SOUNDCLOUD_CLIENT_ID` и
  `SOUNDCLOUD_CLIENT_SECRET` используется официальный API.
- Опциональный `yt-dlp` используется только как fallback для resolve/playback
  публичного SoundCloud permalink. Поиск остаётся native provider flow. Адаптер
  запускает metadata-only `--dump-single-json --skip-download`, запрещает
  playlists/config/cookies/произвольные аргументы и принимает результат только
  при совпадающем numeric track ID и HTTPS media host из SoundCloud allowlist.
- `yt-dlp` не обходит preview-only/DRM: `SNIP` блокируется до fallback. Сам файл
  по-прежнему получает FFmpeg под существующими timeout/quota/staging/FFprobe
  границами; Android никогда не передаёт subprocess arguments.
- При первом Play сервер немедленно возвращает доступный SoundCloud stream и
  одновременно создаёт единственную фоновую ingestion-задачу для этого track ID.
- Worker получает поток от выбранного provider mode и принимает только HTTPS-хосты
  `soundcloud.com`/`sndcdn.com`; URL от клиента в downloader не передаются.
- Публичный catalog HTTP/job contract содержит только стабильные `code/message`.
  Raw provider/FFmpeg diagnostics проходят URL/secret/local-path redaction и
  сохраняются отдельно в `last_error_diagnostic`; API это поле не сериализует.
  Upgrade schema v4 уничтожает потенциально чувствительный pre-v4 `last_error`.
- Bundled binaries удалены. Оператор устанавливает и проверяет внешние FFmpeg и
  FFprobe из `PATH` либо задаёт абсолютные `FFMPEG_PATH`/`FFPROBE_PATH`. Worker
  создаёт MP3 CBR 320 kbps, записывает title/artist и по возможности обложку в ID3.
- Это маркировка формата серверной копии, а не доказательство качества исходного
  SoundCloud-потока. Анализ качества исходника отложен отдельным этапом.
- Сначала файл пишется в staging, затем проверяется FFprobe и атомарно
  публикуется под SHA-256-именем. Битый результат не попадает в каталог.
- Claim трека и постановка job выполняются в одной immediate transaction с
  per-user лимитами числа треков, logical bytes и активных jobs, а также общим
  queue cap. Параллельные запросы не обходят эти ограничения.
- До FFmpeg резервируется максимальный MP3 output и 8 MiB artwork, проверяются
  global catalog quota и свободное место filesystem. Worker остаётся
  последовательным, поэтому reservation не конкурирует внутри процесса.
- Удаление последней пользовательской ссылки удаляет metadata/job; физический
  content-addressed файл удаляется лишь без других ссылок. Startup GC чистит
  незавершённые metadata и orphan-файлы.
- Каталог физически отделён от `uploads/`: закрытие комнаты, TTL и очистка
  временных uploads не удаляют постоянные треки.

## Rate limiting

| Операция | Лимит |
|---|---:|
| Auth/profile/account | 20 запросов в минуту |
| Создание комнат | 5 за 15 минут |
| Список комнат | 30 в минуту |
| Upload | 10 в минуту |
| Catalog search | 60 в минуту |
| Catalog play/ingest | 12 в минуту |
| WebSocket события | 20 за 10 секунд |
| WebSocket join | 5 за 60 секунд |

## Данные

SQLite-файл по умолчанию: `server/resonanse.db`. Комнатные uploads:
`server/uploads/`. Постоянный каталог: `server/catalog-media/`. Пути
игнорируются Git. Для изоляции можно задать:

```powershell
$env:RESONANSE_DB_PATH = 'D:\data\resonanse.db'
$env:RESONANSE_UPLOADS_DIR = 'D:\data\resonanse-uploads'
$env:RESONANSE_CATALOG_MEDIA_DIR = 'D:\data\resonanse-catalog'
$env:RESONANSE_CATALOG_STAGING_DIR = 'D:\data\resonanse-catalog\.staging'
```

Runtime включает WAL, проверяемый SQLite profile и process ownership lock.
Production использует `synchronous=FULL`; каждое transaction connection получает
`foreign_keys=ON`, busy timeout и checkpoint policy. Второй server process с той
же БД отклоняется до migrations/startup mutations.

Тесты автоматически используют временные SQLite/uploads и не изменяют рабочие
локальные данные.

## Конфигурация

| Переменная | По умолчанию | Назначение |
|---|---:|---|
| `HTTP_PORT` | `4444` | HTTP и основной WebSocket-порт |
| `WS_PORT` | `HTTP_PORT` | Опциональный legacy WS-порт |
| `HOST` | dev `0.0.0.0`; prod `127.0.0.1` | Адрес прослушивания |
| `RESONANSE_DB_PATH` | `server/resonanse.db` | Путь SQLite |
| `RESONANSE_DB_LOCK_PATH` | `<DB>.lock` | Ownership lock одного process |
| `RESONANSE_DB_SYNCHRONOUS` | prod `FULL`, иначе `NORMAL` | `NORMAL`/`FULL`/`EXTRA`; prod запрещает `NORMAL` |
| `RESONANSE_DB_BUSY_TIMEOUT_MS` | `5000` | SQLite lock wait, 100–60000 ms |
| `RESONANSE_DB_WAL_AUTOCHECKPOINT_PAGES` | `1000` | Auto-checkpoint threshold |
| `RESONANSE_DB_JOURNAL_SIZE_LIMIT_BYTES` | `67108864` | Retained journal/WAL cap |
| `RESONANSE_DB_CHECKPOINT_INTERVAL_MS` | `300000` | Период `PASSIVE` checkpoint |
| `RESONANSE_BACKUP_DIR` | `server/backups` | Default output backup CLI |
| `RESONANSE_UPLOADS_DIR` | `server/uploads` | Каталог uploads |
| `MAX_UPLOAD_FILE_BYTES` | `52428800` | Максимальный размер одного файла |
| `MAX_UPLOAD_BODY_BYTES` | file limit + 1 MiB | Максимальный multipart envelope |
| `MAX_UPLOADS_PER_ROOM` | `20` | Файлов на комнату |
| `MAX_UPLOAD_STORAGE_BYTES` | `2147483648` | Общая квота uploads |
| `ROOM_AUDIO_PROBE_TIMEOUT_MS` | `15000` | Таймаут FFprobe одной room-загрузки |
| `MAX_ROOM_AUDIO_DURATION_MS` | `21600000` | Максимальная длительность, 6 часов |
| `MAX_CONCURRENT_ROOM_AUDIO_PROBES` | `2` | Параллельные FFprobe-процессы |
| `MEDIA_MAX_CONCURRENT` | `64` | Одновременные media responses глобально |
| `MEDIA_MAX_CONCURRENT_PER_CLIENT` | `4` | Одновременные responses на client IP |
| `MEDIA_MAX_BYTES_PER_CLIENT_WINDOW` | `536870912` | 512 MiB на client/window |
| `MEDIA_MAX_BYTES_PER_TOKEN_WINDOW` | `1073741824` | 1 GiB на room token/catalog track |
| `MEDIA_MAX_BYTES_GLOBAL_WINDOW` | `8589934592` | 8 GiB глобально/window |
| `MEDIA_EGRESS_WINDOW_MS` | `60000` | Размер budget window |
| `SYNC_BROADCAST_INTERVAL_MS` | `2000` | Периодическая sync-рассылка |
| `MAX_WS_CLIENTS` | `1000` | Общий лимит WS-клиентов |
| `RESONANSE_ALLOWED_ORIGINS` | пусто | Разрешённые origins через запятую |
| `RESONANSE_EDGE_SECRET` | пусто | Секрет reverse proxy → server; prod минимум 32 bytes |
| `TRUST_PROXY_HOPS` | dev `0`; prod строго `1` | Число доверенных proxy hops |
| `RESONANSE_PUBLIC_BASE_URL` | пусто | Pure canonical origin signed media URL; без path/query/hash |
| `RESONANSE_AUTH_ABUSE_SECRET` | dev встроенный; prod пусто | HMAC key persistent auth buckets/invites; prod минимум 32 bytes |
| `RESONANSE_MODERATION_TOKEN` | пусто | Operator moderation token; prod минимум 32 символа |
| `RESONANSE_POLICY_VERSION` | `2026-08-03` | Текущая версия consent; обязательна prod |
| `RESONANSE_GOVERNANCE_PUBLISHED` | dev `true`; prod `false` | Открывает governance documents/signup после approval |
| `RESONANSE_SIGNUP_MODE` | dev `public`; prod `disabled` | `public`, `invite`, `disabled`; prod `public` запрещён |
| `RESONANSE_SIGNUP_INVITES` | пусто | Одноразовые 24–256 char коды через запятую для `invite` mode |
| `RESONANSE_SIGNUP_INVITE_TTL_DAYS` | `30` | Срок импортированных invites, 1–365 дней |
| `RESONANSE_CATALOG_ENABLED` | dev `true`; prod `false` | Master switch catalog API/worker/media |
| `SOUNDCLOUD_CLIENT_ID` | пусто | Client ID зарегистрированного SoundCloud app |
| `SOUNDCLOUD_CLIENT_SECRET` | пусто | Client secret SoundCloud, только на сервере |
| `SOUNDCLOUD_PUBLIC_WEB_ENABLED` | dev `true`; test/prod `false` | Управление public-web bootstrap |
| `RESONANSE_YTDLP_ENABLED` | `false` | Включить внешний SoundCloud resolve/playback fallback |
| `YTDLP_PATH` | `yt-dlp` из `PATH` | Абсолютный путь к reviewed external executable |
| `YTDLP_TIMEOUT_MS` | `30000` | Таймаут одного metadata-only resolve, 5–120 секунд |
| `YTDLP_MAX_OUTPUT_BYTES` | `1048576` | Максимальный захватываемый JSON, 16 KiB–4 MiB |
| `YTDLP_IMPERSONATE` | пусто | Опционально `chrome`/`edge`/`firefox`/`safari`; требует совместимый curl_cffi |
| `RESONANSE_CATALOG_MEDIA_DIR` | `server/catalog-media` | Постоянные MP3 каталога |
| `RESONANSE_CATALOG_STAGING_DIR` | `.staging` внутри каталога | Временные файлы worker |
| `RESONANSE_CATALOG_MEDIA_SECRET` | случайный на старте | HMAC signed catalog URL; задать постоянно на VPS |
| `RESONANSE_CATALOG_MAX_STORAGE_BYTES` | `21474836480` | Общая квота постоянного каталога (20 GiB) |
| `RESONANSE_CATALOG_MAX_TRACKS_PER_USER` | `1000` | Треков в библиотеке аккаунта |
| `RESONANSE_CATALOG_MAX_LOGICAL_BYTES_PER_USER` | `5368709120` | Logical quota аккаунта (5 GiB) |
| `RESONANSE_CATALOG_MAX_ACTIVE_JOBS_PER_USER` | `10` | Активных jobs аккаунта |
| `RESONANSE_CATALOG_MAX_ACTIVE_JOBS` | `100` | Общий queued/processing cap |
| `RESONANSE_CATALOG_MIN_FREE_BYTES` | `536870912` | Свободный запас filesystem (512 MiB) |
| `CATALOG_MAX_FILE_BYTES` | `209715200` | Максимальный выходной файл |
| `CATALOG_DOWNLOAD_TIMEOUT_MS` | `600000` | Таймаут одной обработки |
| `FFMPEG_PATH` / `FFPROBE_PATH` | `ffmpeg` / `ffprobe` из `PATH` | Reviewed external binaries |

Проверенный локальный срез использует `yt-dlp 2026.07.04` и
`curl-cffi 0.15.0`. Для изолированной установки на сервере:

```bash
python3 -m venv /opt/resonanse/.venv-ytdlp
/opt/resonanse/.venv-ytdlp/bin/pip install \
  -r /opt/resonanse/server/tools/requirements-ytdlp.txt
/opt/resonanse/.venv-ytdlp/bin/yt-dlp --version
```

Затем задайте абсолютный `YTDLP_PATH`. `/status.catalog` отдельно сообщает
`ytDlpEnabled`, `ytDlpReady` и версию. Отсутствующий/несовместимый tool не ломает
native SoundCloud provider и не считается готовым fallback. `ytDlpReady=true`
подтверждает startup/version/impersonation checks, но не сетевую доступность
SoundCloud: на VPS отдельно выполните resolve/play smoke публичного трека.

В `NODE_ENV=production` сервер отказывается запускаться без
`RESONANSE_ALLOWED_ORIGINS`, edge/auth-abuse/moderation secrets минимум 32 bytes,
policy version и HTTPS `RESONANSE_PUBLIC_BASE_URL`; `HOST` обязан быть private/loopback, а
`TRUST_PROXY_HOPS` — ровно `1`. Proxy должен overwrite-ить XFF одним IP, задавать
HTTPS proto и удалять неоднозначные `Forwarded`/`X-Real-IP`; правило одинаково
для HTTP и WS. Reference: [`deploy/nginx-resonanse.conf.example`](deploy/nginx-resonanse.conf.example).
Media URL никогда не строится из client-controlled `Host`: production использует
только pure canonical `RESONANSE_PUBLIC_BASE_URL`, а dev/LAN — local address/port
принятого TCP socket. Public base с credentials/path/query/hash отклоняется при
старте.

## Backup и restore

SQLite-only online backup безопасен при работающем сервере:

```powershell
npm run db:backup -- --output D:\backups\resonanse.sqlite3
npm run db:verify -- --backup D:\backups\resonanse.sqlite3
```

Полный SQLite + media bundle требует остановить сервер; команда удерживает тот
же process lock на всём протяжении копирования:

```powershell
npm run db:backup -- --output D:\backups\resonanse-full.sqlite3 --include-media
npm run db:verify -- --backup D:\backups\resonanse-full.sqlite3 --media
```

Restore отказывается работать при живом lock, требует checksum manifest и явный
`--force`; прежние DB/WAL/SHM сохраняются как `pre-restore`:

```powershell
npm run db:restore -- --backup D:\backups\resonanse-full.sqlite3 --force
```

Полный порядок, media restore verification, POSIX/Windows permissions,
retention и disaster-recovery checklist: [BACKUP_RESTORE.md](BACKUP_RESTORE.md).

## Проверки

```bash
npm run lint
npm test -- --runInBand
npm audit --audit-level=high
npm run licenses:report
npm run release:gate
```

Текущее состояние на 5 августа 2026 года: 178/178 тестов в 23 suites; coverage
81,14% lines / 65,83% branches / 85,89% functions; `npm audit --audit-level=high`
сообщает 0 известных уязвимостей. License inventory содержит 557 package records,
из которых metadata двух пакетов требует ручного уточнения. Интеграционные тесты покрывают legacy upgrade,
concurrent create/join, guest-first leadership, несколько лидерских sockets,
WS admission/protocol violations, multipart/quota/abort races и принудительные
SQLite failures в create/join/control/chat/disconnect/succession/deactivation,
persistent hashed auth throttling и atomic one-time invite redemption.
Дополнительные tests проверяют WAL/PRAGMA profile, живой второй process, stale
lock recovery, online backup во время writes, media bundle/checksums, corrupt
artifact rejection, restore с сохранением предыдущей базы, schema v6 governance,
moderation/block/report/suspension, structured logs и protocol contracts.

`npm run release:gate` без environment сейчас **должен падать**: formal approval
JSON имеют `PENDING`. Это сохранённый fail-closed strict mode.

Для неофициального owner-risk release используется только явный режим:

```bash
RESONANSE_RELEASE_RISK_MODE=owner_accepted \
RESONANSE_CATALOG_RELEASE_ENABLED=true \
  npm run release:gate
```

Он валидирует `docs/release/OWNER_RISK_ACCEPTANCE.json` и проходит с warning.
Это не присваивает governance/content records статус `APPROVED`.

Лицензия проекта пока не выбрана; это отдельное решение владельца проекта.
