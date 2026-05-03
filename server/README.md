# Resonanse Server

Node.js сервер для синхронного прослушивания музыки в комнатах с чатом.

## Возможности

- **Персистентность**: SQLite база данных для сохранения комнат, участников и истории чата
- **Безопасность**: 
  - Bcrypt хеширование паролей для приватных комнат
  - Rate limiting для защиты от спама
  - Валидация паролей (минимум 4 символа)
- **Синхронизация**: Компенсация сетевой задержки (RTT measurement)
- **WebSocket**: Real-time коммуникация с heartbeat мониторингом
- **История чата**: Сохранение последних 100 сообщений на комнату

## Установка

```bash
npm install
```

## Зависимости

- `express` - HTTP сервер
- `ws` - WebSocket сервер
- `sqlite3` - База данных
- `bcrypt` - Хеширование паролей
- `express-rate-limit` - Rate limiting
- `multer` - Загрузка файлов
- `cors` - CORS поддержка

## Запуск

```bash
npm start
```

Сервер запустится на:
- HTTP API: `http://0.0.0.0:3000`
- WebSocket: `ws://0.0.0.0:8080`

## База данных

SQLite база создаётся автоматически при первом запуске: `resonanse.db`

### Схема

**rooms** - Комнаты
- `room_id` (TEXT, PK) - ID комнаты
- `name` (TEXT) - Название
- `owner_id` (TEXT) - ID владельца
- `is_private` (INTEGER) - Приватная комната (0/1)
- `password_hash` (TEXT) - Хеш пароля
- `slow_mode_seconds` (INTEGER) - Медленный режим
- `current_track` (TEXT) - Текущий трек
- `is_playing` (INTEGER) - Воспроизводится (0/1)
- `position` (INTEGER) - Позиция воспроизведения (мс)
- `last_started_at` (INTEGER) - Время начала воспроизведения
- `leader_id` (TEXT) - ID лидера комнаты
- `created_at` (TEXT) - Дата создания
- `updated_at` (TEXT) - Дата обновления
- `is_active` (INTEGER) - Активна (0/1)

**room_participants** - Участники комнат
- `id` (INTEGER, PK, AUTOINCREMENT)
- `room_id` (TEXT, FK) - ID комнаты
- `user_id` (TEXT) - ID пользователя
- `username` (TEXT) - Username
- `nickname` (TEXT) - Никнейм
- `joined_at` (TEXT) - Время присоединения
- `last_seen_at` (TEXT) - Последняя активность

**chat_messages** - Сообщения чата
- `id` (INTEGER, PK, AUTOINCREMENT)
- `room_id` (TEXT, FK) - ID комнаты
- `user_id` (TEXT) - ID пользователя
- `username` (TEXT) - Username
- `nickname` (TEXT) - Никнейм
- `text` (TEXT) - Текст сообщения
- `timestamp` (TEXT) - Время отправки

## HTTP API

### GET /rooms
Получить список активных комнат.

**Rate limit**: 30 запросов/минуту

**Response**:
```json
{
  "rooms": [
    {
      "id": "room_1234567890",
      "name": "Моя комната",
      "participantsCount": 2,
      "maxParticipants": 4,
      "isPrivate": false,
      "currentTrack": "song.mp3"
    }
  ]
}
```

### POST /rooms
Создать новую комнату.

**Rate limit**: 5 комнат/15 минут

**Request**:
```json
{
  "ownerId": "user123",
  "name": "Название комнаты",
  "isPrivate": false,
  "password": "secret123",
  "slowModeSeconds": 10
}
```

**Response**:
```json
{
  "roomId": "room_1234567890",
  "name": "Название комнаты"
}
```

**Errors**:
- `409` - У пользователя уже есть активная комната
- `400` - Невалидный пароль (для приватных комнат)

### POST /upload
Загрузить аудиофайл.

**Rate limit**: 10 загрузок/минуту

**Request**: `multipart/form-data` с полем `file`

**Response**:
```json
{
  "url": "http://localhost:3000/uploads/1234567890-abc123.mp3",
  "filename": "1234567890-abc123.mp3",
  "size": 5242880
}
```

## WebSocket Protocol

### Client → Server

**join** - Присоединиться к комнате
```json
{
  "type": "join",
  "roomId": "room_123",
  "userId": "user_456",
  "username": "testuser",
  "nickname": "Test User",
  "password": "secret123"
}
```

**play** - Начать воспроизведение
```json
{
  "type": "play",
  "trackUrl": "http://example.com/song.mp3"
}
```

**pause** - Поставить на паузу
```json
{
  "type": "pause"
}
```

**chat** - Отправить сообщение
```json
{
  "type": "chat",
  "text": "Hello!",
  "userId": "user_456",
  "username": "testuser",
  "nickname": "Test User"
}
```

**track** - Сменить трек
```json
{
  "type": "track",
  "trackUrl": "http://example.com/song2.mp3"
}
```

**sync** - Запросить синхронизацию
```json
{
  "type": "sync"
}
```

**ping** - Измерить RTT
```json
{
  "type": "ping",
  "clientTimestamp": 1234567890
}
```

