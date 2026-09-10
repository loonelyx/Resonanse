const sqlite3 = require("sqlite3").verbose();
const path = require("path");
const os = require("os");
const crypto = require("crypto");
const fs = require("fs");
const { catalogFailureRecord } = require("./catalog/errors");
const {
  acquireDatabaseLock,
  defaultLockPath,
} = require("./database_lock");
const {
  applySqliteProfile,
  checkpointWal: runWalCheckpoint,
  createSqliteBackup,
  hardenDatabaseStorage,
  resolveSqliteProfile,
} = require("./sqlite_maintenance");

const configuredDbPath = String(process.env.RESONANSE_DB_PATH || "").trim();
const ownsTemporaryDatabase = process.env.NODE_ENV === "test" && !configuredDbPath;
const dbPath = configuredDbPath
  ? path.resolve(configuredDbPath)
  : (ownsTemporaryDatabase
    ? path.join(
      os.tmpdir(),
      `resonanse-test-${process.pid}-${crypto.randomBytes(6).toString("hex")}.db`,
    )
    : path.join(__dirname, "resonanse.db"));
const dbDirectory = path.dirname(dbPath);
fs.mkdirSync(dbDirectory, { recursive: true });

// An open failure (EMFILE, SQLITE_CANTOPEN, revoked permissions) must surface as
// a rejected promise. Without an open callback sqlite3 emits an unhandled
// "error" event on the Database object and Node terminates the whole process.
let settleOpen = null;
let databaseOpenFailed = false;
const databaseOpened = new Promise((resolve, reject) => {
  settleOpen = { resolve, reject };
});
// Nobody awaits the handle before initDatabase(), so keep the rejection observed.
databaseOpened.catch(() => {});
const db = new sqlite3.Database(dbPath, (error) => {
  if (error) {
    databaseOpenFailed = true;
    settleOpen.reject(error);
  } else {
    settleOpen.resolve(db);
  }
});
db.on("error", (error) => {
  // Runtime connection errors are reported through the failing statement's
  // callback as well; this listener only prevents the default throw.
  console.error(`[Database] SQLite connection error: ${error?.message || error}`);
});
const configuredLockPath = String(process.env.RESONANSE_DB_LOCK_PATH || "").trim();
const dbLockPath = configuredLockPath
  ? path.resolve(configuredLockPath)
  : defaultLockPath(dbPath);
let transactionTail = Promise.resolve();
const { CURRENT_SCHEMA_VERSION } = require("./schema_version");
let activeSqliteProfile = null;
let databaseLock = null;
let databaseInitialized = false;
let databaseClosed = false;

// sqlite3 may interleave statements submitted by independent Promise chains,
// even though they share one connection. Explicit BEGIN/COMMIT blocks must be
// queued as a whole or a concurrent account/catalog transaction can start
// inside another one.
function enqueueTransaction(operation) {
  const result = transactionTail.then(operation, operation);
  transactionTail = result.catch(() => {});
  return result;
}

function rawRun(sql, params = []) {
  return new Promise((resolve, reject) => {
    db.run(sql, params, function (error) {
      if (error) reject(error);
      else resolve({ changes: this.changes, lastId: this.lastID });
    });
  });
}

function rawGet(sql, params = []) {
  return new Promise((resolve, reject) => {
    db.get(sql, params, (error, row) => {
      if (error) reject(error);
      else resolve(row || null);
    });
  });
}

function rawAll(sql, params = []) {
  return new Promise((resolve, reject) => {
    db.all(sql, params, (error, rows) => {
      if (error) reject(error);
      else resolve(rows || []);
    });
  });
}

function connectionRun(connection, sql, params = []) {
  return new Promise((resolve, reject) => {
    connection.run(sql, params, function (error) {
      if (error) reject(error);
      else resolve({ changes: this.changes, lastId: this.lastID });
    });
  });
}

function connectionGet(connection, sql, params = []) {
  return new Promise((resolve, reject) => {
    connection.get(sql, params, (error, row) => {
      if (error) reject(error);
      else resolve(row || null);
    });
  });
}

function connectionAll(connection, sql, params = []) {
  return new Promise((resolve, reject) => {
    connection.all(sql, params, (error, rows) => {
      if (error) reject(error);
      else resolve(rows || []);
    });
  });
}

function closeConnection(connection) {
  return new Promise((resolve, reject) => {
    connection.close((error) => (error ? reject(error) : resolve()));
  });
}

function openTransactionConnection(filePath) {
  return new Promise((resolve, reject) => {
    const connection = new sqlite3.Database(filePath, (error) => {
      if (error) {
        // sqlite3 still emits "error" on the handle when open fails; swallow it
        // here so the failure travels as a rejection instead of killing Node.
        connection.on("error", () => {});
        reject(error);
        return;
      }
      resolve(connection);
    });
  });
}

// Transactions are serialized by enqueueTransaction, so a single dedicated
// write connection is enough. Opening one per transaction multiplied file
// descriptors (a room join, a chat message and a rate-limit consume each took
// one) and turned a transient EMFILE into a failed request at best.
let writeConnection = null;

async function discardWriteConnection() {
  const connection = writeConnection;
  writeConnection = null;
  if (!connection) return;
  await closeConnection(connection).catch(() => {});
}

async function acquireWriteConnection() {
  if (writeConnection) return writeConnection;
  const connection = await openTransactionConnection(dbPath);
  connection.on("error", (error) => {
    console.error(
      `[Database] Transaction connection error: ${error?.message || error}`,
    );
  });
  try {
    const profile = activeSqliteProfile || resolveSqliteProfile();
    await applySqliteProfile(connection, profile, { verify: false });
  } catch (error) {
    await closeConnection(connection).catch(() => {});
    throw error;
  }
  writeConnection = connection;
  return connection;
}

function withImmediateTransaction(operation) {
  return enqueueTransaction(async () => {
    if (!databaseInitialized || databaseClosed) {
      throw new Error("Database is not initialized");
    }
    const connection = await acquireWriteConnection();
    await connectionRun(connection, "BEGIN IMMEDIATE");
    try {
      const result = await operation(connection);
      await connectionRun(connection, "COMMIT");
      return result;
    } catch (error) {
      try {
        await connectionRun(connection, "ROLLBACK");
      } catch {
        // The connection's transaction state is now unknown: drop it so the
        // next transaction starts from a clean handle.
        await discardWriteConnection();
      }
      throw error;
    }
  });
}

function conflictError(code, message, details = {}) {
  const error = new Error(message);
  error.code = code;
  Object.assign(error, details);
  return error;
}

async function ensureColumn(tableName, columnName, definition) {
  const columns = await rawAll(`PRAGMA table_info(${tableName})`);
  if (!columns.some((column) => column.name === columnName)) {
    await rawRun(`ALTER TABLE ${tableName} ADD COLUMN ${columnName} ${definition}`);
  }
}

async function createMigrationBackup(fromVersion) {
  const applicationTables = await rawGet(
    `SELECT COUNT(*) AS count FROM sqlite_master
     WHERE type = 'table' AND name NOT LIKE 'sqlite_%'`,
  );
  if (Number(applicationTables?.count || 0) === 0) return null;
  const timestamp = new Date().toISOString().replace(/[:.]/g, "-");
  const backupPath = `${dbPath}.backup-v${fromVersion}-${timestamp}.sqlite3`;
  await createSqliteBackup({
    sourceConnection: db,
    sourceDatabasePath: dbPath,
    destinationPath: backupPath,
    expectedSchemaVersion: fromVersion,
    purpose: `pre-migration-v${fromVersion}-to-v${CURRENT_SCHEMA_VERSION}`,
    production: activeSqliteProfile?.production || false,
  });
  return backupPath;
}

async function migrateToVersion1() {
  // Legacy accounts may not have password/profile credentials. Those columns
  // intentionally remain nullable during upgrade: password login stays
  // disabled for such rows, while new accounts always write all fields.
  await rawRun(`CREATE TABLE IF NOT EXISTS users (
    user_id TEXT PRIMARY KEY NOT NULL,
    token_secret TEXT NOT NULL,
    ownership_hash TEXT,
    password_hash TEXT,
    username TEXT,
    nickname TEXT,
    created_at TEXT NOT NULL,
    last_login_at TEXT NOT NULL
  )`);
  await ensureColumn("users", "ownership_hash", "TEXT");
  await ensureColumn("users", "password_hash", "TEXT");
  await ensureColumn("users", "username", "TEXT");
  await ensureColumn("users", "nickname", "TEXT");

  await rawRun(`CREATE TABLE IF NOT EXISTS rooms (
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
  )`);
  await ensureColumn("rooms", "last_started_at", "INTEGER");
  await ensureColumn("rooms", "leader_id", "TEXT");

  await rawRun(`CREATE TABLE IF NOT EXISTS room_participants (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    room_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    username TEXT,
    nickname TEXT,
    joined_at TEXT NOT NULL,
    last_seen_at TEXT NOT NULL,
    FOREIGN KEY (room_id) REFERENCES rooms(room_id) ON DELETE CASCADE,
    UNIQUE(room_id, user_id)
  )`);
  await rawRun(`CREATE TABLE IF NOT EXISTS chat_messages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    room_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    username TEXT,
    nickname TEXT,
    text TEXT NOT NULL,
    timestamp TEXT NOT NULL,
    FOREIGN KEY (room_id) REFERENCES rooms(room_id) ON DELETE CASCADE
  )`);
  await rawRun(`CREATE TABLE IF NOT EXISTS catalog_tracks (
    catalog_id TEXT PRIMARY KEY NOT NULL,
    provider TEXT NOT NULL,
    provider_track_id TEXT NOT NULL,
    permalink_url TEXT NOT NULL,
    title TEXT NOT NULL,
    artist TEXT NOT NULL,
    artwork_url TEXT,
    duration_ms INTEGER,
    playback_count INTEGER,
    storage_state TEXT NOT NULL DEFAULT 'remote',
    stored_filename TEXT,
    stored_size_bytes INTEGER,
    stored_codec TEXT,
    stored_bitrate INTEGER,
    last_error TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    UNIQUE(provider, provider_track_id)
  )`);
  await ensureColumn("catalog_tracks", "playback_count", "INTEGER");
  await rawRun(`CREATE TABLE IF NOT EXISTS user_catalog_tracks (
    user_id TEXT NOT NULL,
    catalog_id TEXT NOT NULL,
    added_at TEXT NOT NULL,
    PRIMARY KEY(user_id, catalog_id),
    FOREIGN KEY(user_id) REFERENCES users(user_id) ON DELETE CASCADE,
    FOREIGN KEY(catalog_id) REFERENCES catalog_tracks(catalog_id) ON DELETE CASCADE
  )`);
  await rawRun(`CREATE TABLE IF NOT EXISTS catalog_ingestion_jobs (
    job_id TEXT PRIMARY KEY NOT NULL,
    catalog_id TEXT NOT NULL UNIQUE,
    requested_by TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'queued',
    attempts INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY(catalog_id) REFERENCES catalog_tracks(catalog_id) ON DELETE CASCADE
  )`);

  const indexes = [
    "CREATE INDEX IF NOT EXISTS idx_users_id ON users(user_id)",
    `CREATE UNIQUE INDEX IF NOT EXISTS idx_users_username
       ON users(username COLLATE NOCASE) WHERE username IS NOT NULL`,
    "CREATE INDEX IF NOT EXISTS idx_rooms_active ON rooms(is_active)",
    "CREATE INDEX IF NOT EXISTS idx_rooms_owner ON rooms(owner_id)",
    `CREATE INDEX IF NOT EXISTS idx_room_participants_room
       ON room_participants(room_id)`,
    `CREATE INDEX IF NOT EXISTS idx_chat_messages_room
       ON chat_messages(room_id, timestamp DESC)`,
    `CREATE INDEX IF NOT EXISTS idx_catalog_tracks_state
       ON catalog_tracks(storage_state, updated_at)`,
    `CREATE INDEX IF NOT EXISTS idx_user_catalog_user
       ON user_catalog_tracks(user_id, added_at DESC)`,
    `CREATE INDEX IF NOT EXISTS idx_catalog_jobs_status
       ON catalog_ingestion_jobs(status, created_at)`,
  ];
  for (const sql of indexes) await rawRun(sql);
}

