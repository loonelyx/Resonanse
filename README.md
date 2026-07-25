# Resonanse

Resonanse — экспериментальное кроссплатформенное приложение для совместного прослушивания локальной музыки в синхронизированных комнатах. Flutter-клиент объединяет локальную библиотеку, аудиоплеер, профиль, комнаты и чат; Node.js-сервер управляет комнатами, синхронизацией, загрузкой треков и хранением состояния в SQLite.

> Проект находится в разработке и сейчас поддерживается нерегулярно. Перед публичным развёртыванием изучите раздел «Ограничения и безопасность».

## Возможности

- локальная музыкальная библиотека и воспроизведение через `just_audio`;
- публичные и защищённые паролем комнаты до 4 участников;
- лидер комнаты управляет треком, воспроизведением, паузой и перемоткой;
- синхронизация позиции с учётом RTT и периодической коррекцией состояния;
- WebSocket-чат с историей последних сообщений;
- загрузка аудиофайла лидером комнаты и временные ссылки на медиа;
- Flutter-платформы: Android, iOS, Windows, macOS и Linux;
- CI-сборки Android и iOS через Codemagic.

## Архитектура

```text
Flutter client
  ├─ local library / just_audio
  ├─ HTTP API ───────────────┐
  └─ WebSocket + WS ticket ──┤
                             ▼
                    Node.js / Express / ws
                      ├─ rooms and sync state
                      ├─ uploads and media tokens
                      └─ SQLite persistence
```

Сервер использует собственные подписанные HMAC-SHA256 access-токены, а не JWT. Для WebSocket клиент сначала получает одноразовый ticket с коротким сроком действия, поэтому основной access-токен не передаётся в URL соединения.

## Структура

```text
lib/
  app/                 приложение, навигация и тема
  core/audio/          аудиоплеер
  core/utils/          API, конфигурация, auth и служебные сервисы
  core/validation/     клиентская валидация
  features/library/    локальная библиотека
  features/profile/    профиль
  features/rooms/      комнаты, чат и синхронизация
  shared/widgets/      общие UI-компоненты
server/
  index.js             HTTP и WebSocket сервер
  auth.js              HMAC-токены
  database.js          SQLite и миграции схемы
  security.js          bcrypt и rate limiting
  sync.js              RTT и расчёт состояния воспроизведения
  validation.js        серверная валидация
  tests/               Jest-тесты
test/                  Flutter-тесты
third_party/           локально переопределённые зависимости
```

## Требования

- Flutter SDK с Dart `>=3.9.2 <4.0.0`;
- Node.js 18+ и npm;
- Rust toolchain для Flutter-компонентов, использующих `flutter_rust_bridge`;
- Android Studio/SDK, Xcode или desktop toolchain — в зависимости от целевой платформы.

## Локальный запуск

```bash
git clone https://github.com/loonelyx/Resonanse.git
cd Resonanse

flutter pub get

cd server
npm ci
npm start
```

В другом терминале из корня проекта:

```bash
flutter run
```

В debug/profile клиент перебирает локальные адреса сервера, включая Android Emulator и локальную `/24` сеть. В release этот поиск полностью отключён: production-сборка требует явный `API_BASE_URL`. Для предсказуемого локального запуска адреса можно задать явно:

```bash
flutter run \
  --dart-define=API_BASE_URL=http://127.0.0.1:444 \
  --dart-define=WS_URL=ws://127.0.0.1:444
```

Для production используйте только HTTPS/WSS:

```bash
flutter build apk --release \
  --dart-define=API_BASE_URL=https://api.example.com \
  --dart-define=WS_URL=wss://api.example.com
```

## Конфигурация сервера

| Переменная | Назначение | По умолчанию |
|---|---|---|
| `HTTP_PORT` | HTTP и основной WebSocket-порт | `444` |
| `WS_PORT` | дополнительный legacy WebSocket-порт | значение `HTTP_PORT` |
| `HOST` | адрес прослушивания | `0.0.0.0` |
| `RESONANSE_EDGE_SECRET` | секрет между доверенным proxy и сервером | пусто |
| `RESONANSE_ALLOWED_ORIGINS` | CORS origins через запятую | пусто в development; обязательно в production |
| `TRUST_PROXY_HOPS` | число доверенных proxy hops | `0` |
| `SYNC_BROADCAST_INTERVAL_MS` | период синхронизации комнат | `2000` |
| `MIN_SUPPORTED_PROTOCOL_VERSION` | минимальная версия протокола | `1` |
| `LATEST_APP_BUILD` | актуальная версия приложения | `1.0.0+1` |
| `RESONANSE_UPDATE_URL` | ссылка на обновление | пусто |

Пример PowerShell:

```powershell
$env:HTTP_PORT = '444'
$env:RESONANSE_ALLOWED_ORIGINS = 'https://example.com'
$env:RESONANSE_EDGE_SECRET = 'replace-with-a-random-secret'
npm start
```

## HTTP API

Все запросы после edge-проверки должны передавать заголовки `x-resonanse-client: Resonanse` и `x-resonanse-protocol: 1`. Защищённые маршруты также требуют `Authorization: Bearer <token>`.

| Метод | Маршрут | Авторизация | Назначение |
|---|---|---:|---|
| `GET` | `/status` | нет | статус и версия протокола |
| `POST` | `/auth/register` | условно | создание аккаунта или вход с ключом владения |
| `POST` | `/auth/refresh` | да | проверка и обновление access-токена |
| `POST` | `/auth/ws-ticket` | да | одноразовый ticket для WebSocket |
| `GET` | `/rooms` | да | активные комнаты |
| `POST` | `/rooms` | да | создание комнаты |
| `POST` | `/upload` | upload ticket | загрузка аудио лидером комнаты |
| `GET` | `/media/:token/:filename` | media token | временная выдача загруженного файла |

При первом входе клиент создаёт случайный ключ владения аккаунтом. Сервер хранит только его bcrypt-хеш. Старые записи без такого хеша мигрируются только при предъявлении ранее выданного валидного access-токена.

## Проверки

```bash
# Flutter
flutter analyze
flutter test

# Server
cd server
npm test -- --runInBand
```

Текущий серверный набор включает тесты auth, validation, sync, security и SQLite-регистрации.

## Ограничения и безопасность

- Проект не проходил независимый security-аудит.
- Access-токен и ключ владения на клиенте пока хранятся в `SharedPreferences`. Для production их следует перенести в Keychain/Keystore, например через `flutter_secure_storage`.
- В `NODE_ENV=production` сервер не запускается без `RESONANSE_ALLOWED_ORIGINS` и `RESONANSE_EDGE_SECRET`.
- `RESONANSE_EDGE_SECRET` необязателен локально, но рекомендуется при публикации сервера за reverse proxy.
- Автопоиск сервера сканирует локальную `/24` сеть только в debug/profile и никогда не запускается в release.
- Web пока не поддерживается: клиент использует нативные файловые и аудио API через `dart:io`.
- SQLite-файл, загруженные треки и серверные логи не должны попадать в Git.
- Клиентские заголовки и версия протокола являются проверкой совместимости, а не самостоятельной аутентификацией.

## CI

`codemagic.yaml` содержит Android- и iOS-workflow: установка Rust, получение Flutter-зависимостей и release-сборка. Production URL API/WS необходимо добавить в параметры сборки или окружение CI перед публикацией.

## Лицензия

Отдельный файл лицензии пока не добавлен. До его появления стандартные права на исходный код сохраняются за автором.
