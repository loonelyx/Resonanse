const bcrypt = require('bcrypt');
const rateLimit = require('express-rate-limit');

const SALT_ROUNDS = 10;

// Хеширование пароля
async function hashPassword(password) {
  if (!password || password.length === 0) {
    return null;
  }
  return bcrypt.hash(password, SALT_ROUNDS);
}

// Проверка пароля
async function verifyPassword(password, hash) {
  if (!password || !hash) {
    return false;
  }
  return bcrypt.compare(password, hash);
}

// Валидация пароля
function validatePassword(password) {
  if (!password) {
    return { valid: false, error: 'Пароль не может быть пустым' };
  }

  if (password.length < 4) {
    return { valid: false, error: 'Пароль должен содержать минимум 4 символа' };
  }

  if (password.length > 128) {
    return { valid: false, error: 'Пароль слишком длинный (максимум 128 символов)' };
  }

  return { valid: true };
}

// Rate limiter для создания комнат
const createRoomLimiter = rateLimit({
  windowMs: 15 * 60 * 1000, // 15 минут
  max: 5, // максимум 5 комнат за 15 минут
  message: { error: 'Слишком много попыток создания комнат. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
});

// Rate limiter для загрузки файлов
const uploadLimiter = rateLimit({
  windowMs: 60 * 1000, // 1 минута
  max: 10, // максимум 10 загрузок в минуту
  message: { error: 'Слишком много загрузок. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
});

// Rate limiter для получения списка комнат
const roomsListLimiter = rateLimit({
  windowMs: 60 * 1000, // 1 минута
  max: 30, // максимум 30 запросов в минуту
  message: { error: 'Слишком много запросов. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
});

// Rate limiter для auth-эндпоинтов
const authLimiter = rateLimit({
  windowMs: 60 * 1000, // 1 минута
  max: 20, // максимум 20 запросов в минуту
  message: { error: 'Слишком много попыток. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
});

// WebSocket rate limiter (в памяти)
class WebSocketRateLimiter {
  constructor(maxMessages = 20, windowMs = 10000) {
    this.maxMessages = maxMessages;
    this.windowMs = windowMs;
    this.userMessages = new Map(); // userId -> [timestamps]
  }

  // Проверить, можно ли отправить сообщение
  checkLimit(userId) {
    const now = Date.now();

    if (!this.userMessages.has(userId)) {
      this.userMessages.set(userId, [now]);
      return { allowed: true };
    }

    const timestamps = this.userMessages.get(userId);

    // Удаляем старые timestamps за пределами окна
    const validTimestamps = timestamps.filter(ts => now - ts < this.windowMs);

    if (validTimestamps.length >= this.maxMessages) {
      return {
        allowed: false,
        error: 'Слишком много сообщений. Подождите немного.'
      };
    }

    validTimestamps.push(now);
    this.userMessages.set(userId, validTimestamps);

    return { allowed: true };
  }

  // Очистить старые записи
  cleanup() {
    const now = Date.now();
    for (const [userId, timestamps] of this.userMessages.entries()) {
      const validTimestamps = timestamps.filter(ts => now - ts < this.windowMs);
      if (validTimestamps.length === 0) {
        this.userMessages.delete(userId);
      } else {
        this.userMessages.set(userId, validTimestamps);
      }
    }
  }
}

// Создаём rate limiter для WebSocket сообщений
const wsRateLimiter = new WebSocketRateLimiter(20, 10000); // 20 сообщений за 10 секунд

// Очистка каждые 30 секунд
const wsCleanupTimer = setInterval(() => {
  wsRateLimiter.cleanup();
}, 30000);
wsCleanupTimer.unref();

module.exports = {
  hashPassword,
  verifyPassword,
  validatePassword,
  createRoomLimiter,
  uploadLimiter,
  roomsListLimiter,
  authLimiter,
  wsRateLimiter,
};
