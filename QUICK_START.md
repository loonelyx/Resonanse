# 🚀 Быстрый старт: Что делать прямо сейчас

**Дата:** 3 мая 2026  
**Цель:** Начать улучшение проекта с самых важных задач

---

## ⚡ Первые 5 задач (можно сделать сегодня)

### 1. Увеличить Heartbeat timeout (15 минут) ⚡

**Файл:** `lib/features/rooms/room_controller.dart`

**Найти:**
```dart
const Duration(seconds: 65)
```

**Заменить на:**
```dart
const Duration(seconds: 120)
```

**Зачем:** 65 секунд слишком мало для нестабильного интернета.

---

### 2. Ограничение на количество комнат (30 минут) 🔧

**Файл:** `server/index.js`

**Добавить в начало файла:**
```javascript
const MAX_TOTAL_ROOMS = 100;
```

**В функции создания комнаты (POST /rooms) добавить проверку:**
```javascript
app.post('/rooms', security.createRoomLimiter, async (req, res) => {
  // Проверка лимита
  const activeRoomCount = Object.keys(rooms).length;
  if (activeRoomCount >= MAX_TOTAL_ROOMS) {
    return res.status(503).json({ 
      error: 'Сервер перегружен. Попробуйте позже.' 
    });
  }
  
  // ... остальной код
});
```

**Зачем:** Защита от перегрузки сервера.

---

### 3. Валидация размера сообщений в чате (1 час) 🔧

**Файл:** `server/index.js`

**В обработчике WebSocket сообщения 'chat' добавить:**
```javascript
case 'chat':
  const text = data.text?.toString() || '';
  
  // Валидация
  if (!text || text.length === 0) {
    safeSend(ws, { type: 'error', message: 'Сообщение не может быть пустым' });
    break;
  }
  
  if (text.length > 1000) {
    safeSend(ws, { type: 'error', message: 'Сообщение слишком длинное (максимум 1000 символов)' });
    break;
  }
  
  // ... остальной код
```

**Файл:** `lib/features/rooms/full_player_screen.dart`

**В TextField добавить:**
```dart
TextField(
  maxLength: 1000,
  maxLines: 3,
  // ... остальные параметры
)
```

**Зачем:** Защита от спама и переполнения.

---

### 4. Индикатор загрузки при подключении (1 час) ⚡

**Файл:** `lib/features/rooms/room_controller.dart`

**Добавить поле:**
```dart
bool isConnecting = false;
```

**В методе joinRoom:**
```dart
Future<void> joinRoom({...}) async {
  isConnecting = true;
  notifyListeners();
  
  // ... существующий код
  
  isConnecting = false;
  notifyListeners();
}
```

**Файл:** `lib/features/rooms/full_player_screen.dart`

**В build методе добавить проверку:**
```dart
if (controller.isConnecting) {
  return Scaffold(
    body: Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Подключение к комнате...'),
        ],
      ),
    ),
  );
}
```

**Зачем:** Пользователь видит, что происходит.

---

### 5. Создать модуль валидации (2 часа) 🔧

**Создать файл:** `server/validation.js`

```javascript
// Валидация roomId
function validateRoomId(roomId) {
  if (!roomId || typeof roomId !== 'string') {
    return { valid: false, error: 'roomId обязателен' };
  }
  if (roomId.length < 3 || roomId.length > 50) {
    return { valid: false, error: 'roomId должен быть от 3 до 50 символов' };
  }
  if (!/^[a-zA-Z0-9_-]+$/.test(roomId)) {
    return { valid: false, error: 'roomId может содержать только буквы, цифры, _ и -' };
  }
  return { valid: true };
}

// Валидация userId
function validateUserId(userId) {
  if (!userId || typeof userId !== 'string') {
    return { valid: false, error: 'userId обязателен' };
  }
  if (userId.length < 3 || userId.length > 50) {
    return { valid: false, error: 'userId должен быть от 3 до 50 символов' };
  }
  return { valid: true };
}

// Валидация username
function validateUsername(username) {
  if (!username || typeof username !== 'string') {
    return { valid: false, error: 'username обязателен' };
  }
  if (username.length < 3 || username.length > 20) {
    return { valid: false, error: 'username должен быть от 3 до 20 символов' };
  }
  if (!/^[a-zA-Z0-9_]+$/.test(username)) {
    return { valid: false, error: 'username может содержать только буквы, цифры и _' };
  }
  return { valid: true };
}

// Валидация nickname
function validateNickname(nickname) {
  if (!nickname || typeof nickname !== 'string') {
    return { valid: false, error: 'nickname обязателен' };
  }
  if (nickname.length < 1 || nickname.length > 50) {
    return { valid: false, error: 'nickname должен быть от 1 до 50 символов' };
  }
  return { valid: true };
}

// Валидация текста сообщения
function validateChatMessage(text) {
  if (!text || typeof text !== 'string') {
    return { valid: false, error: 'Сообщение не может быть пустым' };
  }
  if (text.length > 1000) {
    return { valid: false, error: 'Сообщение слишком длинное (максимум 1000 символов)' };
  }
  // Базовая защита от XSS
  if (/<script|javascript:|onerror=/i.test(text)) {
    return { valid: false, error: 'Недопустимое содержимое сообщения' };
  }
  return { valid: true };
}

// Валидация названия комнаты
function validateRoomName(name) {
  if (!name || typeof name !== 'string') {
    return { valid: false, error: 'Название комнаты обязательно' };
  }
  if (name.length < 1 || name.length > 100) {
    return { valid: false, error: 'Название должно быть от 1 до 100 символов' };
  }
  return { valid: true };
}

// Валидация URL трека
function validateTrackUrl(url) {
  if (!url || typeof url !== 'string') {
    return { valid: false, error: 'URL трека обязателен' };
  }
  if (url.length > 500) {
    return { valid: false, error: 'URL слишком длинный' };
  }
  // Базовая проверка формата URL
  try {
    new URL(url);
    return { valid: true };
  } catch (e) {
    return { valid: false, error: 'Неверный формат URL' };
  }
}

module.exports = {
  validateRoomId,
  validateUserId,
  validateUsername,
  validateNickname,
  validateChatMessage,
  validateRoomName,
  validateTrackUrl,
};
```

