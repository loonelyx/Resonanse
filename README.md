# Resonanse

Flutter приложение для синхронного прослушивания музыки в комнатах с чатом.

## Возможности

- Создание и присоединение к комнатам для совместного прослушивания
- Синхронное воспроизведение музыки между всеми участниками
- Чат с поддержкой никнеймов
- Загрузка собственных треков
- Фоновое воспроизведение на Android и iOS
- Система никнеймов с сохранением в localStorage

## Структура проекта

```
Resonanse/
├── lib/                  # Flutter приложение
│   ├── main.dart        # Основной код приложения
│   └── app_theme.dart   # Тема приложения
├── server/              # Node.js сервер
│   ├── index.js         # Серверная логика
│   └── package.json     # Зависимости сервера
├── android/             # Нативная часть Android
├── ios/                 # Нативная часть iOS
├── assets/              # Ресурсы (иконки, шрифты)
└── pubspec.yaml         # Зависимости Flutter
```

## Запуск проекта

### Требования

- Flutter SDK (>=3.3.0)
- Node.js (для сервера)
- Android Studio / Xcode (для сборки под соответствующие платформы)

### Запуск сервера

```bash
cd server
npm install
node index.js
```

Сервер запустится на:
- HTTP API: `http://localhost:3000`
- WebSocket: `ws://localhost:8080`

### Запуск приложения

```bash
flutter pub get
flutter run
```

Для iOS дополнительно установите CocoaPods зависимости:

```bash
cd ios
pod install
cd ..
flutter run
```

## Сборка

### Android

```bash
flutter build apk --release
```

APK будет в `build/app/outputs/flutter-apk/app-release.apk`

### iOS

```bash
flutter build ios --release --no-codesign
```

## Фоновое воспроизведение

- **Android**: Настроено через `just_audio_background` с уведомлениями
- **iOS**: Настроено через `UIBackgroundModes` в Info.plist, управление доступно в Control Center

## API сервера

### HTTP

- `GET /rooms` - Список активных комнат
- `POST /rooms` - Создать комнату (body: `{ownerId, name, isPrivate, password, slowModeSeconds}`)
- `POST /upload` - Загрузить аудиофайл

### WebSocket

**Клиент → Сервер:**
- `{type: "join", roomId, userId, nickname}` - Присоединиться к комнате
- `{type: "play", trackUrl}` - Начать воспроизведение
- `{type: "pause"}` - Поставить на паузу
- `{type: "chat", text, userId, nickname}` - Отправить сообщение
- `{type: "track", trackUrl}` - Сменить трек
- `{type: "sync"}` - Запросить синхронизацию
- `{type: "pong"}` - Ответ на ping

**Сервер → Клиент:**
- `{type: "play", trackUrl}` - Начать воспроизведение
- `{type: "pause"}` - Пауза
- `{type: "chat", text, userId, nickname, timestamp}` - Сообщение в чате
- `{type: "sync", state}` - Состояние комнаты
- `{type: "roomState", users, leaderId}` - Список участников
- `{type: "track", trackUrl, userId}` - Новый трек
- `{type: "ping"}` - Heartbeat

## Конфигурация

### Изменение адреса сервера

В `lib/main.dart` измените:

```dart
const List<String> _defaultLanHosts = <String>[
  '192.168.0.13',  // Ваш IP
  '192.168.0.10',
];
```

Или используйте переменные окружения при сборке:

```bash
flutter build apk --dart-define=API_BASE_URL=http://your-server:3000 --dart-define=WS_URL=ws://your-server:8080
```

## Разработка

### Структура кода

- `NicknameGate` - Проверка наличия никнейма при запуске
- `NicknameSetupScreen` - Экран выбора никнейма
- `HomeScreen` - Список комнат
- `RoomScreen` - Экран комнаты с плеером и чатом

### Зависимости

- `just_audio` - Аудио плеер
- `just_audio_background` - Фоновое воспроизведение
- `web_socket_channel` - WebSocket клиент
- `shared_preferences` - Хранение никнейма
- `http` - HTTP запросы
- `file_selector` - Выбор файлов
- `flutter_svg` - SVG иконки

## Лицензия

Проект создан для образовательных целей.
