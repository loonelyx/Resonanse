// Модуль валидации входных данных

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
  if (username.length < 4 || username.length > 32) {
    return { valid: false, error: 'username должен быть от 4 до 32 символов' };
  }
  if (!/^[a-zA-Z0-9_]+$/.test(username)) {
    return { valid: false, error: 'username может содержать только буквы, цифры и _' };
  }
  if (username.startsWith('_') || username.endsWith('_')) {
    return { valid: false, error: 'username не может начинаться или заканчиваться на _' };
  }
  if (username.includes('__')) {
    return { valid: false, error: 'username не может содержать два _ подряд' };
  }
  if (/^\d+$/.test(username)) {
    return { valid: false, error: 'username не может состоять только из цифр' };
  }
  return { valid: true };
}

// Валидация nickname
function validateNickname(nickname) {
  if (!nickname || typeof nickname !== 'string') {
    return { valid: false, error: 'nickname обязателен' };
  }
  if (nickname.length < 1 || nickname.length > 30) {
    return { valid: false, error: 'nickname должен быть от 1 до 30 символов' };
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
