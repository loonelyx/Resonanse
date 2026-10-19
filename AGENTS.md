# AGENTS.md — Руководство для разработчиков Resonanse

## Команды для проверки

```bash
# Flutter
flutter analyze          # Проверка кода
flutter test             # Запуск всех тестов (314 тестов, 54 файла на 2026-08-29)
flutter test --coverage  # Полный Flutter coverage

# Server
cd server
npm run lint             # ESLint
npm test -- --runInBand  # Запуск всех тестов (222 теста, 26 suites на 2026-08-29)
npm run licenses:report  # Machine-readable Node license inventory
npm run release:gate     # Strict gate: PENDING должен падать
RESONANSE_RELEASE_RISK_MODE=owner_accepted RESONANSE_CATALOG_RELEASE_ENABLED=true npm run release:gate
npm start                # Запуск сервера

# Контейнерный вариант того же базлайна (origin + один фронт + SQLite в volume):
cp docker/resonanse.env.example docker/resonanse.env && cp docker/compose.env.example .env
docker compose build
docker compose --profile proxy up -d
# docker-compose.yml, docker/*.Dockerfile; топология, edge-заголовки и отладка —
# docs/runbooks/DOCKER_DEPLOYMENT.md. Сервер в production принимает только private/
# loopback HOST и отвечает 404 на запросы без заголовков фронта (в том числе на
# /health/live) — healthcheck в образе их передаёт.

# SQLite operations (из server/)
npm run db:backup -- --output <backup.sqlite3>
npm run db:verify -- --backup <backup.sqlite3>
npm run db:restore -- --backup <backup.sqlite3> --force

# Локальный запуск
flutter pub get
cd server && npm ci && npm start
# В другом терминале:
flutter run --dart-define=API_BASE_URL=http://127.0.0.1:4444 --dart-define=WS_URL=ws://127.0.0.1:4444

# Скачивание каталога (ingest) требует ffmpeg/ffprobe вне repo:
# укажите FFMPEG_PATH/FFPROBE_PATH или положите бинарники в PATH.
# Проверка всей цепочки SoundCloud (поиск -> play -> ingest -> library):
#   cd server && node scripts/catalog-live-smoke.js http://127.0.0.1:4444

# Profile APK для реального Android-телефона (подставить LAN IPv4 компьютера).
# Прямой SoundCloud включён всегда (const в catalog_service.dart); dart-define
# больше не нужен и оставлен здесь только для совместимости окружения.
flutter build apk --profile --target-platform android-arm,android-arm64,android-x64 --dart-define=API_BASE_URL=http://192.168.0.13:4444 --dart-define=WS_URL=ws://192.168.0.13:4444

# Логика воспроизведения каталога (владельческая модель):
#   сервер доступен  -> сначала проверить каталог сервера; трек есть = играть
#                       управляемую копию с сервера; нет = прямой SoundCloud
#                       (и best-effort копия в каталог сервера на будущее)
#   сервер недоступен -> прямой SoundCloud безусловно, ничего никуда не пишется
#
# Перенос из Яндекс Музыки (кнопка в библиотеке): YandexPlaylistClient читает
# публичный плейлист (flight-пейлоад страницы) и трек-страницы (og:meta),
# YandexPlaylistImporter матчит каждый трек через SoundCloud-поиск и парсер
# метаданных; найденное попадает в «Избранные», обложки — в artwork cache.
# Матчинг 3-проходный (артист+название → только название → только артист),
# нормализованный (регистр/пунктуация/ё), 12/6 параллелизма — полный плейлист
# 1138 треков ≈ 2.5 минуты. VK/Spotify — следующий этап.
#
# Скелетоны/загрузка (правило владельца): шиммер-скелетон ТОЛЬКО там, где
# структура гарантирована (библиотека, профиль). Где количество контента
# неизвестно (поиск, комнаты, скан) — обычный кружочек-спиннер, никаких
# обещающих блоков.
```

## Структура проекта

```
lib/
├── app/                    # Точка входа, тема, навигация
├── core/
│   ├── audio/              # Аудиоплеер (just_audio)
│   └── utils/              # API клиент, auth, конфигурация
├── features/
│   ├── library/            # Локальная музыкальная библиотека
│   ├── auth/               # Регистрация и вход
│   ├── profile/            # Профиль пользователя
│   └── rooms/              # Комнаты, чат, синхронизация
└── shared/widgets/         # UI-компоненты
server/
├── index.js              # HTTP API + WebSocket
├── auth.js               # HMAC-SHA256 аутентификация
├── auth_abuse.js         # Persistent auth limits и signup mode policy
├── security.js           # bcrypt, rate limiting
├── sync.js               # RTT, синхронизация позиции
├── media_probe.js        # Bounded FFprobe-проверка room uploads
├── media_egress.js       # Origin concurrency/range/byte-budget admission
├── media_origin.js       # Canonical public/LAN media origin без Host trust
├── proxy_security.js     # Production bind/proxy/XFF/edge admission
├── validation.js         # Валидация входных данных
├── database.js           # SQLite
├── database_lock.js      # Single-process ownership lock
├── sqlite_maintenance.js # WAL profile, backup/verify/restore
├── structured_logger.js # Redacted JSONL logs/request IDs
├── BACKUP_RESTORE.md     # Operator disaster-recovery runbook
├── PRODUCTION_RUNBOOK.md # Deployment, monitoring и rollback
├── catalog/              # SoundCloud, ingest, FFmpeg и media storage
├── tools/                # Pinned external yt-dlp Python requirements
└── tests/                # Jest тесты
docker/
├── server.Dockerfile   # API: node:20 + ffmpeg/ffprobe + yt-dlp в закреплённом venv
├── web.Dockerfile      # Flutter Web (SDK pinned) → статика за nginx
├── web.nginx.conf      # раздача бандла внутри сети compose
├── Caddyfile.example   # TLS, edge-secret, одиночный hop
├── resonanse.env.example  # секреты и адреса приложения → docker/resonanse.env (не коммитится)
└── compose.env.example    # переменные compose → .env (не коммитится)
```

