const sqlite3 = require("sqlite3").verbose();
const path = require("path");

const dbPath = path.join(__dirname, "resonanse.db");
const db = new sqlite3.Database(dbPath);
db.run("PRAGMA foreign_keys = ON");

// Инициализация схемы БД
function initDatabase() {
  return new Promise((resolve, reject) => {
    let hasError = false;
    db.serialize(() => {
      // Таблица пользователей
      db.run(`
        CREATE TABLE IF NOT EXISTS users (
          user_id TEXT PRIMARY KEY,
          token_secret TEXT NOT NULL,
          ownership_hash TEXT,
          username TEXT,
          nickname TEXT,
          created_at TEXT NOT NULL,
          last_login_at TEXT NOT NULL
        )
      `, (err) => { if (err && !hasError) { hasError = true; reject(err); } });

      db.run("ALTER TABLE users ADD COLUMN ownership_hash TEXT", (err) => {
        if (err && !String(err.message).includes("duplicate column name") && !hasError) {
          hasError = true;
          reject(err);
        }
      });
      for (const column of ["username TEXT", "nickname TEXT"]) {
        db.run(`ALTER TABLE users ADD COLUMN ${column}`, (err) => {
          if (err && !String(err.message).includes("duplicate column name") && !hasError) {
            hasError = true;
            reject(err);
          }
        });
      }

      // Таблица комнат
      db.run(`
        CREATE TABLE IF NOT EXISTS rooms (
          room_id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          owner_id TEXT NOT NULL,
          is_private INTEGER DEFAULT 0,
          password_hash TEXT,
          current_track TEXT,
          is_playing INTEGER DEFAULT 0,
          position INTEGER DEFAULT 0,
          last_started_at INTEGER,
          leader_id TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          is_active INTEGER DEFAULT 1
        )
      `, (err) => { if (err && !hasError) { hasError = true; reject(err); } });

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
      `, (err) => { if (err && !hasError) { hasError = true; reject(err); } });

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
      `, (err) => { if (err && !hasError) { hasError = true; reject(err); } });

      // Индексы для производительности
      db.run("CREATE INDEX IF NOT EXISTS idx_users_id ON users(user_id)",
        (err) => { if (err && !hasError) { hasError = true; reject(err); } });
      db.run("CREATE UNIQUE INDEX IF NOT EXISTS idx_users_username ON users(username COLLATE NOCASE) WHERE username IS NOT NULL",
        (err) => { if (err && !hasError) { hasError = true; reject(err); } });
      db.run("CREATE INDEX IF NOT EXISTS idx_rooms_active ON rooms(is_active)",
        (err) => { if (err && !hasError) { hasError = true; reject(err); } });
      db.run(
        "CREATE INDEX IF NOT EXISTS idx_room_participants_room ON room_participants(room_id)",
        (err) => { if (err && !hasError) { hasError = true; reject(err); } });
      db.run(
        "CREATE INDEX IF NOT EXISTS idx_chat_messages_room ON chat_messages(room_id, timestamp DESC)",
        (err) => { if (err && !hasError) { hasError = true; reject(err); } });

      db.run(
        "CREATE INDEX IF NOT EXISTS idx_rooms_owner ON rooms(owner_id)",
        (err) => {
          if (err && !hasError) {
            hasError = true;
            reject(err);
          } else if (!hasError) {
            console.log("[Database] Schema initialized");
            resolve();
          }
        },
      );
    });
  });
}