async function migrateToVersion2() {
  await rawRun(`CREATE TABLE IF NOT EXISTS active_user_rooms (
    user_id TEXT PRIMARY KEY NOT NULL,
    room_id TEXT NOT NULL,
    role TEXT NOT NULL CHECK(role IN ('owner', 'participant')),
    reserved_at TEXT NOT NULL,
    FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
    FOREIGN KEY (room_id) REFERENCES rooms(room_id) ON DELETE CASCADE
  )`);
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_active_user_rooms_room ON active_user_rooms(room_id)",
  );

  // A database migration is necessarily a cold start. No WebSocket survives
  // it, so legacy active memberships are stale and must not be reserved.
  const now = new Date().toISOString();
  await rawRun(
    "UPDATE rooms SET is_active = 0, updated_at = ? WHERE is_active = 1",
    [now],
  );
  await rawRun("DELETE FROM room_participants");
  await rawRun("DELETE FROM active_user_rooms");
}

async function migrateToVersion3() {
  // Ingestion provenance is operational metadata, not a permanent account
  // reference. Keep a live requester while the account exists and anonymize it
  // automatically when that account is deleted.
  await rawRun(`CREATE TABLE catalog_ingestion_jobs_v3 (
    job_id TEXT PRIMARY KEY NOT NULL,
    catalog_id TEXT NOT NULL UNIQUE,
    requested_by TEXT,
    status TEXT NOT NULL DEFAULT 'queued',
    attempts INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY(catalog_id) REFERENCES catalog_tracks(catalog_id) ON DELETE CASCADE,
    FOREIGN KEY(requested_by) REFERENCES users(user_id) ON DELETE SET NULL
  )`);
  await rawRun(`INSERT INTO catalog_ingestion_jobs_v3 (
      job_id, catalog_id, requested_by, status, attempts, last_error,
      created_at, updated_at
    )
    SELECT job_id, catalog_id,
      CASE
        WHEN EXISTS (SELECT 1 FROM users WHERE user_id = requested_by)
          THEN requested_by
        ELSE NULL
      END,
      status, attempts, last_error, created_at, updated_at
    FROM catalog_ingestion_jobs`);
  await rawRun("DROP TABLE catalog_ingestion_jobs");
  await rawRun(
    "ALTER TABLE catalog_ingestion_jobs_v3 RENAME TO catalog_ingestion_jobs",
  );
  await rawRun(`CREATE INDEX idx_catalog_jobs_status
    ON catalog_ingestion_jobs(status, created_at)`);
}

async function migrateToVersion4() {
  await ensureColumn("catalog_tracks", "last_error_code", "TEXT");
  await ensureColumn("catalog_ingestion_jobs", "last_error_code", "TEXT");
  await ensureColumn("catalog_ingestion_jobs", "last_error_diagnostic", "TEXT");

  // Pre-v4 last_error could contain raw FFmpeg stderr, signed upstream URLs or
  // local paths. Do not carry that material forward as either public or private
  // diagnostics: replace it with the stable generic public contract.
  await rawRun(`UPDATE catalog_tracks
    SET last_error_code = 'catalog_ingestion_failed',
        last_error = 'Не удалось сохранить трек'
    WHERE last_error IS NOT NULL`);
  await rawRun(`UPDATE catalog_ingestion_jobs
    SET last_error_code = 'catalog_ingestion_failed',
        last_error = 'Не удалось сохранить трек',
        last_error_diagnostic = NULL
    WHERE last_error IS NOT NULL`);
}

async function migrateToVersion5() {
  // Keys are HMAC digests produced by auth_abuse.js. Raw usernames, invite
  // codes and client IPs must never be persisted in these operational tables.
  await rawRun(`CREATE TABLE IF NOT EXISTS auth_rate_limits (
    bucket_key TEXT PRIMARY KEY NOT NULL,
    attempts INTEGER NOT NULL CHECK(attempts >= 0),
    window_started_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )`);
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_auth_rate_limits_updated ON auth_rate_limits(updated_at)",
  );
  await rawRun(`CREATE TABLE IF NOT EXISTS signup_invites (
    code_hash TEXT PRIMARY KEY NOT NULL,
    max_uses INTEGER NOT NULL DEFAULT 1 CHECK(max_uses > 0),
    used_count INTEGER NOT NULL DEFAULT 0 CHECK(used_count >= 0),
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    disabled_at INTEGER
  )`);
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_signup_invites_expiry ON signup_invites(expires_at)",
  );
}

async function migrateToVersion6() {
  await ensureColumn("users", "suspended_until", "TEXT");
  await ensureColumn("users", "suspension_reason", "TEXT");
  await ensureColumn("users", "accepted_policy_version", "TEXT");
  await ensureColumn("users", "accepted_policy_at", "TEXT");
  await rawRun(`CREATE TABLE IF NOT EXISTS user_blocks (
    blocker_id TEXT NOT NULL,
    blocked_id TEXT NOT NULL,
    created_at TEXT NOT NULL,
    PRIMARY KEY(blocker_id, blocked_id),
    CHECK(blocker_id <> blocked_id),
    FOREIGN KEY(blocker_id) REFERENCES users(user_id) ON DELETE CASCADE,
    FOREIGN KEY(blocked_id) REFERENCES users(user_id) ON DELETE CASCADE
  )`);
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_user_blocks_blocked ON user_blocks(blocked_id)",
  );
  await rawRun(`CREATE TABLE IF NOT EXISTS abuse_reports (
    report_id TEXT PRIMARY KEY NOT NULL,
    reporter_id TEXT,
    reported_user_id TEXT,
    room_id TEXT,
    message_id INTEGER,
    category TEXT NOT NULL,
    comment TEXT,
    evidence_text TEXT,
    status TEXT NOT NULL DEFAULT 'open'
      CHECK(status IN ('open', 'reviewed', 'actioned', 'dismissed')),
    created_at TEXT NOT NULL,
    resolved_at TEXT,
    resolution_note TEXT,
    FOREIGN KEY(reporter_id) REFERENCES users(user_id) ON DELETE SET NULL,
    FOREIGN KEY(reported_user_id) REFERENCES users(user_id) ON DELETE SET NULL,
    FOREIGN KEY(room_id) REFERENCES rooms(room_id) ON DELETE SET NULL,
    FOREIGN KEY(message_id) REFERENCES chat_messages(id) ON DELETE SET NULL
  )`);
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_abuse_reports_status ON abuse_reports(status, created_at)",
  );
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_abuse_reports_reporter ON abuse_reports(reporter_id, created_at)",
  );
  await rawRun(
    "CREATE INDEX IF NOT EXISTS idx_abuse_reports_target ON abuse_reports(reported_user_id, created_at)",
  );
}

// Recovery keys and signup invites were removed from the product. Their storage
// is dropped so a stale ownership hash cannot authenticate anything and the
// invite table cannot be revived by a future caller.
//
// `ownership_hash` is a bcrypt verifier of a credential the client no longer
// holds, so dropping it destroys nothing recoverable. DROP COLUMN needs SQLite
// 3.35+ and an unindexed column; both hold here. The pre-migration backup
// created by initDatabase covers the operator regardless.
async function migrateToVersion7() {
  await rawRun("DROP TABLE IF EXISTS signup_invites");
  const columns = await rawAll("PRAGMA table_info(users)");
  if (columns.some((column) => column.name === "ownership_hash")) {
    await rawRun("ALTER TABLE users DROP COLUMN ownership_hash");
  }
}

