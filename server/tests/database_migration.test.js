const fs = require("fs");
const os = require("os");
const path = require("path");
const sqlite3 = require("sqlite3").verbose();
const { CURRENT_SCHEMA_VERSION } = require("../schema_version");

function createLegacyDatabase(databasePath) {
  return new Promise((resolve, reject) => {
    const legacy = new sqlite3.Database(databasePath);
    legacy.serialize(() => {
      legacy.run(`CREATE TABLE users (
        user_id TEXT PRIMARY KEY,
        token_secret TEXT NOT NULL,
        ownership_hash TEXT,
        username TEXT,
        nickname TEXT,
        created_at TEXT NOT NULL,
        last_login_at TEXT NOT NULL
      )`);
      legacy.run(
        `INSERT INTO users (
          user_id, token_secret, ownership_hash, username, nickname,
          created_at, last_login_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?)`,
        [
          "legacy-user",
          "legacy-secret",
          "legacy-ownership",
          "legacy_account",
          "Legacy",
          "2025-01-01T00:00:00.000Z",
          "2025-01-01T00:00:00.000Z",
        ],
      );
      legacy.run(`CREATE TABLE catalog_tracks (
        catalog_id TEXT PRIMARY KEY NOT NULL,
        provider TEXT NOT NULL,
        provider_track_id TEXT NOT NULL,
        permalink_url TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        artwork_url TEXT,
        duration_ms INTEGER,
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
      legacy.run(
        `INSERT INTO catalog_tracks (
          catalog_id, provider, provider_track_id, permalink_url, title, artist,
          storage_state, last_error, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
          "legacy-track",
          "soundcloud",
          "legacy-provider-track",
          "https://soundcloud.com/legacy/track",
          "Legacy track",
          "Legacy artist",
          "queued",
          "https://media.example/legacy?Signature=must-not-survive",
          "2025-01-01T00:00:00.000Z",
          "2025-01-01T00:00:00.000Z",
        ],
      );
      legacy.run(`CREATE TABLE catalog_ingestion_jobs (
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
      legacy.run(
        `INSERT INTO catalog_ingestion_jobs (
          job_id, catalog_id, requested_by, status, last_error, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?)`,
        [
          "legacy-job",
          "legacy-track",
          "legacy-user",
          "failed",
          "C:\\Users\\Legacy\\ffmpeg.exe token=must-not-survive",
          "2025-01-01T00:00:00.000Z",
          "2025-01-01T00:00:00.000Z",
        ],
      );
    });
    legacy.close((error) => (error ? reject(error) : resolve()));
  });
}

function get(database, sql, params = []) {
  return new Promise((resolve, reject) => {
    database.get(sql, params, (error, row) => {
      if (error) reject(error);
      else resolve(row || null);
    });
  });
}

function all(database, sql, params = []) {
  return new Promise((resolve, reject) => {
    database.all(sql, params, (error, rows) => {
      if (error) reject(error);
      else resolve(rows || []);
    });
  });
}

describe("database migrations", () => {
  let tempDirectory;
  let databasePath;
  let database;
  let previousDatabasePath;

  beforeAll(async () => {
    tempDirectory = fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-migration-"));
    databasePath = path.join(tempDirectory, "legacy.db");
    await createLegacyDatabase(databasePath);
    previousDatabasePath = process.env.RESONANSE_DB_PATH;
    process.env.RESONANSE_DB_PATH = databasePath;
    jest.resetModules();
    database = require("../database");
  });

  afterAll(async () => {
    await database?.closeDatabase();
    if (previousDatabasePath === undefined) delete process.env.RESONANSE_DB_PATH;
    else process.env.RESONANSE_DB_PATH = previousDatabasePath;
    fs.rmSync(tempDirectory, { recursive: true, force: true });
  });

  test("upgrades a pre-versioned auth schema and remains idempotent", async () => {
    await database.initDatabase();

    expect((await get(database.db, "PRAGMA user_version")).user_version)
      .toBe(CURRENT_SCHEMA_VERSION);
    expect((await get(database.db, "PRAGMA journal_mode")).journal_mode).toBe("wal");
    expect((await get(database.db, "PRAGMA foreign_keys")).foreign_keys).toBe(1);
    expect(fs.existsSync(database.dbLockPath)).toBe(true);
    const legacyUser = await database.getUserAuth("legacy-user");
    expect(legacyUser).toMatchObject({
      user_id: "legacy-user",
      username: "legacy_account",
      password_hash: null,
    });
    const requestedByColumn = await get(
      database.db,
      `SELECT "notnull" AS is_not_null
       FROM pragma_table_info('catalog_ingestion_jobs')
       WHERE name = 'requested_by'`,
    );
    expect(requestedByColumn.is_not_null).toBe(0);
    const requesterForeignKey = await get(
      database.db,
      `SELECT "table", "from", on_delete
       FROM pragma_foreign_key_list('catalog_ingestion_jobs')
       WHERE "from" = 'requested_by'`,
    );
    expect(requesterForeignKey).toMatchObject({
      table: "users",
      from: "requested_by",
      on_delete: "SET NULL",
    });
    expect(await get(
      database.db,
      `SELECT requested_by, last_error_code, last_error, last_error_diagnostic
       FROM catalog_ingestion_jobs WHERE job_id = 'legacy-job'`,
    )).toEqual({
      requested_by: "legacy-user",
      last_error_code: "catalog_ingestion_failed",
      last_error: "Не удалось сохранить трек",
      last_error_diagnostic: null,
    });
    expect(await get(
      database.db,
      `SELECT last_error_code, last_error
       FROM catalog_tracks WHERE catalog_id = 'legacy-track'`,
    )).toEqual({
      last_error_code: "catalog_ingestion_failed",
      last_error: "Не удалось сохранить трек",
    });
    expect(await get(
      database.db,
      `SELECT name FROM sqlite_master
       WHERE type = 'table' AND name = 'auth_rate_limits'`,
    )).toEqual({ name: "auth_rate_limits" });
    // signup_invites and users.ownership_hash are dropped by v7: recovery keys
    // and invites were removed from the product.
    expect(await get(
      database.db,
      `SELECT name FROM sqlite_master
       WHERE type = 'table' AND name = 'signup_invites'`,
    )).toBeNull();
    const userColumns = await all(database.db, "PRAGMA table_info(users)");
    expect(userColumns.map((column) => column.name)).not.toContain("ownership_hash");
    expect(await get(
      database.db,
      `SELECT name FROM sqlite_master
       WHERE type = 'table' AND name = 'user_blocks'`,
    )).toEqual({ name: "user_blocks" });
    expect(await get(
      database.db,
      `SELECT name FROM sqlite_master
       WHERE type = 'table' AND name = 'abuse_reports'`,
    )).toEqual({ name: "abuse_reports" });

    const indexNames = (await all(
      database.db,
      `SELECT name FROM sqlite_master WHERE type = 'index'`,
    )).map((row) => row.name);
    expect(indexNames).toEqual(expect.arrayContaining([
      "idx_abuse_reports_message",
      "idx_abuse_reports_room",
      "idx_chat_messages_user",
      "idx_user_catalog_track",
      "idx_catalog_tracks_file",
      "idx_catalog_jobs_requester",
      "idx_rooms_active_updated",
    ]));
    expect(indexNames).not.toEqual(expect.arrayContaining([
      "idx_users_id",
      "idx_room_participants_room",
      "idx_rooms_active",
    ]));
    expect(await get(
      database.db,
      "SELECT name FROM sqlite_master WHERE name = 'sqlite_stat1'",
    )).toEqual({ name: "sqlite_stat1" });

    await expect(database.createPasswordUser({
      userId: "new-user",
      tokenSecret: "new-secret",
      ownershipHash: "new-ownership",
      passwordHash: "new-password",
      username: "new_account",
      nickname: "New",
      acceptedPolicyVersion: "2026-08-03",
    })).resolves.toMatchObject({ created: true });

    const backupsAfterUpgrade = fs.readdirSync(tempDirectory)
      .filter((name) =>
        name.startsWith("legacy.db.backup-v0-") && name.endsWith(".sqlite3"));
    expect(backupsAfterUpgrade).toHaveLength(1);

    await database.initDatabase();
    const backupsAfterSecondInit = fs.readdirSync(tempDirectory)
      .filter((name) =>
        name.startsWith("legacy.db.backup-v0-") && name.endsWith(".sqlite3"));
    expect(backupsAfterSecondInit).toEqual(backupsAfterUpgrade);
  });
});