**В `server/index.js` добавить:**
```javascript
const validation = require('./validation');
```

**Использовать в обработчиках:**
```javascript
// Пример для WebSocket join
case 'join':
  const roomIdValidation = validation.validateRoomId(data.roomId);
  if (!roomIdValidation.valid) {
    safeSend(ws, { type: 'error', message: roomIdValidation.error });
    break;
  }
  
  const userIdValidation = validation.validateUserId(data.userId);
  if (!userIdValidation.valid) {
    safeSend(ws, { type: 'error', message: userIdValidation.error });
    break;
  }
  
  // ... остальной код
```

**Зачем:** Защита от инъекций и некорректных данных.

---

## 📋 Чек-лист первого дня

- [ ] Увеличить Heartbeat timeout до 120 секунд
- [ ] Добавить ограничение на количество комнат (100)
- [ ] Добавить валидацию размера сообщений (1000 символов)
- [ ] Добавить индикатор загрузки при подключении
- [ ] Создать модуль валидации `server/validation.js`
- [ ] Применить валидацию в WebSocket обработчиках
- [ ] Протестировать все изменения
- [ ] Закоммитить изменения

---

## 🧪 Как тестировать

### После каждого изменения:

1. **Запустить сервер:**
```bash
cd server
node index.js
```

2. **Запустить приложение:**
```bash
flutter run
```

3. **Проверить функционал:**
- Создать комнату
- Подключиться к комнате
- Отправить сообщение в чат
- Проверить, что ошибки обрабатываются корректно

4. **Проверить логи сервера:**
- Нет ошибок в консоли
- Валидация работает
- Сообщения логируются

---

## 📝 Шаблон коммита

```
feat: добавлена валидация входных данных

- Увеличен Heartbeat timeout до 120 секунд
- Добавлено ограничение на 100 комнат
- Добавлена валидация размера сообщений (max 1000)
- Добавлен индикатор загрузки при подключении
- Создан модуль validation.js для валидации данных

Closes #1
```

---

## 🎯 Следующие шаги (день 2)

После завершения первых 5 задач переходи к:

1. **Проверка пароля для приватных комнат** (2-3 часа)
2. **Медленный режим чата** (2-3 часа)
3. **Обработка потери WebSocket соединения** (2-3 часа)

Подробности в `ПЛАН_РАЗВИТИЯ.md`

---

## 💡 Полезные команды

**Проверить Flutter код:**
```bash
flutter analyze
```

**Форматировать код:**
```bash
flutter format lib/
```

**Проверить Node.js код:**
```bash
cd server
npm run lint  # если настроен ESLint
```

**Посмотреть логи сервера:**
```bash
cd server
tail -f logs/app.log  # после настройки winston
```

---

## 🆘 Если что-то пошло не так

1. **Откатить изменения:**
```bash
git checkout .
```

2. **Посмотреть последние коммиты:**
```bash
git log --oneline -5
```

3. **Откатить последний коммит:**
```bash
git reset --soft HEAD~1
```

4. **Проверить статус:**
```bash
git status
```

---

**Удачи! Начинай с малого, тестируй часто, коммить регулярно.**

**Автор:** Claude Code  
**Дата:** 3 мая 2026