// Indexes for the write and cleanup paths. Every entry below was confirmed as a
// full table SCAN by EXPLAIN QUERY PLAN and measured on a synthetic database at
// production row counts (40k messages, 40k reports, 20k tracks).
//
// The load-bearing ones are the foreign keys pointing INTO chat_messages and
// catalog_tracks: SQLite has to prove no child row references a deleted parent,
// and without an index on the child column that proof is a full scan of the
// child table on every single deleted row. The chat trim runs in the same
// transaction as every INSERT, so an unindexed abuse_reports(message_id) taxed
// each chat message with a 40k-row scan.
//
// Two existing indexes are dropped as pure write overhead:
//   * idx_users_id duplicates the users(user_id) PRIMARY KEY.
//   * idx_room_participants_room is a prefix of UNIQUE(room_id, user_id), which
//     SQLite can already use for room_id lookups.
// idx_rooms_active is replaced by a (is_active, updated_at) covering pair so the
// old-room cleanup stops scanning deactivated rooms.
const VERSION8_INDEXES = Object.freeze([
  // FK child columns referencing chat_messages / rooms.
  "CREATE INDEX IF NOT EXISTS idx_abuse_reports_message ON abuse_reports(message_id)",
  "CREATE INDEX IF NOT EXISTS idx_abuse_reports_room ON abuse_reports(room_id)",
  // Account export and the abuse-report evidence lookup filter by author.
  `CREATE INDEX IF NOT EXISTS idx_chat_messages_user
     ON chat_messages(user_id, timestamp, id)`,
  // FK child column referencing catalog_tracks; drives the prune sweep.
  "CREATE INDEX IF NOT EXISTS idx_user_catalog_track ON user_catalog_tracks(catalog_id)",
  // Shared-file reference counting before a stored MP3 may be deleted.
  `CREATE INDEX IF NOT EXISTS idx_catalog_tracks_file
     ON catalog_tracks(stored_filename) WHERE stored_filename IS NOT NULL`,
  // Per-account active ingestion quota.
  `CREATE INDEX IF NOT EXISTS idx_catalog_jobs_requester
     ON catalog_ingestion_jobs(requested_by, status)`,
  // Room cleanup filters is_active AND orders/filters by updated_at.
  "CREATE INDEX IF NOT EXISTS idx_rooms_active_updated ON rooms(is_active, updated_at)",
]);

const VERSION8_REDUNDANT_INDEXES = Object.freeze([
  "idx_users_id",
  "idx_room_participants_room",
  "idx_rooms_active",
]);

async function migrateToVersion8() {
  for (const sql of VERSION8_INDEXES) await rawRun(sql);
  for (const name of VERSION8_REDUNDANT_INDEXES) {
    await rawRun(`DROP INDEX IF EXISTS ${name}`);
  }
  // The query planner uses sqlite_stat1 to choose between these indexes and a
  // scan. Without it every decision is made from hardcoded guesses.
  await rawRun("ANALYZE");
}

// Versioned, transactional schema upgrade. Every pre-versioned database is
// backed up before its first mutation so a failed application upgrade remains
// recoverable without guessing the previous schema.
function initDatabase() {
  return enqueueTransaction(async () => {
    if (databaseClosed) throw new Error("Database connection is already closed");
    if (databaseInitialized) return activeSqliteProfile;
    // Rejects with the real SQLite open error instead of letting the connection
    // emit an unhandled "error" event that would abort the process.
    await databaseOpened;
    activeSqliteProfile = resolveSqliteProfile();
    databaseLock = acquireDatabaseLock(dbLockPath, {
      hardenDirectory: activeSqliteProfile.production,
    });
    try {
      await applySqliteProfile(db, activeSqliteProfile, { enableWal: true });
      hardenDatabaseStorage(dbPath, { production: activeSqliteProfile.production });
      const versionRow = await rawGet("PRAGMA user_version");
      const currentVersion = Number(versionRow?.user_version || 0);
      if (currentVersion > CURRENT_SCHEMA_VERSION) {
        throw new Error(
          `Database schema v${currentVersion} is newer than supported v${CURRENT_SCHEMA_VERSION}`,
        );
      }
      if (currentVersion !== CURRENT_SCHEMA_VERSION) {
        const backupPath = await createMigrationBackup(currentVersion);
        await rawRun("BEGIN IMMEDIATE");
        try {
          if (currentVersion < 1) {
            await migrateToVersion1();
            await rawRun("PRAGMA user_version = 1");
          }
          if (currentVersion < 2) {
            await migrateToVersion2();
            await rawRun("PRAGMA user_version = 2");
          }
          if (currentVersion < 3) {
            await migrateToVersion3();
            await rawRun("PRAGMA user_version = 3");
          }
          if (currentVersion < 4) {
            await migrateToVersion4();
            await rawRun("PRAGMA user_version = 4");
          }
          if (currentVersion < 5) {
            await migrateToVersion5();
            await rawRun("PRAGMA user_version = 5");
          }
          if (currentVersion < 6) {
            await migrateToVersion6();
            await rawRun("PRAGMA user_version = 6");
          }
          if (currentVersion < 7) {
            await migrateToVersion7();
            await rawRun("PRAGMA user_version = 7");
          }
          if (currentVersion < 8) {
            await migrateToVersion8();
            await rawRun("PRAGMA user_version = 8");
          }
          await rawRun("COMMIT");
          console.log(
            `[Database] Schema migrated v${currentVersion} -> v${CURRENT_SCHEMA_VERSION}` +
              (backupPath ? ` | backup=${path.basename(backupPath)}` : ""),
          );
        } catch (error) {
          await rawRun("ROLLBACK").catch(() => {});
          throw error;
        }
      }
      databaseInitialized = true;
      hardenDatabaseStorage(dbPath, { production: activeSqliteProfile.production });
      return activeSqliteProfile;
    } catch (error) {
      databaseLock?.release();
      databaseLock = null;
      activeSqliteProfile = null;
      throw error;
    }
  });
}