**pong** - Ответ на heartbeat
```json
{
  "type": "pong"
}
```

### Server → Client

**sync** - Состояние комнаты
```json
{
  "type": "sync",
  "state": {
    "isPlaying": true,
    "currentTrack": "song.mp3",
    "position": 45000,
    "leaderId": "user_123"
  },
  "serverTime": 1234567890,
  "rtt": 50
}
```

**play** - Начать воспроизведение
```json
{
  "type": "play",
  "trackUrl": "http://example.com/song.mp3"
}
```

**pause** - Пауза
```json
{
  "type": "pause"
}
```

**chat** - Сообщение в чате
```json
{
  "type": "chat",
  "text": "Hello!",
  "userId": "user_456",
  "username": "testuser",
  "nickname": "Test User",
  "timestamp": "2026-05-03T11:23:51.509Z"
}
```

**chatHistory** - История чата (при присоединении)
```json
{
  "type": "chatHistory",
  "messages": [
    {
      "user_id": "user_456",
      "username": "testuser",
      "nickname": "Test User",
      "text": "Hello!",
      "timestamp": "2026-05-03T11:23:51.509Z"
    }
  ]
}
```

**roomState** - Список участников
```json
{
  "type": "roomState",
  "users": ["user_123", "user_456"],
  "usersWithProfiles": [
    {
      "userId": "user_123",
      "username": "admin",
      "nickname": "Admin"
    }
  ],
  "leaderId": "user_123"
}
```

**track** - Новый трек
```json
{
  "type": "track",
  "trackUrl": "http://example.com/song2.mp3",
  "userId": "user_123"
}
```

**joinRejected** - Отказ в присоединении
```json
{
  "type": "joinRejected",
  "reason": "room_full" | "invalid_password" | "already_in_room" | "room_not_found"
}
```

**roomClosed** - Комната закрыта
```json
{
  "type": "roomClosed",
  "reason": "leader_left" | "empty" | "playlist_ended"
}
```

**pong** - Ответ на ping (RTT measurement)
```json
{
  "type": "pong",
  "serverTimestamp": 1234567890,
  "rtt": 50
}
```

**ping** - Heartbeat (каждые 30 секунд)
```json
{
  "type": "ping"
}
```

**error** - Ошибка (например, rate limit)
```json
{
  "type": "error",
  "message": "Слишком много сообщений. Подождите немного."
}
```

## Rate Limiting

### HTTP
- **GET /rooms**: 30 запросов/минуту
- **POST /rooms**: 5 комнат/15 минут
- **POST /upload**: 10 загрузок/минуту

### WebSocket
- **Сообщения**: 20 сообщений/10 секунд на пользователя

## Безопасность

### Пароли
- Минимум 4 символа
- Максимум 128 символов
- Хеширование через bcrypt (10 раундов)

### Приватные комнаты
- Требуют пароль при создании
- Проверка пароля при присоединении
- Хеш пароля хранится в БД

## Heartbeat

- Сервер отправляет `ping` каждые 30 секунд
- Клиент должен ответить `pong`
- Отключение при отсутствии активности > 60 секунд

## Синхронизация

### RTT Measurement
1. Клиент отправляет `ping` с `clientTimestamp`
2. Сервер отвечает `pong` с `serverTimestamp` и вычисленным `rtt`
3. RTT используется для компенсации задержки при синхронизации

### Position Compensation
При отправке `sync` сервер:
1. Вычисляет текущую позицию воспроизведения
2. Добавляет половину RTT для компенсации задержки
3. Отправляет скомпенсированную позицию клиенту

## Очистка

- **Старые комнаты**: Удаляются неактивные комнаты старше 7 дней (каждые 24 часа)
- **RTT данные**: Удаляются данные старше 5 минут (каждые 60 секунд)
- **Rate limit**: Очистка старых записей (каждые 30 секунд)

## Логирование

Все события логируются с timestamp:
- `[2026-05-03T11:23:51.509Z] EVENT | details`

События:
- `ROOM created` - Создание комнаты
- `ROOM removed` - Удаление комнаты
- `WS connected` - WebSocket подключение
- `WS disconnected` - WebSocket отключение
- `WS join` - Присоединение к комнате
- `WS play` - Воспроизведение
- `WS pause` - Пауза
- `WS chat` - Сообщение в чате
- `WS timeout terminate` - Таймаут соединения
- `HTTP /rooms` - Запрос списка комнат
- `HTTP /upload` - Загрузка файла

## Разработка

### Структура файлов

```
server/
├── index.js          # Основной сервер
├── database.js       # SQLite модуль
├── security.js       # Безопасность и rate limiting
├── sync.js           # Синхронизация и RTT
├── package.json      # Зависимости
├── resonanse.db      # База данных (создаётся автоматически)
└── uploads/          # Загруженные файлы
```

### Добавление новых функций

1. **Новый тип сообщения WebSocket**: Добавить обработчик в `index.js` в блоке `ws.on('message')`
2. **Новый HTTP endpoint**: Добавить route в `index.js` с соответствующим rate limiter
3. **Новая таблица БД**: Добавить схему в `database.js` в функции `initDatabase()`

## Лицензия

Проект создан для образовательных целей.
