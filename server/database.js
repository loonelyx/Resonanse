const sqlite3 = require('sqlite3').verbose();
const path = require('path');

const dbPath = path.join(__dirname, 'resonanse.db');
const db = new sqlite3.Database(dbPath);

// Инициализация схемы БД
function initDatabase() {
  return new Promise((resolve, reject) => {
    db.serialize(() => {
      // Таблица комнат
      db.run(`
        CREATE TABLE IF NOT EXISTS rooms (
          room_id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          owner_id TEXT NOT NULL,
          is_private INTEGER DEFAULT 0,
          password_hash TEXT,
          slow_mode_seconds INTEGER DEFAULT 0,
          current_track TEXT,
          is_playing INTEGER DEFAULT 0,
          position INTEGER DEFAULT 0,
          last_started_at INTEGER,
          leader_id TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          is_active INTEGER DEFAULT 1
        )
      `);

      // Таблица участников комнат
      db.run(`
        CREATE TABLE IF NOT EXISTS room_participants (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          room_id TEXT NOT NULL,
          user_id TEXT NOT NULL,
          username TEXT,
          nickname TEXT,
          joined_at TEXT NOT NULL,
          last_seen_at TEXT NOT NULL,
          FOREIGN KEY (room_id) REFERENCES rooms(room_id) ON DELETE CASCADE,
          UNIQUE(room_id, user_id)
        )
      `);

      // Таблица сообщений чата (последние 100 на комнату)
      db.run(`
        CREATE TABLE IF NOT EXISTS chat_messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          room_id TEXT NOT NULL,
          user_id TEXT NOT NULL,
          username TEXT,
          nickname TEXT,
          text TEXT NOT NULL,
          timestamp TEXT NOT NULL,
          FOREIGN KEY (room_id) REFERENCES rooms(room_id) ON DELETE CASCADE
        )
      `);

      // Индексы для производительности
      db.run('CREATE INDEX IF NOT EXISTS idx_rooms_active ON rooms(is_active)');
      db.run('CREATE INDEX IF NOT EXISTS idx_room_participants_room ON room_participants(room_id)');
      db.run('CREATE INDEX IF NOT EXISTS idx_chat_messages_room ON chat_messages(room_id, timestamp DESC)');

      db.run('CREATE INDEX IF NOT EXISTS idx_rooms_owner ON rooms(owner_id)', (err) => {
        if (err) {
          reject(err);
        } else {
          console.log('[Database] Schema initialized');
          resolve();
        }
      });
    });
  });
}

// Создать комнату
function createRoom(roomData) {
  return new Promise((resolve, reject) => {
    const { roomId, name, ownerId, isPrivate, passwordHash, slowModeSeconds } = roomData;
    const now = new Date().toISOString();

    db.run(
      `INSERT INTO rooms (room_id, name, owner_id, is_private, password_hash, slow_mode_seconds, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [roomId, name, ownerId, isPrivate ? 1 : 0, passwordHash, slowModeSeconds || 0, now, now],
      function(err) {
        if (err) {
          reject(err);
        } else {
          resolve({ roomId, name });
        }
      }
    );
  });
}

// Получить активные комнаты
function getActiveRooms() {
  return new Promise((resolve, reject) => {
    db.all(
      `SELECT r.room_id, r.name, r.is_private, r.current_track,
              COUNT(rp.user_id) as participants_count
       FROM rooms r
       LEFT JOIN room_participants rp ON r.room_id = rp.room_id
       WHERE r.is_active = 1
       GROUP BY r.room_id`,
      (err, rows) => {
        if (err) {
          reject(err);
        } else {
          resolve(rows || []);
        }
      }
    );
  });
}

// Получить комнату по ID
function getRoom(roomId) {
  return new Promise((resolve, reject) => {
    db.get('SELECT * FROM rooms WHERE room_id = ?', [roomId], (err, row) => {
      if (err) {
        reject(err);
      } else {
        resolve(row || null);
      }
    });
  });
}

// Обновить состояние комнаты
function updateRoomState(roomId, state) {
  return new Promise((resolve, reject) => {
    const { currentTrack, isPlaying, position, lastStartedAt, leaderId } = state;
    const now = new Date().toISOString();

    db.run(
      `UPDATE rooms
       SET current_track = ?, is_playing = ?, position = ?, last_started_at = ?, leader_id = ?, updated_at = ?
       WHERE room_id = ?`,
      [currentTrack, isPlaying ? 1 : 0, position, lastStartedAt, leaderId, now, roomId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      }
    );
  });
}

// Добавить участника в комнату
function addParticipant(roomId, userId, username, nickname) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();

    db.run(
      `INSERT OR REPLACE INTO room_participants (room_id, user_id, username, nickname, joined_at, last_seen_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
      [roomId, userId, username, nickname, now, now],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      }
    );
  });
}

