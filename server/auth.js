// Аутентификация на HMAC-SHA256 токенах.
// Токен имеет формат: base64(userId.expiryTimestamp.issuedAt.signature)
// где signature = HMAC-SHA256(userId + "." + expiry + "." + issuedAt, userSecret)
//
// Сервер хранит уникальный token_secret для каждого пользователя в БД.
// При компрометации — можно сбросить secret и все токены инвалидируются.
//
// `issuedAt` — момент ПЕРВИЧНОЙ выдачи (полный вход), он переносится через
// каждый refresh без изменения. Без него цепочка refresh продлевалась
// бесконечно: украденный токен обновлялся вечно, и отозвать его можно было
// только сбросом token_secret, то есть разлогином со всех устройств сразу.
//
// Токены старого формата (3 части, без issuedAt) продолжают верифицироваться:
// их первичная выдача восстанавливается как `expiry - TOKEN_TTL_MS`, поскольку
// TTL фиксирован. Это не даёт старому токену лишнего срока.

const crypto = require('crypto');

const TOKEN_TTL_MS = 30 * 24 * 60 * 60 * 1000; // 30 дней
const TOKEN_REFRESH_WINDOW_MS = 7 * 24 * 60 * 60 * 1000; // можно обновить за 7 дней до истечения
// Абсолютный предел жизни сессии: после этого только полный вход с паролем.
const SESSION_ABSOLUTE_MAX_MS = 90 * 24 * 60 * 60 * 1000; // 90 дней
const SIGNATURE_ALGO = 'sha256';
const TOKEN_DELIMITER = '.';

function signPayload(payload, userSecret) {
  return crypto
    .createHmac(SIGNATURE_ALGO, userSecret)
    .update(payload)
    .digest('hex');
}

/**
 * Создать HMAC-токен для пользователя.
 * @param {string} userId
 * @param {string} userSecret — уникальный секрет пользователя из БД
 * @param {number} [ttlMs] — время жизни токена
 * @param {{issuedAt?: number}} [options] — issuedAt переносится при refresh,
 *   чтобы абсолютный предел сессии считался от первичного входа.
 * @returns {string} токен
 */
function createToken(userId, userSecret, ttlMs = TOKEN_TTL_MS, { issuedAt } = {}) {
  const now = Date.now();
  const expiry = now + ttlMs;
  const effectiveIssuedAt = Number.isFinite(issuedAt) && issuedAt > 0
    ? Math.floor(issuedAt)
    : now;
  const payload =
    `${userId}${TOKEN_DELIMITER}${expiry}${TOKEN_DELIMITER}${effectiveIssuedAt}`;
  const token = `${payload}${TOKEN_DELIMITER}${signPayload(payload, userSecret)}`;
  return Buffer.from(token, 'utf8').toString('base64url');
}

/**
 * Разобрать токен без проверки подписи. Возвращает null для любого мусора.
 * Поддерживает старый 3-частный и новый 4-частный формат.
 */
function decodeToken(token) {
  if (!token || typeof token !== 'string') return null;

  let decoded;
  try {
    decoded = Buffer.from(token, 'base64url').toString('utf8');
    // base64url без канонической формы — отказ: иначе один токен имеет
    // несколько представлений.
    if (Buffer.from(decoded, 'utf8').toString('base64url') !== token) return null;
  } catch (_err) {
    return null;
  }

  const parts = decoded.split(TOKEN_DELIMITER);
  if (parts.length !== 3 && parts.length !== 4) return null;

  const legacy = parts.length === 3;
  const userId = parts[0];
  const expiry = Number.parseInt(parts[1], 10);
  if (!userId || !Number.isFinite(expiry) || expiry <= 0) return null;

  let issuedAt;
  if (legacy) {
    // TTL фиксирован, поэтому момент выдачи восстанавливается точно.
    issuedAt = expiry - TOKEN_TTL_MS;
  } else {
    issuedAt = Number.parseInt(parts[2], 10);
    if (!Number.isFinite(issuedAt) || issuedAt <= 0) return null;
  }

  return {
    userId,
    expiry,
    issuedAt,
    signature: legacy ? parts[2] : parts[3],
    // Подпись старого формата покрывает только userId.expiry.
    signedPayload: legacy
      ? `${userId}${TOKEN_DELIMITER}${expiry}`
      : `${userId}${TOKEN_DELIMITER}${expiry}${TOKEN_DELIMITER}${issuedAt}`,
    legacy,
  };
}

/**
 * Проверить токен и вернуть userId, если валиден.
 * @param {string} token
 * @param {function} getUserSecret — async (userId) => userSecret | null
 * @returns {Promise<{valid: boolean, userId?: string, expired?: boolean, issuedAt?: number}>}
 */
async function verifyToken(token, getUserSecret) {
  const parsed = decodeToken(token);
  if (!parsed) {
    return { valid: false };
  }

  const { userId, expiry, issuedAt, signature, signedPayload } = parsed;

  if (Date.now() > expiry) {
    return { valid: false, userId, expired: true };
  }

  const userSecret = await getUserSecret(userId);
  if (!userSecret) {
    return { valid: false };
  }

  const expectedSignature = signPayload(signedPayload, userSecret);

  // Constant-time сравнение
  try {
    if (!crypto.timingSafeEqual(Buffer.from(signature), Buffer.from(expectedSignature))) {
      return { valid: false };
    }
  } catch (_err) {
    return { valid: false };
  }

  return { valid: true, userId, issuedAt };
}

/**
 * Можно ли обновить токен (он ещё не истёк и находится в окне обновления).
 * Быстрая проверка без обращения к БД — только разбор токена.
 */
function canRefreshToken(token) {
  const parsed = decodeToken(token);
  if (!parsed) return false;

  const remaining = parsed.expiry - Date.now();
  return remaining > 0 && remaining < TOKEN_REFRESH_WINDOW_MS;
}

/**
 * Исчерпан ли абсолютный предел сессии — дальше только полный вход.
 * Считается от первичной выдачи, а не от последнего refresh.
 */
function isSessionExpired(issuedAt, now = Date.now()) {
  if (!Number.isFinite(issuedAt) || issuedAt <= 0) return false;
  return now - issuedAt >= SESSION_ABSOLUTE_MAX_MS;
}

/**
 * Сгенерировать уникальный секрет для нового пользователя.
 */
function generateUserSecret() {
  return crypto.randomBytes(32).toString('hex');
}

/**
 * Извлечь заголовок Authorization: Bearer <token>
 */
function extractBearerToken(req) {
  const header = req.headers.authorization || '';
  const match = header.match(/^Bearer\s+(.+)$/i);
  return match ? match[1].trim() : null;
}

// Экспорт функций аутентификации

module.exports = {
  createToken,
  verifyToken,
  canRefreshToken,
  decodeToken,
  isSessionExpired,
  generateUserSecret,
  extractBearerToken,
  TOKEN_TTL_MS,
  TOKEN_REFRESH_WINDOW_MS,
  SESSION_ABSOLUTE_MAX_MS,
};