// Создать комнату
function createRoom(roomData) {
  return withImmediateTransaction(async (connection) => {
    const {
      roomId,
      name,
      ownerId,
      isPrivate,
      passwordHash,
      maxActiveRooms,
    } = roomData;
    const now = new Date().toISOString();

    if (Number.isInteger(maxActiveRooms) && maxActiveRooms > 0) {
      const count = await connectionGet(
        connection,
        "SELECT COUNT(*) AS count FROM rooms WHERE is_active = 1",
      );
      if (Number(count?.count || 0) >= maxActiveRooms) {
        throw conflictError("ACTIVE_ROOM_LIMIT", "Active room limit reached");
      }
    }

    await connectionRun(
      connection,
      `INSERT INTO rooms (
         room_id, name, owner_id, is_private, password_hash, leader_id,
         created_at, updated_at
       )
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        roomId,
        name,
        ownerId,
        isPrivate ? 1 : 0,
        passwordHash,
        ownerId,
        now,
        now,
      ],
    );
    try {
      await connectionRun(
        connection,
        `INSERT INTO active_user_rooms (user_id, room_id, role, reserved_at)
         VALUES (?, ?, 'owner', ?)`,
        [ownerId, roomId, now],
      );
    } catch (error) {
      if (error.code === "SQLITE_CONSTRAINT") {
        const existing = await connectionGet(
          connection,
          "SELECT room_id FROM active_user_rooms WHERE user_id = ?",
          [ownerId],
        );
        throw conflictError(
          "USER_ACTIVE_ROOM_CONFLICT",
          "Owner already has an active room",
          { activeRoomId: existing?.room_id || null },
        );
      }
      throw error;
    }
    return { roomId, name };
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

// The room-creation limit needs one number, not the joined list. COUNT(*) over
// idx_rooms_active_updated skips the LEFT JOIN, the GROUP BY and the temporary
// b-tree that the full listing builds.
function countActiveRooms() {
  return rawGet("SELECT COUNT(*) AS count FROM rooms WHERE is_active = 1")
    .then((row) => Number(row?.count || 0));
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

// Обновить состояние только существующей активной комнаты. Нулевое число
// изменений означает stale runtime и не должно считаться успешной записью.
async function updateRoomState(roomId, state) {
  const { currentTrack, isPlaying, position, lastStartedAt, leaderId } = state;
  const result = await rawRun(
    `UPDATE rooms
     SET current_track = ?, is_playing = ?, position = ?, last_started_at = ?, leader_id = ?, updated_at = ?
     WHERE room_id = ? AND is_active = 1`,
    [
      currentTrack,
      isPlaying ? 1 : 0,
      position,
      lastStartedAt,
      leaderId,
      new Date().toISOString(),
      roomId,
    ],
  );
  if (result.changes !== 1) {
    throw conflictError("ROOM_NOT_ACTIVE", "Room is not active");
  }
}

// Добавить участника в комнату
function addParticipant(roomId, userId, username, nickname, options = {}) {
  return withImmediateTransaction(async (connection) => {
    const now = new Date().toISOString();
    const room = await connectionGet(
      connection,
      "SELECT room_id, owner_id, is_active FROM rooms WHERE room_id = ?",
      [roomId],
    );
    if (!room || room.is_active !== 1) {
      throw conflictError("ROOM_NOT_ACTIVE", "Room is not active");
    }

    const reservation = await connectionGet(
      connection,
      "SELECT room_id, role FROM active_user_rooms WHERE user_id = ?",
      [userId],
    );
    if (reservation && reservation.room_id !== roomId) {
      throw conflictError(
        "USER_ACTIVE_ROOM_CONFLICT",
        "User already has an active room",
        { activeRoomId: reservation.room_id },
      );
    }

    const existingParticipant = await connectionGet(
      connection,
      `SELECT joined_at FROM room_participants
       WHERE room_id = ? AND user_id = ?`,
      [roomId, userId],
    );
    const maxParticipants = options.maxParticipants;
    if (!existingParticipant && Number.isInteger(maxParticipants) && maxParticipants > 0) {
      const occupancy = await connectionGet(
        connection,
        `SELECT COUNT(*) AS participant_count,
                MAX(CASE WHEN user_id = ? THEN 1 ELSE 0 END) AS owner_present
         FROM room_participants WHERE room_id = ?`,
        [room.owner_id, roomId],
      );
      const participantCount = Number(occupancy?.participant_count || 0);
      const ownerSlot = occupancy?.owner_present ? 0 : 1;
      if (userId !== room.owner_id && participantCount + ownerSlot >= maxParticipants) {
        throw conflictError("ROOM_FULL", "Room participant limit reached");
      }
      if (userId === room.owner_id && participantCount >= maxParticipants) {
        throw conflictError("ROOM_FULL", "Room participant limit reached");
      }
    }

    if (!reservation) {
      await connectionRun(
        connection,
        `INSERT INTO active_user_rooms (user_id, room_id, role, reserved_at)
         VALUES (?, ?, 'participant', ?)`,
        [userId, roomId, now],
      );
    }

    await connectionRun(
      connection,
      `INSERT INTO room_participants (room_id, user_id, username, nickname, joined_at, last_seen_at)
       VALUES (?, ?, ?, ?, ?, ?)
       ON CONFLICT(room_id, user_id) DO UPDATE SET
         username = excluded.username,
         nickname = excluded.nickname,
         last_seen_at = excluded.last_seen_at`,
      [roomId, userId, username, nickname, now, now],
    );
    return { joinedAt: existingParticipant?.joined_at || now };
  });
}

// Удалить участника из комнаты
function removeParticipant(roomId, userId) {
  return withImmediateTransaction(async (connection) => {
    await connectionRun(
      connection,
      "DELETE FROM room_participants WHERE room_id = ? AND user_id = ?",
      [roomId, userId],
    );
    await connectionRun(
      connection,
      `DELETE FROM active_user_rooms
       WHERE room_id = ? AND user_id = ? AND role != 'owner'`,
      [roomId, userId],
    );
  });
}

// Последний socket текущего лидера должен одновременно удалить membership и
// записать преемника. Иначе process может упасть между двумя операциями и
// оставить активную комнату со старым, уже отсутствующим лидером.
function removeParticipantAndTransferLeadership(roomId, userId, state) {
  return withImmediateTransaction(async (connection) => {
    const room = await connectionGet(
      connection,
      "SELECT leader_id, is_active FROM rooms WHERE room_id = ?",
      [roomId],
    );
    if (!room || room.is_active !== 1) {
      throw conflictError("ROOM_NOT_ACTIVE", "Room is not active");
    }
    if (room.leader_id !== userId) {
      throw conflictError("ROOM_LEADER_CONFLICT", "Room leader changed");
    }

    const removed = await connectionRun(
      connection,
      "DELETE FROM room_participants WHERE room_id = ? AND user_id = ?",
      [roomId, userId],
    );
    if (removed.changes !== 1) {
      throw conflictError(
        "ROOM_PARTICIPANT_MISSING",
        "Room participant is missing",
      );
    }
    await connectionRun(
      connection,
      `DELETE FROM active_user_rooms
       WHERE room_id = ? AND user_id = ? AND role != 'owner'`,
      [roomId, userId],
    );

    const successor = await connectionGet(
      connection,
      `SELECT user_id, username, nickname, joined_at
       FROM room_participants
       WHERE room_id = ?
       ORDER BY joined_at ASC, id ASC
       LIMIT 1`,
      [roomId],
    );
    if (!successor) {
      throw conflictError(
        "ROOM_SUCCESSOR_MISSING",
        "Room has no leadership successor",
      );
    }

    const updated = await connectionRun(
      connection,
      `UPDATE rooms
       SET current_track = ?, is_playing = ?, position = ?, last_started_at = ?,
           leader_id = ?, updated_at = ?
       WHERE room_id = ? AND is_active = 1 AND leader_id = ?`,
      [
        state.currentTrack,
        state.isPlaying ? 1 : 0,
        state.position,
        state.lastStartedAt,
        successor.user_id,
        new Date().toISOString(),
        roomId,
        userId,
      ],
    );
    if (updated.changes !== 1) {
      throw conflictError("ROOM_LEADER_CONFLICT", "Room leader changed");
    }
    return successor;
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
      `SELECT user_id, username, nickname, joined_at
       FROM room_participants
       WHERE room_id = ?
       ORDER BY joined_at ASC, id ASC`,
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
//
// Deliberately not called from the WebSocket hot path: no query reads
// last_seen_at, so writing it per frame cost an autocommit WAL fsync for
// nothing. The column is set on join/rejoin by addParticipant and stays as
// operational provenance. Kept for admin tooling that may want to touch it.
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
  return withImmediateTransaction(async (connection) => {
    const inserted = await connectionRun(
      connection,
      `INSERT INTO chat_messages (room_id, user_id, username, nickname, text, timestamp)
       VALUES (?, ?, ?, ?, ?, ?)`,
      [roomId, userId, username, nickname, text, timestamp],
    );
    await connectionRun(
      connection,
      `DELETE FROM chat_messages
       WHERE room_id = ? AND id NOT IN (
         SELECT id FROM chat_messages
         WHERE room_id = ?
         ORDER BY timestamp DESC, id DESC
         LIMIT 100
      )`,
      [roomId, roomId],
    );
    return inserted.lastId;
  });
}

// Получить историю чата (последние N сообщений)
function getChatHistory(roomId, limit = 100, viewerId = null) {
  return new Promise((resolve, reject) => {
    db.all(
      `SELECT cm.id AS message_id, cm.user_id, cm.username, cm.nickname,
              cm.text, cm.timestamp
       FROM chat_messages cm
       WHERE cm.room_id = ?
         AND (? IS NULL OR NOT EXISTS (
           SELECT 1 FROM user_blocks ub
           WHERE ub.blocker_id = ? AND ub.blocked_id = cm.user_id
         ))
       ORDER BY cm.timestamp DESC, cm.id DESC
       LIMIT ?`,
      [roomId, viewerId, viewerId, limit],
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
  return withImmediateTransaction(async (connection) => {
    const now = new Date().toISOString();
    await connectionRun(
      connection,
      "UPDATE rooms SET is_active = 0, updated_at = ? WHERE room_id = ?",
      [now, roomId],
    );
    await connectionRun(
      connection,
      "DELETE FROM room_participants WHERE room_id = ?",
      [roomId],
    );
    await connectionRun(
      connection,
      "DELETE FROM active_user_rooms WHERE room_id = ?",
      [roomId],
    );
  });
}

// Получить активную комнату пользователя
function getUserActiveRoom(userId) {
  return new Promise((resolve, reject) => {
    db.get(
      `SELECT r.room_id, r.name
       FROM active_user_rooms aur
       INNER JOIN rooms r ON r.room_id = aur.room_id
       WHERE aur.user_id = ? AND r.is_active = 1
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
  return withImmediateTransaction(async (connection) => {
    const now = new Date().toISOString();
    const update = await connectionRun(
      connection,
      "UPDATE rooms SET is_active = 0, updated_at = ? WHERE is_active = 1",
      [now],
    );
    await connectionRun(connection, "DELETE FROM room_participants");
    await connectionRun(connection, "DELETE FROM active_user_rooms");
    console.log(
      `[Database] Deactivated ${update.changes} stale active rooms on startup`,
    );
    return update.changes;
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

function createPasswordUser({
  userId,
  tokenSecret,
  passwordHash,
  username,
  nickname,
  acceptedPolicyVersion = null,
}) {
  return withImmediateTransaction(async (connection) => {
    const now = new Date().toISOString();
    const inserted = await connectionRun(
      connection,
      `INSERT INTO users (
         user_id, token_secret, password_hash,
         username, nickname, created_at, last_login_at,
         accepted_policy_version, accepted_policy_at
       ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        userId,
        tokenSecret,
        passwordHash,
        username,
        nickname,
        now,
        now,
        acceptedPolicyVersion,
        acceptedPolicyVersion ? now : null,
      ],
    );
    return { userId, tokenSecret, created: inserted.changes === 1 };
  });
}

function consumeAuthRateLimits(buckets, at = Date.now()) {
  return withImmediateTransaction(async (connection) => {
    for (const bucket of buckets) {
      const current = await connectionGet(
        connection,
        `SELECT attempts, window_started_at
         FROM auth_rate_limits WHERE bucket_key = ?`,
        [bucket.key],
      );
      const windowExpired = !current ||
        at - current.window_started_at >= bucket.windowMs;
      if (windowExpired) {
        await connectionRun(
          connection,
          `INSERT INTO auth_rate_limits (
             bucket_key, attempts, window_started_at, updated_at
           ) VALUES (?, 1, ?, ?)
           ON CONFLICT(bucket_key) DO UPDATE SET
             attempts = 1,
             window_started_at = excluded.window_started_at,
             updated_at = excluded.updated_at`,
          [bucket.key, at, at],
        );
        continue;
      }
      if (current.attempts >= bucket.limit) {
        throw conflictError(
          "AUTH_RATE_LIMIT",
          "Persistent authentication rate limit reached",
          {
            retryAfterMs: Math.max(
              1,
              current.window_started_at + bucket.windowMs - at,
            ),
          },
        );
      }
      await connectionRun(
        connection,
        `UPDATE auth_rate_limits
         SET attempts = attempts + 1, updated_at = ?
         WHERE bucket_key = ?`,
        [at, bucket.key],
      );
    }
  });
}

function clearAuthRateLimits(bucketKeys) {
  const keys = [...new Set(bucketKeys || [])];
  if (keys.length === 0) return Promise.resolve();
  const placeholders = keys.map(() => "?").join(", ");
  return rawRun(
    `DELETE FROM auth_rate_limits WHERE bucket_key IN (${placeholders})`,
    keys,
  );
}

function cleanupAuthRateLimits(cutoff = Date.now() - 7 * 24 * 60 * 60 * 1000) {
  return rawRun(
    "DELETE FROM auth_rate_limits WHERE updated_at < ?",
    [cutoff],
  ).then((result) => result.changes);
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
      `SELECT user_id, token_secret, password_hash,
              username, nickname
       FROM users WHERE user_id = ?`,
      [userId],
      (err, row) => {
        if (err) reject(err);
        else resolve(row || null);
      },
    );
  });
}

function getUserAuthByUsername(username) {
  return new Promise((resolve, reject) => {
    db.get(
      `SELECT user_id, token_secret, password_hash,
              username, nickname
       FROM users WHERE username = ? COLLATE NOCASE`,
      [username],
      (err, row) => {
        if (err) reject(err);
        else resolve(row || null);
      },
    );
  });
}

function updatePasswordCredentials({
  userId,
  expectedPasswordHash,
  expectedTokenSecret,
  passwordHash,
  tokenSecret,
}) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      `UPDATE users
       SET password_hash = ?, token_secret = ?, last_login_at = ?
       WHERE user_id = ? AND password_hash IS ? AND token_secret = ?`,
      [
        passwordHash,
        tokenSecret,
        now,
        userId,
        expectedPasswordHash,
        expectedTokenSecret,
      ],
      function (err) {
        if (err) reject(err);
        else resolve(this.changes === 1);
      },
    );
  });
}

function getUserProfile(userId) {
  return new Promise((resolve, reject) => {
    db.get(`SELECT user_id, username, nickname, created_at,
                   accepted_policy_version, accepted_policy_at,
                   password_hash IS NOT NULL AS has_password
            FROM users WHERE user_id = ?`, [userId],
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

function evaluateModerationState(row, at = new Date()) {
  if (!row) return null;
  const suspendedUntil = row.suspended_until
    ? Date.parse(row.suspended_until)
    : Number.NaN;
  return {
    suspended: Number.isFinite(suspendedUntil) && suspendedUntil > at.getTime(),
    suspendedUntil: row.suspended_until || null,
    reason: row.suspension_reason || null,
  };
}

function getUserModerationState(userId, at = new Date()) {
  return rawGet(
    `SELECT suspended_until, suspension_reason
     FROM users WHERE user_id = ?`,
    [userId],
  ).then((row) => evaluateModerationState(row, at));
}

// Token verification and the suspension check read the same users row. Fetching
// both columns once turns every authenticated request from two SELECTs into one.
function getUserAuthContext(userId) {
  return rawGet(
    `SELECT token_secret, suspended_until, suspension_reason
     FROM users WHERE user_id = ?`,
    [userId],
  );
}

function setUserSuspension(userId, suspendedUntil, reason) {
  return rawRun(
    `UPDATE users
     SET suspended_until = ?, suspension_reason = ?
     WHERE user_id = ?`,
    [suspendedUntil, reason, userId],
  ).then((result) => result.changes === 1);
}

function clearUserSuspension(userId) {
  return rawRun(
    `UPDATE users
     SET suspended_until = NULL, suspension_reason = NULL
     WHERE user_id = ?`,
    [userId],
  ).then((result) => result.changes === 1);
}

function blockUser(blockerId, blockedId) {
  return withImmediateTransaction(async (connection) => {
    if (blockerId === blockedId) {
      throw conflictError("BLOCK_SELF", "A user cannot block their own account");
    }
    const target = await connectionGet(
      connection,
      "SELECT 1 AS present FROM users WHERE user_id = ?",
      [blockedId],
    );
    if (!target) {
      throw conflictError("BLOCK_TARGET_NOT_FOUND", "Block target does not exist");
    }
    const inserted = await connectionRun(
      connection,
      `INSERT INTO user_blocks (blocker_id, blocked_id, created_at)
       VALUES (?, ?, ?)
       ON CONFLICT(blocker_id, blocked_id) DO NOTHING`,
      [blockerId, blockedId, new Date().toISOString()],
    );
    return inserted.changes === 1;
  });
}

function unblockUser(blockerId, blockedId) {
  return rawRun(
    "DELETE FROM user_blocks WHERE blocker_id = ? AND blocked_id = ?",
    [blockerId, blockedId],
  ).then((result) => result.changes === 1);
}

function getBlockedUsers(blockerId) {
  return rawAll(
    `SELECT ub.blocked_id AS user_id, u.username, u.nickname, ub.created_at
     FROM user_blocks ub
     LEFT JOIN users u ON u.user_id = ub.blocked_id
     WHERE ub.blocker_id = ?
     ORDER BY ub.created_at DESC`,
    [blockerId],
  );
}

// A report is only accepted for a room the reporter actually took part in.
// Ownership and current membership are the normal cases; authorship of a
// message in that room covers a reporter who already left, so leaving a room
// does not silently make its abuse unreportable.
async function reporterSawRoom(connection, reporterId, roomId) {
  if (!reporterId || !roomId) return false;
  const membership = await connectionGet(
    connection,
    `SELECT 1 AS present FROM rooms
     WHERE room_id = ? AND owner_id = ?
     UNION ALL
     SELECT 1 AS present FROM room_participants
     WHERE room_id = ? AND user_id = ?
     UNION ALL
     SELECT 1 AS present FROM chat_messages
     WHERE room_id = ? AND user_id = ?
     LIMIT 1`,
    [roomId, reporterId, roomId, reporterId, roomId, reporterId],
  );
  return Boolean(membership);
}

function createAbuseReport({
  reporterId,
  reportedUserId = null,
  roomId = null,
  messageId = null,
  category,
  comment = null,
}) {
  return withImmediateTransaction(async (connection) => {
    if (reportedUserId === reporterId) {
      throw conflictError("REPORT_SELF", "A user cannot report their own account");
    }

    let targetUserId = reportedUserId;
    let effectiveRoomId = roomId;
    let evidenceText = null;
    let effectiveMessageId = messageId;
    if (messageId !== null) {
      const message = await connectionGet(
        connection,
        `SELECT id, room_id, user_id, text
         FROM chat_messages WHERE id = ?`,
        [messageId],
      );
      // Membership is checked before anything about the message is revealed.
      // Otherwise REPORT_TARGET_MISMATCH vs REPORT_CONTEXT_NOT_FOUND told any
      // authenticated account who wrote an arbitrary message id.
      if (message && !(await reporterSawRoom(
        connection,
        reporterId,
        message.room_id,
      ))) {
        throw conflictError(
          "REPORT_CONTEXT_NOT_FOUND",
          "Reported message does not exist in that room",
        );
      }
      if (!message || (roomId && message.room_id !== roomId)) {
        throw conflictError(
          "REPORT_CONTEXT_NOT_FOUND",
          "Reported message does not exist in that room",
        );
      }
      if (targetUserId && targetUserId !== message.user_id) {
        throw conflictError(
          "REPORT_TARGET_MISMATCH",
          "Reported user does not own that message",
        );
      }
      targetUserId = message.user_id;
      effectiveRoomId = message.room_id;
      effectiveMessageId = message.id;
      evidenceText = message.text;
    }

    if (targetUserId) {
      const target = await connectionGet(
        connection,
        "SELECT 1 AS present FROM users WHERE user_id = ?",
        [targetUserId],
      );
      if (!target) {
        throw conflictError("REPORT_TARGET_NOT_FOUND", "Reported user does not exist");
      }
    }
    if (effectiveRoomId) {
      const room = await connectionGet(
        connection,
        "SELECT 1 AS present FROM rooms WHERE room_id = ?",
        [effectiveRoomId],
      );
      if (!room) {
        throw conflictError("REPORT_CONTEXT_NOT_FOUND", "Reported room does not exist");
      }
      if (!(await reporterSawRoom(connection, reporterId, effectiveRoomId))) {
        throw conflictError(
          "REPORT_CONTEXT_NOT_FOUND",
          "Reported room does not exist",
        );
      }
    }
    if (!targetUserId && !effectiveRoomId && effectiveMessageId === null) {
      throw conflictError("REPORT_CONTEXT_REQUIRED", "Report context is required");
    }

    const reportId = crypto.randomUUID();
    const createdAt = new Date().toISOString();
    await connectionRun(
      connection,
      `INSERT INTO abuse_reports (
         report_id, reporter_id, reported_user_id, room_id, message_id,
         category, comment, evidence_text, status, created_at
       ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'open', ?)`,
      [
        reportId,
        reporterId,
        targetUserId,
        effectiveRoomId,
        effectiveMessageId,
        category,
        comment,
        evidenceText,
        createdAt,
      ],
    );
    return { reportId, createdAt };
  });
}

function listAbuseReports({ status = null, limit = 100 } = {}) {
  const where = status ? "WHERE ar.status = ?" : "";
  const params = status ? [status, limit] : [limit];
  return rawAll(
    `SELECT ar.report_id, ar.reporter_id, ar.reported_user_id, ar.room_id,
            ar.message_id, ar.category, ar.comment, ar.evidence_text,
            ar.status, ar.created_at, ar.resolved_at, ar.resolution_note
     FROM abuse_reports ar
     ${where}
     ORDER BY ar.created_at ASC
     LIMIT ?`,
    params,
  );
}

function updateAbuseReport(reportId, status, resolutionNote = null) {
  const resolvedAt = status === "open" ? null : new Date().toISOString();
  return rawRun(
    `UPDATE abuse_reports
     SET status = ?, resolved_at = ?, resolution_note = ?
     WHERE report_id = ?`,
    [status, resolvedAt, resolutionNote, reportId],
  ).then((result) => result.changes === 1);
}

function cleanupAbuseReports({
  resolvedBefore = new Date(Date.now() - 90 * 24 * 60 * 60 * 1000),
  createdBefore = new Date(Date.now() - 365 * 24 * 60 * 60 * 1000),
} = {}) {
  return rawRun(
    `DELETE FROM abuse_reports
     WHERE (resolved_at IS NOT NULL AND resolved_at < ?)
        OR created_at < ?`,
    [resolvedBefore.toISOString(), createdBefore.toISOString()],
  ).then((result) => result.changes);
}

// Read-only export. It used to take BEGIN IMMEDIATE — a write lock — for an
// operation that only reads, so exporting a large account blocked every room
// write for its whole duration. BEGIN DEFERRED gives the same point-in-time
// snapshot (a WAL reader sees one consistent view) without acquiring the write
// lock. It still occupies the transaction queue, so the export stays bounded by
// LIMIT and the overflow guard.
function getUserDataExport(userId, maxRowsPerSection = 5000) {
  return enqueueTransaction(async () => {
    if (!databaseInitialized || databaseClosed) {
      throw new Error("Database is not initialized");
    }
    const connection = await openTransactionConnection(dbPath);
    try {
      const profile = activeSqliteProfile || resolveSqliteProfile();
      await applySqliteProfile(connection, profile, { verify: false });
      await connectionRun(connection, "BEGIN DEFERRED");
      try {
        const result = await readUserDataExport(
          connection,
          userId,
          maxRowsPerSection,
        );
        await connectionRun(connection, "COMMIT");
        return result;
      } catch (error) {
        await connectionRun(connection, "ROLLBACK").catch(() => {});
        throw error;
      }
    } finally {
      await closeConnection(connection).catch(() => {});
    }
  });
}

async function readUserDataExport(connection, userId, maxRowsPerSection) {
  const profile = await connectionGet(
    connection,
    `SELECT user_id, username, nickname, created_at, last_login_at,
            suspended_until, suspension_reason, accepted_policy_version,
            accepted_policy_at
     FROM users WHERE user_id = ?`,
    [userId],
  );
  if (!profile) return null;
  const [rooms, messages, catalog, blocks, reports] = await Promise.all([
    connectionAll(
      connection,
      `SELECT room_id, name, is_private, created_at, updated_at, is_active
       FROM rooms WHERE owner_id = ? ORDER BY created_at ASC LIMIT ?`,
      [userId, maxRowsPerSection + 1],
    ),
    connectionAll(
      connection,
      `SELECT id AS message_id, room_id, text, timestamp
       FROM chat_messages WHERE user_id = ? ORDER BY timestamp ASC, id ASC LIMIT ?`,
      [userId, maxRowsPerSection + 1],
    ),
    connectionAll(
      connection,
      `SELECT uct.catalog_id, uct.added_at, ct.provider, ct.title, ct.artist,
              ct.permalink_url, ct.storage_state
       FROM user_catalog_tracks uct
       INNER JOIN catalog_tracks ct ON ct.catalog_id = uct.catalog_id
       WHERE uct.user_id = ? ORDER BY uct.added_at ASC LIMIT ?`,
      [userId, maxRowsPerSection + 1],
    ),
    connectionAll(
      connection,
      `SELECT blocked_id AS user_id, created_at
       FROM user_blocks WHERE blocker_id = ? ORDER BY created_at ASC LIMIT ?`,
      [userId, maxRowsPerSection + 1],
    ),
    connectionAll(
      connection,
      `SELECT report_id, reported_user_id, room_id, message_id, category,
              comment, status, created_at, resolved_at, resolution_note
       FROM abuse_reports WHERE reporter_id = ? ORDER BY created_at ASC LIMIT ?`,
      [userId, maxRowsPerSection + 1],
    ),
  ]);
  const sections = { rooms, messages, catalog, blocks, reports };
  const exportOverflow = Object.values(sections).some(
    (rows) => rows.length > maxRowsPerSection,
  );
  return {
    profile,
    ...Object.fromEntries(
      Object.entries(sections).map(([name, rows]) => [
        name,
        rows.slice(0, maxRowsPerSection),
      ]),
    ),
    exportOverflow,
  };
}

function deleteUserAccount(userId) {
  return withImmediateTransaction(async (connection) => {
    const user = await connectionGet(
      connection,
      "SELECT 1 AS present FROM users WHERE user_id = ?",
      [userId],
    );
    if (!user) return { deleted: false, filenames: [], deletedCatalogIds: [] };

    const catalogCandidates = await connectionAll(
      connection,
      `SELECT ct.catalog_id, ct.stored_filename
       FROM catalog_tracks ct
       INNER JOIN user_catalog_tracks uct ON uct.catalog_id = ct.catalog_id
       WHERE uct.user_id = ?`,
      [userId],
    );

    // Account erasure removes authored chat content instead of leaving a
    // linkable user id, username or nickname in rooms owned by other users.
    await connectionRun(
      connection,
      "DELETE FROM chat_messages WHERE user_id = ?",
      [userId],
    );
    await connectionRun(
      connection,
      "DELETE FROM room_participants WHERE user_id = ?",
      [userId],
    );
    await connectionRun(
      connection,
      "DELETE FROM active_user_rooms WHERE user_id = ?",
      [userId],
    );
    await connectionRun(
      connection,
      "DELETE FROM user_catalog_tracks WHERE user_id = ?",
      [userId],
    );
    // Reports remain as short-lived moderation records, but erasure strips
    // free-form/evidence content linked to the deleted account immediately.
    await connectionRun(
      connection,
      `UPDATE abuse_reports
       SET comment = NULL, evidence_text = NULL
       WHERE reporter_id = ? OR reported_user_id = ?`,
      [userId, userId],
    );
    const deletedCatalogIds = [];
    for (const track of catalogCandidates) {
      const trackDeletion = await connectionRun(
        connection,
        `DELETE FROM catalog_tracks
         WHERE catalog_id = ? AND NOT EXISTS (
           SELECT 1 FROM user_catalog_tracks
           WHERE user_catalog_tracks.catalog_id = catalog_tracks.catalog_id
         )`,
        [track.catalog_id],
      );
      if (trackDeletion.changes > 0) deletedCatalogIds.push(track.catalog_id);
    }
    await connectionRun(
      connection,
      "DELETE FROM rooms WHERE owner_id = ?",
      [userId],
    );
    const deletion = await connectionRun(
      connection,
      "DELETE FROM users WHERE user_id = ?",
      [userId],
    );

    const filenames = [];
    for (const filename of new Set(
      catalogCandidates.map((track) => track.stored_filename).filter(Boolean),
    )) {
      const references = await connectionGet(
        connection,
        "SELECT COUNT(*) AS count FROM catalog_tracks WHERE stored_filename = ?",
        [filename],
      );
      if (Number(references?.count || 0) === 0) filenames.push(filename);
    }
    return {
      deleted: deletion.changes > 0,
      filenames,
      deletedCatalogIds,
    };
  });
}

// --- Музыкальный каталог ---

const CATALOG_TRACK_UPSERT_SQL = `INSERT INTO catalog_tracks (
    catalog_id, provider, provider_track_id, permalink_url,
    title, artist, artwork_url, duration_ms, playback_count, created_at, updated_at
  ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(provider, provider_track_id) DO UPDATE SET
    permalink_url = excluded.permalink_url,
    title = excluded.title,
    artist = excluded.artist,
    artwork_url = excluded.artwork_url,
    duration_ms = excluded.duration_ms,
    playback_count = excluded.playback_count,
    updated_at = excluded.updated_at`;

function upsertCatalogTrack(track) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      CATALOG_TRACK_UPSERT_SQL,
      [
        track.catalogId,
        track.provider,
        track.providerTrackId,
        track.permalinkUrl,
        track.title,
        track.artist,
        track.artworkUrl || null,
        Number.isFinite(track.durationMs) ? Math.round(track.durationMs) : null,
        Number.isFinite(track.playbackCount) ? Math.max(0, Math.round(track.playbackCount)) : null,
        now,
        now,
      ],
      (err) => {
        if (err) {
          reject(err);
          return;
        }
        getCatalogTrackByProvider(track.provider, track.providerTrackId)
          .then(resolve, reject);
      },
    );
  });
}

function getCatalogTrack(catalogId) {
  return new Promise((resolve, reject) => {
    db.get(
      "SELECT * FROM catalog_tracks WHERE catalog_id = ?",
      [catalogId],
      (err, row) => err ? reject(err) : resolve(row || null),
    );
  });
}

// A search page asks about up to 20 ids at once. One IN(...) query replaces 20
// round-trips; the result is keyed by catalog_id so the caller keeps provider
// ordering.
function getCatalogTracksByIds(catalogIds) {
  const ids = [...new Set((catalogIds || []).filter(Boolean).map(String))];
  if (ids.length === 0) return Promise.resolve(new Map());
  const placeholders = ids.map(() => "?").join(", ");
  return rawAll(
    `SELECT * FROM catalog_tracks WHERE catalog_id IN (${placeholders})`,
    ids,
  ).then((rows) => new Map(rows.map((row) => [row.catalog_id, row])));
}

// Refreshing N known tracks in one transaction instead of N autocommit upserts.
// At synchronous=FULL each autocommit write is its own fsync, so a 20-result
// search page paid 20 disk syncs to update metadata nobody had asked to change.
function upsertCatalogTracks(tracks) {
  const list = (tracks || []).filter(Boolean);
  if (list.length === 0) return Promise.resolve(new Map());
  return withImmediateTransaction(async (connection) => {
    const now = new Date().toISOString();
    for (const track of list) {
      await connectionRun(connection, CATALOG_TRACK_UPSERT_SQL, [
        track.catalogId,
        track.provider,
        track.providerTrackId,
        track.permalinkUrl,
        track.title,
        track.artist,
        track.artworkUrl || null,
        Number.isFinite(track.durationMs) ? Math.round(track.durationMs) : null,
        Number.isFinite(track.playbackCount)
          ? Math.max(0, Math.round(track.playbackCount))
          : null,
        now,
        now,
      ]);
    }
    const rows = new Map();
    for (const track of list) {
      const row = await connectionGet(
        connection,
        `SELECT * FROM catalog_tracks
         WHERE provider = ? AND provider_track_id = ?`,
        [track.provider, track.providerTrackId],
      );
      if (row) rows.set(row.catalog_id, row);
    }
    return rows;
  });
}

function getCatalogTrackByProvider(provider, providerTrackId) {
  return new Promise((resolve, reject) => {
    db.get(
      `SELECT * FROM catalog_tracks
       WHERE provider = ? AND provider_track_id = ?`,
      [provider, providerTrackId],
      (err, row) => err ? reject(err) : resolve(row || null),
    );
  });
}

function addUserCatalogTrack(userId, catalogId) {
  return new Promise((resolve, reject) => {
    db.run(
      `INSERT INTO user_catalog_tracks (user_id, catalog_id, added_at)
       VALUES (?, ?, ?)
       ON CONFLICT(user_id, catalog_id) DO NOTHING`,
      [userId, catalogId, new Date().toISOString()],
      (err) => err ? reject(err) : resolve(),
    );
  });
}

function estimateCatalogTrackBytes(track, maxTrackBytes) {
  const storedBytes = Number(track?.stored_size_bytes);
  if (track?.storage_state === "stored" &&
      Number.isSafeInteger(storedBytes) && storedBytes > 0) {
    return storedBytes;
  }
  const durationMs = Number(track?.duration_ms);
  if (!Number.isFinite(durationMs) || durationMs <= 0) return maxTrackBytes;
  const estimated = Math.ceil(durationMs * 42 + 1024 * 1024);
  return Math.min(maxTrackBytes, Math.max(1024 * 1024, estimated));
}

function claimCatalogTrack({
  userId,
  catalogId,
  queueIngestion,
  maxTracks,
  maxLogicalBytes,
  maxTrackBytes,
  maxActiveJobsPerUser,
  maxActiveJobsTotal,
}) {
  return withImmediateTransaction(async (connection) => {
    const track = await connectionGet(
      connection,
      "SELECT * FROM catalog_tracks WHERE catalog_id = ?",
      [catalogId],
    );
    if (!track) return null;

    const existingMembership = await connectionGet(
      connection,
      `SELECT 1 AS present FROM user_catalog_tracks
       WHERE user_id = ? AND catalog_id = ?`,
      [userId, catalogId],
    );
    let added = false;
    if (!existingMembership) {
      const ownedTracks = await connectionAll(
        connection,
        `SELECT ct.storage_state, ct.stored_size_bytes, ct.duration_ms
         FROM user_catalog_tracks uct
         INNER JOIN catalog_tracks ct ON ct.catalog_id = uct.catalog_id
         WHERE uct.user_id = ?`,
        [userId],
      );
      if (ownedTracks.length >= maxTracks) {
        throw conflictError(
          "CATALOG_USER_TRACK_LIMIT",
          "Достигнут лимит треков каталога для аккаунта",
          { status: 409 },
        );
      }
      const logicalBytes = ownedTracks.reduce(
        (total, ownedTrack) =>
          total + estimateCatalogTrackBytes(ownedTrack, maxTrackBytes),
        0,
      );
      const candidateBytes = estimateCatalogTrackBytes(track, maxTrackBytes);
      if (logicalBytes + candidateBytes > maxLogicalBytes) {
        throw conflictError(
          "CATALOG_USER_STORAGE_LIMIT",
          "Достигнут лимит каталога для аккаунта",
          { status: 507 },
        );
      }
      await connectionRun(
        connection,
        `INSERT INTO user_catalog_tracks (user_id, catalog_id, added_at)
         VALUES (?, ?, ?)`,
        [userId, catalogId, new Date().toISOString()],
      );
      added = true;
    }

    let job = await connectionGet(
      connection,
      "SELECT * FROM catalog_ingestion_jobs WHERE catalog_id = ?",
      [catalogId],
    );
    const needsQueue = queueIngestion &&
      (!job || ["failed", "cancelled"].includes(job.status));
    if (needsQueue) {
      const [userActive, totalActive] = await Promise.all([
        connectionGet(
          connection,
          `SELECT COUNT(*) AS count FROM catalog_ingestion_jobs
           WHERE requested_by = ? AND status IN ('queued', 'processing')`,
          [userId],
        ),
        connectionGet(
          connection,
          `SELECT COUNT(*) AS count FROM catalog_ingestion_jobs
           WHERE status IN ('queued', 'processing')`,
        ),
      ]);
      if (Number(userActive?.count || 0) >= maxActiveJobsPerUser) {
        throw conflictError(
          "CATALOG_USER_JOB_LIMIT",
          "Слишком много активных сохранений для аккаунта",
          { status: 429 },
        );
      }
      if (Number(totalActive?.count || 0) >= maxActiveJobsTotal) {
        throw conflictError(
          "CATALOG_QUEUE_LIMIT",
          "Очередь сохранения каталога заполнена",
          { status: 429 },
        );
      }

      const now = new Date().toISOString();
      const jobId = `job_${crypto.randomUUID()}`;
      await connectionRun(
        connection,
        `INSERT INTO catalog_ingestion_jobs (
           job_id, catalog_id, requested_by, status, created_at, updated_at
         ) VALUES (?, ?, ?, 'queued', ?, ?)
         ON CONFLICT(catalog_id) DO UPDATE SET
           requested_by = excluded.requested_by,
           status = 'queued',
           last_error = NULL,
           last_error_code = NULL,
           last_error_diagnostic = NULL,
           updated_at = excluded.updated_at`,
        [jobId, catalogId, userId, now, now],
      );
      await connectionRun(
        connection,
        `UPDATE catalog_tracks
         SET storage_state = 'queued', last_error = NULL,
             last_error_code = NULL, updated_at = ?
         WHERE catalog_id = ?`,
        [now, catalogId],
      );
      job = await connectionGet(
        connection,
        "SELECT * FROM catalog_ingestion_jobs WHERE catalog_id = ?",
        [catalogId],
      );
    }

    return { added, track, job };
  });
}

function userOwnsCatalogTrack(userId, catalogId) {
  return rawGet(
    `SELECT 1 AS present FROM user_catalog_tracks
     WHERE user_id = ? AND catalog_id = ?`,
    [userId, catalogId],
  ).then((row) => Boolean(row));
}

function getUserCatalogTracks(userId, { limit = 1000, offset = 0 } = {}) {
  const safeLimit = Math.max(1, Math.min(1000, Number(limit) || 1000));
  const safeOffset = Math.max(0, Number(offset) || 0);
  return new Promise((resolve, reject) => {
    db.all(
      `SELECT ct.*
       FROM user_catalog_tracks uct
       INNER JOIN catalog_tracks ct ON ct.catalog_id = uct.catalog_id
       WHERE uct.user_id = ?
       ORDER BY uct.added_at DESC
       LIMIT ? OFFSET ?`,
      [userId, safeLimit, safeOffset],
      (err, rows) => err ? reject(err) : resolve(rows || []),
    );
  });
}

function removeUserCatalogTrack(userId, catalogId) {
  return withImmediateTransaction(async (connection) => {
    const membership = await connectionGet(
      connection,
      `SELECT 1 AS present FROM user_catalog_tracks
       WHERE user_id = ? AND catalog_id = ?`,
      [userId, catalogId],
    );
    if (!membership) return { removed: false, catalogDeleted: false, filename: null };

    await connectionRun(
      connection,
      "DELETE FROM user_catalog_tracks WHERE user_id = ? AND catalog_id = ?",
      [userId, catalogId],
    );
    const remaining = await connectionGet(
      connection,
      "SELECT COUNT(*) AS count FROM user_catalog_tracks WHERE catalog_id = ?",
      [catalogId],
    );
    if (Number(remaining?.count || 0) > 0) {
      return { removed: true, catalogDeleted: false, filename: null };
    }

    const track = await connectionGet(
      connection,
      "SELECT stored_filename FROM catalog_tracks WHERE catalog_id = ?",
      [catalogId],
    );
    await connectionRun(
      connection,
      "DELETE FROM catalog_tracks WHERE catalog_id = ?",
      [catalogId],
    );
    const filename = track?.stored_filename || null;
    if (!filename) return { removed: true, catalogDeleted: true, filename: null };
    const fileReferences = await connectionGet(
      connection,
      "SELECT COUNT(*) AS count FROM catalog_tracks WHERE stored_filename = ?",
      [filename],
    );
    return {
      removed: true,
      catalogDeleted: true,
      filename: Number(fileReferences?.count || 0) === 0 ? filename : null,
    };
  });
}

function pruneUnreferencedCatalogTracks() {
  return withImmediateTransaction(async (connection) => {
    const candidates = await connectionAll(
      connection,
      `SELECT catalog_id, stored_filename FROM catalog_tracks ct
       WHERE NOT EXISTS (
         SELECT 1 FROM user_catalog_tracks uct
         WHERE uct.catalog_id = ct.catalog_id
       )`,
    );
    if (candidates.length === 0) return [];
    await connectionRun(
      connection,
      `DELETE FROM catalog_tracks
       WHERE NOT EXISTS (
         SELECT 1 FROM user_catalog_tracks uct
         WHERE uct.catalog_id = catalog_tracks.catalog_id
       )`,
    );
    const unreferencedFiles = [];
    for (const filename of new Set(
      candidates.map((track) => track.stored_filename).filter(Boolean),
    )) {
      const references = await connectionGet(
        connection,
        "SELECT COUNT(*) AS count FROM catalog_tracks WHERE stored_filename = ?",
        [filename],
      );
      if (Number(references?.count || 0) === 0) unreferencedFiles.push(filename);
    }
    return unreferencedFiles;
  });
}

function listStoredCatalogFilenames() {
  return new Promise((resolve, reject) => {
    db.all(
      `SELECT DISTINCT stored_filename FROM catalog_tracks
       WHERE stored_filename IS NOT NULL`,
      [],
      (err, rows) => err
        ? reject(err)
        : resolve((rows || []).map((row) => row.stored_filename)),
    );
  });
}

function queueCatalogIngestion(catalogId, requestedBy) {
  const now = new Date().toISOString();
  const jobId = `job_${crypto.randomUUID()}`;
  return runImmediateTransaction([
    {
      sql: `INSERT INTO catalog_ingestion_jobs (
         job_id, catalog_id, requested_by, status, created_at, updated_at
       ) VALUES (?, ?, ?, 'queued', ?, ?)
       ON CONFLICT(catalog_id) DO UPDATE SET
         requested_by = CASE
           WHEN status IN ('failed', 'cancelled') THEN excluded.requested_by
           ELSE requested_by
         END,
         status = CASE
           WHEN status IN ('failed', 'cancelled') THEN 'queued'
           ELSE status
         END,
          last_error = CASE
            WHEN status IN ('failed', 'cancelled') THEN NULL
            ELSE last_error
          END,
          last_error_code = CASE
            WHEN status IN ('failed', 'cancelled') THEN NULL
            ELSE last_error_code
          END,
          last_error_diagnostic = CASE
            WHEN status IN ('failed', 'cancelled') THEN NULL
            ELSE last_error_diagnostic
          END,
         updated_at = CASE
           WHEN status IN ('failed', 'cancelled') THEN excluded.updated_at
           ELSE updated_at
         END`,
      params: [jobId, catalogId, requestedBy, now, now],
    },
    {
      sql: `UPDATE catalog_tracks
         SET storage_state = COALESCE(
           (SELECT status
            FROM catalog_ingestion_jobs
            WHERE catalog_id = ?),
           storage_state
         ),
          last_error = CASE
            WHEN (SELECT status
                  FROM catalog_ingestion_jobs
                  WHERE catalog_id = ?) IN ('queued', 'processing') THEN NULL
            ELSE last_error
          END,
          last_error_code = CASE
            WHEN (SELECT status
                  FROM catalog_ingestion_jobs
                  WHERE catalog_id = ?) IN ('queued', 'processing') THEN NULL
            ELSE last_error_code
          END,
          updated_at = ?
          WHERE catalog_id = ?`,
      params: [catalogId, catalogId, catalogId, now, catalogId],
    },
  ]).then(() => getCatalogIngestionJob(catalogId));
}

function getCatalogIngestionJob(catalogId) {
  return new Promise((resolve, reject) => {
    db.get(
      "SELECT * FROM catalog_ingestion_jobs WHERE catalog_id = ?",
      [catalogId],
      (err, row) => err ? reject(err) : resolve(row || null),
    );
  });
}

function listQueuedCatalogIngestions() {
  return new Promise((resolve, reject) => {
    db.all(
      `SELECT j.*, t.provider, t.provider_track_id, t.permalink_url,
              t.title, t.artist, t.duration_ms
       FROM catalog_ingestion_jobs j
       INNER JOIN catalog_tracks t ON t.catalog_id = j.catalog_id
       WHERE j.status = 'queued'
       ORDER BY j.created_at ASC`,
      [],
      (err, rows) => err ? reject(err) : resolve(rows || []),
    );
  });
}

function markCatalogIngestionRunning(catalogId) {
  return new Promise((resolve, reject) => {
    const now = new Date().toISOString();
    db.run(
      `UPDATE catalog_ingestion_jobs
       SET status = 'processing', attempts = attempts + 1, updated_at = ?
       WHERE catalog_id = ? AND status = 'queued'`,
      [now, catalogId],
      function (err) {
        if (err) {
          reject(err);
          return;
        }
        if (this.changes === 0) {
          resolve(false);
          return;
        }
        db.run(
          `UPDATE catalog_tracks
           SET storage_state = 'processing', updated_at = ?
           WHERE catalog_id = ?`,
          [now, catalogId],
          (trackError) => trackError ? reject(trackError) : resolve(true),
        );
      },
    );
  });
}

function runImmediateTransaction(statements) {
  return withImmediateTransaction(async (connection) => {
    for (const statement of statements) {
      await connectionRun(connection, statement.sql, statement.params);
    }
  });
}

function markCatalogIngestionStored(catalogId, asset) {
  const now = new Date().toISOString();
  return withImmediateTransaction(async (connection) => {
    const trackUpdate = await connectionRun(
      connection,
      `UPDATE catalog_tracks
         SET storage_state = 'stored', stored_filename = ?,
             stored_size_bytes = ?, stored_codec = ?, stored_bitrate = ?,
             last_error = NULL, last_error_code = NULL, updated_at = ?
         WHERE catalog_id = ?`,
      [
        asset.filename,
        asset.sizeBytes,
        asset.codec || "mp3",
        asset.bitrate || 320000,
        now,
        catalogId,
      ],
    );
    if (trackUpdate.changes === 0) return false;
    await connectionRun(
      connection,
      `UPDATE catalog_ingestion_jobs
         SET status = 'stored', last_error = NULL, last_error_code = NULL,
             last_error_diagnostic = NULL, updated_at = ?
         WHERE catalog_id = ?`,
      [now, catalogId],
    );
    return true;
  });
}

function markCatalogIngestionFailed(catalogId, error) {
  const now = new Date().toISOString();
  const failure = catalogFailureRecord(error);
  return runImmediateTransaction([
    {
      sql: `UPDATE catalog_tracks
         SET storage_state = 'failed', last_error_code = ?, last_error = ?,
             updated_at = ?
         WHERE catalog_id = ?`,
      params: [failure.code, failure.message, now, catalogId],
    },
    {
      sql: `UPDATE catalog_ingestion_jobs
         SET status = 'failed', last_error_code = ?, last_error = ?,
             last_error_diagnostic = ?, updated_at = ?
         WHERE catalog_id = ?`,
      params: [failure.code, failure.message, failure.diagnostic, now, catalogId],
    },
  ]);
}

function recoverCatalogIngestions() {
  const now = new Date().toISOString();
  return runImmediateTransaction([
    {
      sql: `UPDATE catalog_ingestion_jobs
         SET status = 'queued', updated_at = ?
         WHERE status = 'processing'`,
      params: [now],
    },
    {
      sql: `UPDATE catalog_tracks
         SET storage_state = 'queued', updated_at = ?
         WHERE storage_state = 'processing'`,
      params: [now],
    },
  ]);
}

function requeueCatalogIngestion(catalogId) {
  const now = new Date().toISOString();
  return runImmediateTransaction([
    {
      sql: `UPDATE catalog_ingestion_jobs
         SET status = 'queued', updated_at = ?
         WHERE catalog_id = ? AND status = 'processing'`,
      params: [now, catalogId],
    },
    {
      sql: `UPDATE catalog_tracks
         SET storage_state = 'queued', updated_at = ?
         WHERE catalog_id = ? AND storage_state = 'processing'`,
      params: [now, catalogId],
    },
  ]);
}

// Terminal ingestion jobs are operational history, not durable state: the
// catalog row already carries storage_state and last_error. Without retention
// this table only ever grew.
function cleanupCatalogIngestionJobs({
  storedBefore = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000),
  failedBefore = new Date(Date.now() - 7 * 24 * 60 * 60 * 1000),
} = {}) {
  return rawRun(
    `DELETE FROM catalog_ingestion_jobs
     WHERE (status = 'stored' AND updated_at < ?)
        OR (status IN ('failed', 'cancelled') AND updated_at < ?)`,
    [storedBefore.toISOString(), failedBefore.toISOString()],
  ).then((result) => result.changes);
}

// PRAGMA optimize re-runs ANALYZE only for tables whose statistics have drifted
// enough to matter, so it is cheap enough for the periodic maintenance tick.
function optimizeDatabase() {
  return enqueueTransaction(async () => {
    if (!databaseInitialized || databaseClosed) {
      throw new Error("Database is not initialized");
    }
    await rawRun("PRAGMA optimize");
  });
}

function checkpointWal(mode = "PASSIVE") {
  return enqueueTransaction(async () => {
    if (!databaseInitialized || databaseClosed) {
      throw new Error("Database is not initialized");
    }
    const result = await runWalCheckpoint(db, mode);
    hardenDatabaseStorage(dbPath, { production: activeSqliteProfile.production });
    return result;
  });
}

function getSqliteProfile() {
  return activeSqliteProfile || resolveSqliteProfile();
}

function closeDatabase() {
  return enqueueTransaction(async () => {
    if (databaseClosed) return;
    let checkpointError = null;
    await discardWriteConnection();
    if (databaseOpenFailed) {
      // sqlite3 never completes close() on a handle whose open failed, so the
      // startup-failure path would hang here forever instead of reporting.
      databaseClosed = true;
      databaseInitialized = false;
      databaseLock?.release();
      databaseLock = null;
      return;
    }
    if (databaseInitialized) {
      try {
        const result = await runWalCheckpoint(db, "TRUNCATE");
        if (result.busy !== 0) {
          throw new Error(`SQLite shutdown checkpoint remained busy: ${result.busy}`);
        }
      } catch (error) {
        checkpointError = error;
      }
    }
    await new Promise((resolve, reject) => {
      db.close((error) => (error ? reject(error) : resolve()));
    });
    databaseClosed = true;
    databaseInitialized = false;
    databaseLock?.release();
    databaseLock = null;
    if (ownsTemporaryDatabase) {
      for (const suffix of ["", "-shm", "-wal", ".lock"]) {
        try {
          fs.unlinkSync(`${dbPath}${suffix}`);
        } catch (cleanupError) {
          if (cleanupError.code !== "ENOENT") {
            console.warn(`[Database] Test DB cleanup failed: ${cleanupError.message}`);
          }
        }
      }
    }
    if (checkpointError) throw checkpointError;
  });
}

module.exports = {
  initDatabase,
  createRoom,
  getActiveRooms,
  countActiveRooms,
  getRoom,
  updateRoomState,
  addParticipant,
  removeParticipant,
  removeParticipantAndTransferLeadership,
  getRoomParticipants,
  getRoomParticipantsSortedByJoinTime,
  updateParticipantLastSeen,
  saveChatMessage,
  getChatHistory,
  deactivateRoom,
  getUserActiveRoom,
  deactivateActiveRoomsOnStartup,
  cleanupOldRooms,
  createPasswordUser,
  consumeAuthRateLimits,
  clearAuthRateLimits,
  cleanupAuthRateLimits,
  getUserSecret,
  updateUserLastLogin,
  getUserAuth,
  getUserAuthByUsername,
  updatePasswordCredentials,
  getUserProfile,
  updateUserProfile,
  resetUserSecret,
  getUserModerationState,
  evaluateModerationState,
  getUserAuthContext,
  setUserSuspension,
  clearUserSuspension,
  blockUser,
  unblockUser,
  getBlockedUsers,
  createAbuseReport,
  listAbuseReports,
  updateAbuseReport,
  cleanupAbuseReports,
  getUserDataExport,
  deleteUserAccount,
  upsertCatalogTrack,
  upsertCatalogTracks,
  getCatalogTrack,
  getCatalogTracksByIds,
  getCatalogTrackByProvider,
  addUserCatalogTrack,
  claimCatalogTrack,
  getUserCatalogTracks,
  userOwnsCatalogTrack,
  removeUserCatalogTrack,
  pruneUnreferencedCatalogTracks,
  listStoredCatalogFilenames,
  queueCatalogIngestion,
  getCatalogIngestionJob,
  listQueuedCatalogIngestions,
  markCatalogIngestionRunning,
  markCatalogIngestionStored,
  markCatalogIngestionFailed,
  recoverCatalogIngestions,
  requeueCatalogIngestion,
  cleanupCatalogIngestionJobs,
  optimizeDatabase,
  checkpointWal,
  getSqliteProfile,
  closeDatabase,
  db,
  dbPath,
  dbLockPath,
  CURRENT_SCHEMA_VERSION,
};