// Удалить участника из комнаты
function removeParticipant(roomId, userId) {
  return new Promise((resolve, reject) => {
    db.run(
      'DELETE FROM room_participants WHERE room_id = ? AND user_id = ?',
      [roomId, userId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      }
    );
  });
}

// Получить участников комнаты
function getRoomParticipants(roomId) {
  return new Promise((resolve, reject) => {
    db.all(
      'SELECT user_id, username, nickname FROM room_participants WHERE room_id = ?',
      [roomId],
      (err, rows) => {
        if (err) {
          reject(err);
        } else {
          resolve(rows || []);
        }
      }
    );
  });
}

// Получить участников комнаты, отсортированных по времени присоединения (старейшие первыми)
function getRoomParticipantsSortedByJoinTime(roomId) {
  return new Promise((resolve, reject) => {
    db.all(
      'SELECT user_id, username, nickname, joined_at FROM room_participants WHERE room_id = ? ORDER BY joined_at ASC',
      [roomId],
      (err, rows) => {
        if (err) {
          reject(err);
        } else {
          resolve(rows || []);
        }
      }
    );
  });
}

// Обновить last_seen участника
function updateParticipantLastSeen(roomId, userId) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      'UPDATE room_participants SET last_seen_at = ? WHERE room_id = ? AND user_id = ?',
      [now, roomId, userId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      }
    );
  });
}

// Сохранить сообщение чата (с ограничением 100 последних)
function saveChatMessage(roomId, userId, username, nickname, text, timestamp) {
  return new Promise((resolve, reject) => {
    db.serialize(() => {
      // Вставляем новое сообщение
      db.run(
        `INSERT INTO chat_messages (room_id, user_id, username, nickname, text, timestamp)
         VALUES (?, ?, ?, ?, ?, ?)`,
        [roomId, userId, username, nickname, text, timestamp],
        (err) => {
          if (err) {
            reject(err);
            return;
          }

          // Удаляем старые сообщения, оставляя только последние 100
          db.run(
            `DELETE FROM chat_messages
             WHERE room_id = ? AND id NOT IN (
               SELECT id FROM chat_messages
               WHERE room_id = ?
               ORDER BY timestamp DESC
               LIMIT 100
             )`,
            [roomId, roomId],
            (err) => {
              if (err) {
                reject(err);
              } else {
                resolve();
              }
            }
          );
        }
      );
    });
  });
}

// Получить историю чата (последние N сообщений)
function getChatHistory(roomId, limit = 100) {
  return new Promise((resolve, reject) => {
    db.all(
      `SELECT user_id, username, nickname, text, timestamp
       FROM chat_messages
       WHERE room_id = ?
       ORDER BY timestamp DESC
       LIMIT ?`,
      [roomId, limit],
      (err, rows) => {
        if (err) {
          reject(err);
        } else {
          resolve((rows || []).reverse()); // Возвращаем в хронологическом порядке
        }
      }
    );
  });
}

// Деактивировать комнату
function deactivateRoom(roomId) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      'UPDATE rooms SET is_active = 0, updated_at = ? WHERE room_id = ?',
      [now, roomId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          // Удаляем всех участников
          db.run('DELETE FROM room_participants WHERE room_id = ?', [roomId], (err) => {
            if (err) {
              reject(err);
            } else {
              resolve();
            }
          });
        }
      }
    );
  });
}

// Получить активную комнату пользователя
function getUserActiveRoom(userId) {
  return new Promise((resolve, reject) => {
    db.get(
      `SELECT r.room_id, r.name
       FROM rooms r
       INNER JOIN room_participants rp ON r.room_id = rp.room_id
       WHERE rp.user_id = ? AND r.is_active = 1
       LIMIT 1`,
      [userId],
      (err, row) => {
        if (err) {
          reject(err);
        } else {
          resolve(row || null);
        }
      }
    );
  });
}

// Очистить неактивные комнаты старше N дней
function cleanupOldRooms(daysOld = 7) {
  return new Promise((resolve, reject) => {
    const cutoffDate = new Date();
    cutoffDate.setDate(cutoffDate.getDate() - daysOld);
    const cutoffIso = cutoffDate.toISOString();

    db.run(
      'DELETE FROM rooms WHERE is_active = 0 AND updated_at < ?',
      [cutoffIso],
      function(err) {
        if (err) {
          reject(err);
        } else {
          console.log(`[Database] Cleaned up ${this.changes} old rooms`);
          resolve(this.changes);
        }
      }
    );
  });
}

module.exports = {
  initDatabase,
  createRoom,
  getActiveRooms,
  getRoom,
  updateRoomState,
  addParticipant,
  removeParticipant,
  getRoomParticipants,
  getRoomParticipantsSortedByJoinTime,
  updateParticipantLastSeen,
  saveChatMessage,
  getChatHistory,
  deactivateRoom,
  getUserActiveRoom,
  cleanupOldRooms,
  db,
};