// Создать комнату
function createRoom(roomData) {
  return new Promise((resolve, reject) => {
    const { roomId, name, ownerId, isPrivate, passwordHash } = roomData;
    const now = new Date().toISOString();

    db.run(
      `INSERT INTO rooms (room_id, name, owner_id, is_private, password_hash, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
      [
        roomId,
        name,
        ownerId,
        isPrivate ? 1 : 0,
        passwordHash,
        now,
        now,
      ],
      function (err) {
        if (err) {
          reject(err);
        } else {
          resolve({ roomId, name });
        }
      },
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
      },
    );
  });
}

// Получить комнату по ID
function getRoom(roomId) {
  return new Promise((resolve, reject) => {
    db.get("SELECT * FROM rooms WHERE room_id = ?", [roomId], (err, row) => {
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
    const { currentTrack, isPlaying, position, lastStartedAt, leaderId } =
      state;
    const now = new Date().toISOString();

    db.run(
      `UPDATE rooms
       SET current_track = ?, is_playing = ?, position = ?, last_started_at = ?, leader_id = ?, updated_at = ?
       WHERE room_id = ?`,
      [
        currentTrack,
        isPlaying ? 1 : 0,
        position,
        lastStartedAt,
        leaderId,
        now,
        roomId,
      ],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      },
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
      },
    );
  });
}

// Удалить участника из комнаты
function removeParticipant(roomId, userId) {
  return new Promise((resolve, reject) => {
    db.run(
      "DELETE FROM room_participants WHERE room_id = ? AND user_id = ?",
      [roomId, userId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      },
    );
  });
}

// Получить участников комнаты
function getRoomParticipants(roomId) {
  return new Promise((resolve, reject) => {
    db.all(
      "SELECT user_id, username, nickname FROM room_participants WHERE room_id = ?",
      [roomId],
      (err, rows) => {
        if (err) {
          reject(err);
        } else {
          resolve(rows || []);
        }
      },
    );
  });
}

// Получить участников комнаты, отсортированных по времени присоединения (старейшие первыми)
function getRoomParticipantsSortedByJoinTime(roomId) {
  return new Promise((resolve, reject) => {
    db.all(
      "SELECT user_id, username, nickname, joined_at FROM room_participants WHERE room_id = ? ORDER BY joined_at ASC",
      [roomId],
      (err, rows) => {
        if (err) {
          reject(err);
        } else {
          resolve(rows || []);
        }
      },
    );
  });
}

// Обновить last_seen участника
function updateParticipantLastSeen(roomId, userId) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      "UPDATE room_participants SET last_seen_at = ? WHERE room_id = ? AND user_id = ?",
      [now, roomId, userId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      },
    );
  });
}

// Сохранить сообщение чата (с ограничением 100 последних)
function saveChatMessage(roomId, userId, username, nickname, text, timestamp) {
  return new Promise((resolve, reject) => {
    let settled = false;
    db.serialize(() => {
      // Вставляем новое сообщение
      db.run(
        `INSERT INTO chat_messages (room_id, user_id, username, nickname, text, timestamp)
         VALUES (?, ?, ?, ?, ?, ?)`,
        [roomId, userId, username, nickname, text, timestamp],
        (err) => {
          if (err) {
            if (!settled) { settled = true; reject(err); }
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
              if (!settled) {
                settled = true;
                if (err) reject(err);
                else resolve();
              }
            },
          );
        },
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
      },
    );
  });
}

// Деактивировать комнату
function deactivateRoom(roomId) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      "UPDATE rooms SET is_active = 0, updated_at = ? WHERE room_id = ?",
      [now, roomId],
      (err) => {
        if (err) {
          reject(err);
        } else {
          // Удаляем всех участников
          db.run(
            "DELETE FROM room_participants WHERE room_id = ?",
            [roomId],
            (err) => {
              if (err) {
                reject(err);
              } else {
                resolve();
              }
            },
          );
        }
      },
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
      },
    );
  });
}

// Деактивировать все активные комнаты при холодном старте сервера.
// WebSocket-соединения не переживают рестарт процесса, поэтому участники из БД
// после запуска являются зависшим состоянием и могут блокировать пользователя.
function deactivateActiveRoomsOnStartup() {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.serialize(() => {
      db.run(
        "UPDATE rooms SET is_active = 0, updated_at = ? WHERE is_active = 1",
        [now],
        function (err) {
          if (err) {
            reject(err);
            return;
          }
          const deactivatedCount = this.changes;
          db.run("DELETE FROM room_participants", [], (deleteErr) => {
            if (deleteErr) {
              reject(deleteErr);
            } else {
              console.log(
                `[Database] Deactivated ${deactivatedCount} stale active rooms on startup`,
              );
              resolve(deactivatedCount);
            }
          });
        },
      );
    });
  });
}

// Очистить неактивные комнаты старше N дней
function cleanupOldRooms(daysOld = 7) {
  return new Promise((resolve, reject) => {
    const cutoffDate = new Date();
    cutoffDate.setDate(cutoffDate.getDate() - daysOld);
    const cutoffIso = cutoffDate.toISOString();

    db.run(
      "DELETE FROM rooms WHERE is_active = 0 AND updated_at < ?",
      [cutoffIso],
      function (err) {
        if (err) {
          reject(err);
        } else {
          console.log(`[Database] Cleaned up ${this.changes} old rooms`);
          resolve(this.changes);
        }
      },
    );
  });
}

// --- Пользователи ---

// Атомарно зарегистрировать только нового пользователя. Существующая
// идентичность никогда не перезаписывается конкурирующим запросом.
function registerUser(userId, tokenSecret, ownershipHash = null) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      `INSERT INTO users (user_id, token_secret, ownership_hash, created_at, last_login_at)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(user_id) DO NOTHING`,
      [userId, tokenSecret, ownershipHash, now, now],
      function (err) {
        if (err) reject(err);
        else resolve({ userId, tokenSecret, created: this.changes === 1 });
      },
    );
  });
}

// Получить token_secret пользователя
function getUserSecret(userId) {
  return new Promise((resolve, reject) => {
    db.get(
      "SELECT token_secret FROM users WHERE user_id = ?",
      [userId],
      (err, row) => {
        if (err) reject(err);
        else resolve(row ? row.token_secret : null);
      },
    );
  });
}

// Обновить last_login_at
function updateUserLastLogin(userId) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      "UPDATE users SET last_login_at = ? WHERE user_id = ?",
      [now, userId],
      (err) => {
        if (err) reject(err);
        else resolve();
      },
    );
  });
}

function getUserAuth(userId) {
  return new Promise((resolve, reject) => {
    db.get(
      "SELECT token_secret, ownership_hash FROM users WHERE user_id = ?",
      [userId],
      (err, row) => {
        if (err) reject(err);
        else resolve(row || null);
      },
    );
  });
}

function setUserOwnershipHash(userId, ownershipHash) {
  return new Promise((resolve, reject) => {
    db.run(
      "UPDATE users SET ownership_hash = ? WHERE user_id = ?",
      [ownershipHash, userId],
      function (err) {
        if (err) reject(err);
        else resolve(this.changes > 0);
      },
    );
  });
}

function getUserProfile(userId) {
  return new Promise((resolve, reject) => {
    db.get("SELECT user_id, username, nickname, created_at FROM users WHERE user_id = ?", [userId],
      (err, row) => err ? reject(err) : resolve(row || null));
  });
}

function updateUserProfile(userId, username, nickname) {
  return new Promise((resolve, reject) => {
    db.run("UPDATE users SET username = ?, nickname = ? WHERE user_id = ?",
      [username, nickname || null, userId], function (err) {
        if (err) reject(err); else resolve(this.changes > 0);
      });
  });
}

// Обновить токен-секрет пользователя (для сброса всех токенов)
function resetUserSecret(userId) {
  return new Promise((resolve, reject) => {
    const newSecret = require('./auth').generateUserSecret();
    const now = new Date().toISOString();
    db.run(
      "UPDATE users SET token_secret = ?, last_login_at = ? WHERE user_id = ?",
      [newSecret, now, userId],
      (err) => {
        if (err) reject(err);
        else resolve(newSecret);
      },
    );
  });
}

function closeDatabase() {
  return new Promise((resolve, reject) => {
    db.close((err) => {
      if (err) reject(err);
      else resolve();
    });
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
  deactivateActiveRoomsOnStartup,
  cleanupOldRooms,
  registerUser,
  getUserSecret,
  updateUserLastLogin,
  getUserAuth,
  setUserOwnershipHash,
  getUserProfile,
  updateUserProfile,
  resetUserSecret,
  closeDatabase,
  db,
};