## Конвенции кода

### Dart (Flutter)
- Следовать [Dart style guide](https://dart.dev/guides/language/effective-dart)
- Использовать `flutter_lints` (уже настроено в `analysis_options.yaml`)
- `ChangeNotifier` + `provider` для управления состоянием
- `SharedPreferences` для простых данных, `SecureStorage` для секретов

### JavaScript (Server)
- CommonJS модули (`require/module.exports`)
- Express middleware для HTTP
- `ws` для WebSocket
- Использовать параметризованные запросы для SQLite (все `?` placeholders)

## Безопасность

- **Никогда** не передавать access-токен в WebSocket URL (использовать WS ticket)
- **Всегда** валидировать входные данные на сервере
- **Только** managed media URLs для треков (проверка `isManagedMediaUrl`)
- **Всегда** использовать `path.basename()` для путей файлов
- `yt-dlp` работает только server-side: не принимать URL вне SoundCloud allowlist
  и никогда не передавать client-provided CLI arguments/cookies/config
- **Production:** обязательны `RESONANSE_ALLOWED_ORIGINS`, `RESONANSE_EDGE_SECRET`
  HTTPS `RESONANSE_PUBLIC_BASE_URL`, `RESONANSE_AUTH_ABUSE_SECRET`,
  `RESONANSE_MODERATION_TOKEN`, `RESONANSE_POLICY_VERSION`, при включённом
  каталоге — `RESONANSE_CATALOG_MEDIA_SECRET` (≥ 32 символов; без него сервер
  не стартует, иначе подписанные `/catalog/media` и `/catalog/audio` URL
  умирали бы при каждом рестарте) и осознанный выбор signup mode (`disabled`
  или `public`)
- Не считать CORS, client/protocol headers или скрытый домен самостоятельной
  аутентификацией
- Не копировать live `.db` обычным copy: использовать SQLite backup CLI. Полный
  SQLite + media bundle требует остановленного server и `--include-media`
- Не удалять/обходить `<DB>.lock`; второй process с общей SQLite не поддержан
- R8/minify включён для release. Локально проверено: `assembleRelease` проходит,
  `build/app/outputs/mapping/release/mapping.txt` появляется, `apksigner`
  подтверждает pinned fingerprint. **Зелёный Gradle не доказывает работу R8** —
  reflection ломается в рантайме, поэтому каждый release-APK обязан быть
  запущен на реальном устройстве до раздачи
- Скелетоны загрузки не имеют права обещать количество элементов, которого
  загрузчик ещё не видел (треки в секции, комнаты, результаты поиска). Нейтральный
  блок на панель — можно; N фейковых строк, растворяющихся в «ничего нет», — нет
- 68/70 пунктов `AUDIT.md` технически исправлены. Риски P2-27/P2-28 приняты
  владельцем, но не имеют статуса legal/governance `APPROVED`
- Strict release gate намеренно падает при `PENDING`; owner-risk mode допустим
  только с explicit env и `docs/release/OWNER_RISK_ACCEPTANCE.json`
- Production schema — v7; единственный источник версии —
  `server/schema_version.js`, его импортируют и `database.js`, и
  `scripts/sqlite-admin.js`. Не дублировать константу: расхождение ломает все
  три backup/restore-команды и не ловится CI без `tests/sqlite_admin_cli.test.js`
- Коды восстановления и приглашений удалены из продукта. Не возвращать
  `/auth/recover`, `/auth/recovery-key`, `ownershipKey`, `inviteCode` и
  `signup_invites`: миграция v7 дропает их хранение, единственный способ
  восстановить доступ — пароль аккаунта
- Постоянный Android key хранится вне repo; порядок, fingerprint и backup caveat:
  `docs/release/ANDROID_SIGNING.md`. Никогда не заменять ключ между обновлениями
- До direct APK release обязательны real-device soak, live operations drill,
  реальный HTTPS/WSS endpoint, проверка upgrade/rollback и security review

## Полный аудит

См. [AUDIT.md](./AUDIT.md) для полного аудита проекта.
