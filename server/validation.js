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
  if (!/^[a-zA-Z0-9_-]+$/.test(userId)) {
    return { valid: false, error: 'userId может содержать только буквы, цифры, _ и -' };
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

// Удалить HTML-теги из строки (для чата — только plain text)
function stripHtmlTags(str) {
  return str.replace(/<[^>]*>/g, '');
}

// Валидация текста сообщения
function validateChatMessage(text) {
  if (!text || typeof text !== 'string') {
    return { valid: false, error: 'Сообщение не может быть пустым' };
  }
  const cleaned = stripHtmlTags(text).trim();
  if (cleaned.length === 0) {
    return { valid: false, error: 'Сообщение не может быть пустым' };
  }
  if (cleaned.length > 1000) {
    return { valid: false, error: 'Сообщение слишком длинное (максимум 1000 символов)' };
  }
  return { valid: true, cleaned };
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
  } catch (_e) {
    return { valid: false, error: 'Неверный формат URL' };
  }
}

// Метаданные приходят из локальных файлов пользователя и считаются
// недоверенным вводом. В протоколе разрешён только короткий plain text.
function validateTrackMetadata(value, fieldName = 'Метаданные трека') {
  if (value == null || value === '') {
    return { valid: true, cleaned: null };
  }
  if (typeof value !== 'string') {
    return { valid: false, error: `${fieldName}: ожидается текст` };
  }
  // eslint-disable-next-line no-control-regex -- control bytes are removed from file metadata.
  const cleaned = stripHtmlTags(value).replace(/[\u0000-\u001F\u007F]/g, ' ').trim();
  if (cleaned.length === 0) {
    return { valid: true, cleaned: null };
  }
  if (cleaned.length > 200) {
    return { valid: false, error: `${fieldName}: максимум 200 символов` };
  }
  return { valid: true, cleaned };
}

module.exports = {
  validateRoomId,
  validateUserId,
  validateUsername,
  validateNickname,
  validateChatMessage,
  validateRoomName,
  validateTrackUrl,
  validateTrackMetadata,
};
