const bcrypt = require('bcrypt');
const crypto = require('crypto');
const rateLimit = require('express-rate-limit');

const SALT_ROUNDS = 10;
const skipRateLimitInTests = () => process.env.NODE_ENV === 'test';
const compromisedAccountPasswords = new Set([
  '123456789012',
  'adminadmin123',
  'changeme1234',
  'letmeinplease',
  'password1234',
  'qwerty123456',
  'welcome12345',
]);

// Хеширование и проверка пароля комнаты — см. roomPasswordMaterial ниже
// (доменный prehash resonanse-room-v1 перед bcrypt).

// bcrypt учитывает только первые 72 байта. Пароли аккаунтов могут быть
// длиннее и содержать Unicode, поэтому перед bcrypt используется доменно
// разделённый SHA-256.
function accountPasswordMaterial(password) {
  const digest = crypto.createHash('sha256').update(password, 'utf8').digest('base64url');
  return `resonanse-account-v1:${digest}`;
}

async function hashAccountPassword(password) {
  if (!password || password.length === 0) return null;
  return bcrypt.hash(accountPasswordMaterial(password), SALT_ROUNDS);
}

async function verifyAccountPassword(password, hash) {
  if (!password || !hash) return false;
  return bcrypt.compare(accountPasswordMaterial(password), hash);
}

// Пароли комнат проходят тот же доменно разделённый prehash (отдельный домен
// `resonanse-room-v1`), поэтому Unicode-пароли комнат длиннее 72 байт не
// обрезаются молча на границе bcrypt.
function roomPasswordMaterial(password) {
  const digest = crypto.createHash('sha256').update(password, 'utf8').digest('base64url');
  return `resonanse-room-v1:${digest}`;
}

// Хеширование пароля комнаты
async function hashPassword(password) {
  if (!password || password.length === 0) {
    return null;
  }
  return bcrypt.hash(roomPasswordMaterial(password), SALT_ROUNDS);
}

// Проверка пароля комнаты: сначала доменный prehash; существующие комнаты,
// чей хеш ещё вычислен без prehash, продолжают открываться через legacy
// raw-bcrypt сравнение (новые хеши всегда пишутся с prehash).
async function verifyPassword(password, hash) {
  if (!password || !hash) {
    return false;
  }
  if (await bcrypt.compare(roomPasswordMaterial(password), hash)) {
    return true;
  }
  return bcrypt.compare(password, hash);
}

// Валидация пароля
function validatePassword(password) {
  if (!password) {
    return { valid: false, error: 'Пароль не может быть пустым' };
  }

  if (password.length < 8) {
    return { valid: false, error: 'Пароль должен содержать минимум 8 символов' };
  }

  if (password.length > 128) {
    return { valid: false, error: 'Пароль слишком длинный (максимум 128 символов)' };
  }

  return { valid: true };
}

// Account credentials use the same minimum as room passwords while keeping
// the stricter compromised-password and maximum-length checks below.
// This local denylist is deliberately small and deterministic; production
// signup is invite-only/disabled, so no external breach API is placed on the
// authentication availability path.
function validateAccountPassword(password) {
  const basic = validatePassword(password);
  if (!basic.valid) {
    if (typeof password === 'string' && password.length < 8) {
      return {
        valid: false,
        code: 'password_too_short',
        error: 'Пароль аккаунта должен содержать минимум 8 символов',
      };
    }
    return basic;
  }
  const normalized = password.normalize('NFKC').trim().toLowerCase();
  if (compromisedAccountPasswords.has(normalized)) {
    return {
      valid: false,
      code: 'password_compromised',
      error: 'Этот пароль слишком распространён. Выберите другой пароль.',
    };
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
  skip: skipRateLimitInTests,
});

// Rate limiter для загрузки файлов
const uploadLimiter = rateLimit({
  windowMs: 60 * 1000, // 1 минута
  max: 10, // максимум 10 загрузок в минуту
  message: { error: 'Слишком много загрузок. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
  skip: skipRateLimitInTests,
});

// Rate limiter для получения списка комнат
const roomsListLimiter = rateLimit({
  windowMs: 60 * 1000, // 1 минута
  max: 30, // максимум 30 запросов в минуту
  message: { error: 'Слишком много запросов. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
  skip: skipRateLimitInTests,
});

// Rate limiter для auth-эндпоинтов
const authLimiter = rateLimit({
  windowMs: 60 * 1000, // 1 минута
  max: 20, // максимум 20 запросов в минуту
  message: { error: 'Слишком много попыток. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
  skip: skipRateLimitInTests,
});

const catalogSearchLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 60,
  message: { error: 'Слишком много поисковых запросов. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
  skip: skipRateLimitInTests,
});

const catalogIngestionLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 12,
  message: { error: 'Слишком много запросов на загрузку. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
  skip: skipRateLimitInTests,
});

const moderationLimiter = rateLimit({
  windowMs: 60 * 60 * 1000,
  max: 20,
  message: { error: 'Слишком много обращений. Попробуйте позже.' },
  standardHeaders: true,
  legacyHeaders: false,
  skip: skipRateLimitInTests,
});

// WebSocket rate limiter (в памяти)
class WebSocketRateLimiter {
  constructor(maxMessages = 20, windowMs = 10000) {
    this.maxMessages = maxMessages;
    this.windowMs = windowMs;
    this.userMessages = new Map(); // userId -> [timestamps]
    this.userJoins = new Map(); // userId -> [timestamps] — отдельный счётчик для join
    this.maxJoins = 5;
    this.joinWindowMs = 60000; // 60 секунд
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

  // Проверить, можно ли выполнить join (5 попыток за 60 секунд)
  checkJoinLimit(userId) {
    const now = Date.now();
    const timestamps = this.userJoins.get(userId) || [];
    const validTimestamps = timestamps.filter(ts => now - ts < this.joinWindowMs);

    if (validTimestamps.length >= this.maxJoins) {
      return {
        allowed: false,
        error: 'Слишком много попыток входа. Подождите.'
      };
    }

    validTimestamps.push(now);
    this.userJoins.set(userId, validTimestamps);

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
    for (const [userId, timestamps] of this.userJoins.entries()) {
      const validTimestamps = timestamps.filter(ts => now - ts < this.joinWindowMs);
      if (validTimestamps.length === 0) {
        this.userJoins.delete(userId);
      } else {
        this.userJoins.set(userId, validTimestamps);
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
  roomPasswordMaterial,
  accountPasswordMaterial,
  hashAccountPassword,
  verifyAccountPassword,
  validatePassword,
  validateAccountPassword,
  createRoomLimiter,
  uploadLimiter,
  roomsListLimiter,
  authLimiter,
  catalogSearchLimiter,
  catalogIngestionLimiter,
  moderationLimiter,
  wsRateLimiter,
};
