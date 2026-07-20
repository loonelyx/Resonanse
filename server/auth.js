// Аутентификация на HMAC-SHA256 токенах.
// Токен имеет формат: base64(userId.expiryTimestamp.signature)
// где signature = HMAC-SHA256(userId + "." + expiry, userSecret)
//
// Сервер хранит уникальный token_secret для каждого пользователя в БД.
// При компрометации — можно сбросить secret и все токены инвалидируются.

const crypto = require('crypto');

const TOKEN_TTL_MS = 30 * 24 * 60 * 60 * 1000; // 30 дней
const TOKEN_REFRESH_WINDOW_MS = 7 * 24 * 60 * 60 * 1000; // можно обновить за 7 дней до истечения
const SIGNATURE_ALGO = 'sha256';
const TOKEN_DELIMITER = '.';

/**
 * Создать HMAC-токен для пользователя.
 * @param {string} userId
 * @param {string} userSecret — уникальный секрет пользователя из БД
 * @param {number} [ttlMs] — время жизни токена
 * @returns {string} токен
 */
function createToken(userId, userSecret, ttlMs = TOKEN_TTL_MS) {
  const expiry = Date.now() + ttlMs;
  const payload = `${userId}${TOKEN_DELIMITER}${expiry}`;
  const signature = crypto
    .createHmac(SIGNATURE_ALGO, userSecret)
    .update(payload)
    .digest('hex');
  const token = `${payload}${TOKEN_DELIMITER}${signature}`;
  return Buffer.from(token, 'utf8').toString('base64url');
}

/**
 * Проверить токен и вернуть userId, если валиден.
 * @param {string} token
 * @param {function} getUserSecret — async (userId) => userSecret | null
 * @returns {Promise<{valid: boolean, userId?: string, expired?: boolean}>}
 */
async function verifyToken(token, getUserSecret) {
  if (!token || typeof token !== 'string') {
    return { valid: false };
  }

  let decoded;
  try {
    decoded = Buffer.from(token, 'base64url').toString('utf8');
    if (Buffer.from(decoded, 'utf8').toString('base64url') !== token) {
      return { valid: false };
    }
  } catch (_err) {
    return { valid: false };
  }

  const parts = decoded.split(TOKEN_DELIMITER);
  if (parts.length !== 3) {
    return { valid: false };
  }

  const [userId, expiryStr, signature] = parts;
  const expiry = Number.parseInt(expiryStr, 10);

  if (!Number.isFinite(expiry) || expiry <= 0) {
    return { valid: false };
  }

  if (Date.now() > expiry) {
    return { valid: false, userId, expired: true };
  }

  const userSecret = await getUserSecret(userId);
  if (!userSecret) {
    return { valid: false };
  }

  const payload = `${userId}${TOKEN_DELIMITER}${expiry}`;
  const expectedSignature = crypto
    .createHmac(SIGNATURE_ALGO, userSecret)
    .update(payload)
    .digest('hex');

  // Constant-time сравнение
  try {
    if (!crypto.timingSafeEqual(Buffer.from(signature), Buffer.from(expectedSignature))) {
      return { valid: false };
    }
  } catch (_err) {
    return { valid: false };
  }

  return { valid: true, userId };
}

/**
 * Можно ли обновить токен (он ещё не истёк и находится в окне обновления).
 * Быстрая проверка без обращения к БД — только разбор токена.
 */
function canRefreshToken(token) {
  if (!token || typeof token !== 'string') return false;

  let decoded;
  try {
    decoded = Buffer.from(token, 'base64url').toString('utf8');
  } catch (_err) {
    return false;
  }

  const parts = decoded.split(TOKEN_DELIMITER);
  if (parts.length !== 3) return false;

  const expiry = Number.parseInt(parts[1], 10);
  if (!Number.isFinite(expiry)) return false;

  const remaining = expiry - Date.now();
  return remaining > 0 && remaining < TOKEN_REFRESH_WINDOW_MS;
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
  generateUserSecret,
  extractBearerToken,
  TOKEN_TTL_MS,
  TOKEN_REFRESH_WINDOW_MS,
};
