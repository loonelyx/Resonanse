const fs = require("fs");
const os = require("os");
const path = require("path");
const sqlite3 = require("sqlite3").verbose();

const { acquireDatabaseLock, defaultLockPath } = require("../database_lock");
const {
  SYNCHRONOUS_VALUES,
  TEMP_STORE_MEMORY,
  applySqliteProfile,
  checkpointWal,
  closeConnection,
  connectionAll,
  connectionRun,
  createSqliteBackup,
  hardenDatabaseStorage,
  openDatabase,
  readAppliedSqliteProfile,
  resolveSqliteProfile,
  restoreSqliteBackup,
  sha256File,
  verifyBackupArtifact,
  verifyMediaRootsAgainstManifest,
  verifySqliteDatabase,
  getVacuumPolicy,
} = require("../sqlite_maintenance");

function openWritable(databasePath) {
  return new Promise((resolve, reject) => {
    const connection = new sqlite3.Database(databasePath, (error) => {
      if (error) reject(error);
      else resolve(connection);
    });
  });
}

async function createFixture(databasePath, values) {
  const connection = await openWritable(databasePath);
  const profile = resolveSqliteProfile({
    NODE_ENV: "test",
    RESONANSE_DB_BUSY_TIMEOUT_MS: "1700",
    RESONANSE_DB_WAL_AUTOCHECKPOINT_PAGES: "23",
    RESONANSE_DB_JOURNAL_SIZE_LIMIT_BYTES: String(2 * 1024 * 1024),
    RESONANSE_DB_CHECKPOINT_INTERVAL_MS: "12000",
    RESONANSE_DB_CACHE_SIZE_KIB: "4096",
    RESONANSE_DB_MMAP_SIZE_BYTES: String(64 * 1024 * 1024),
  });
  await applySqliteProfile(connection, profile, { enableWal: true });
  await connectionRun(connection, "CREATE TABLE records (id INTEGER PRIMARY KEY, value TEXT)");
  await connectionRun(connection, "PRAGMA user_version = 5");
  for (const value of values) {
    await connectionRun(connection, "INSERT INTO records(value) VALUES (?)", [value]);
  }
  return { connection, profile };
}

async function valuesIn(databasePath) {
  const connection = await openDatabase(databasePath);
  try {
    return (await connectionAll(connection, "SELECT value FROM records ORDER BY id"))
      .map((row) => row.value);
  } finally {
    await closeConnection(connection);
  }
}

describe("SQLite maintenance", () => {
  test("keeps VACUUM as an explicit manual operator action", () => {
    expect(getVacuumPolicy()).toBe("manual");
  });
  let tempDirectory;

  beforeEach(() => {
    tempDirectory = fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-sqlite-"));
  });

  afterEach(() => {
    fs.rmSync(tempDirectory, { recursive: true, force: true });
  });

  test("applies and verifies WAL settings on primary and transaction connections", async () => {
    const databasePath = path.join(tempDirectory, "profile.db");
    const { connection, profile } = await createFixture(databasePath, ["one"]);
    const applied = await readAppliedSqliteProfile(connection);
    expect(applied).toEqual({
      journalMode: "wal",
      synchronous: SYNCHRONOUS_VALUES.NORMAL,
      foreignKeys: 1,
      busyTimeoutMs: 1700,
      walAutoCheckpointPages: 23,
      journalSizeLimitBytes: 2 * 1024 * 1024,
      // Read-path settings travel with the profile too: a connection missing
      // them silently reverts to SQLite's 2 MiB cache and no mmap.
      cacheSizeKib: 4096,
      mmapSizeBytes: 64 * 1024 * 1024,
      tempStore: TEMP_STORE_MEMORY,
    });

    const transactionConnection = await openWritable(databasePath);
    try {
      await applySqliteProfile(transactionConnection, profile, { verify: false });
      expect(await readAppliedSqliteProfile(transactionConnection)).toEqual(applied);
    } finally {
      await closeConnection(transactionConnection);
    }
    const checkpoint = await checkpointWal(connection, "PASSIVE");
    expect(checkpoint).toMatchObject({ mode: "PASSIVE", busy: 0 });
    await closeConnection(connection);

    expect(resolveSqliteProfile({ NODE_ENV: "production" }).synchronous).toBe("FULL");
    expect(() => resolveSqliteProfile({
      NODE_ENV: "production",
      RESONANSE_DB_SYNCHRONOUS: "NORMAL",
    })).toThrow("Production SQLite synchronous mode");

    if (process.platform !== "win32") {
      hardenDatabaseStorage(databasePath, { production: true });
      expect(fs.statSync(tempDirectory).mode & 0o777).toBe(0o700);
      expect(fs.statSync(databasePath).mode & 0o777).toBe(0o600);
    }
  });

  test("creates a checksummed online backup during writes and detects corruption", async () => {
    const sourcePath = path.join(tempDirectory, "source.db");
    const backupPath = path.join(tempDirectory, "backup.sqlite3");
    const { connection } = await createFixture(sourcePath, ["initial"]);
    const backupPromise = createSqliteBackup({
      sourceConnection: connection,
      sourceDatabasePath: sourcePath,
      destinationPath: backupPath,
      expectedSchemaVersion: 5,
    });
    const writes = Promise.all(Array.from({ length: 40 }, (_, index) =>
      connectionRun(connection, "INSERT INTO records(value) VALUES (?)", [`write-${index}`])));
    const [backup] = await Promise.all([backupPromise, writes]);
    expect(backup.manifest.database).toMatchObject({
      schemaVersion: 5,
      consistency: "sqlite-online-backup-api",
    });
    expect(backup.manifest.database.sha256).toMatch(/^[a-f0-9]{64}$/);
    await expect(verifyBackupArtifact(backupPath, {
      expectedSchemaVersion: 5,
    })).resolves.toMatchObject({
      database: { integrity: "ok", foreignKeyViolations: 0 },
    });
    const backedUpValues = await valuesIn(backupPath);
    expect(backedUpValues[0]).toBe("initial");
    expect(backedUpValues.length).toBeLessThanOrEqual(41);

    const corruptPath = path.join(tempDirectory, "corrupt.sqlite3");
    const corruptManifestPath = `${corruptPath}.manifest.json`;
    fs.writeFileSync(corruptPath, "this is not sqlite");
    const corruptManifest = JSON.parse(JSON.stringify(backup.manifest));
    corruptManifest.database.sizeBytes = fs.statSync(corruptPath).size;
    corruptManifest.database.sha256 = await sha256File(corruptPath);
    fs.writeFileSync(corruptManifestPath, JSON.stringify(corruptManifest));
    await expect(verifyBackupArtifact(corruptPath, {
      manifestPath: corruptManifestPath,
      expectedSchemaVersion: 5,
    })).rejects.toThrow(/SQLITE|database/i);

    const hashMismatchPath = path.join(tempDirectory, "hash-mismatch.sqlite3");
    fs.copyFileSync(backupPath, hashMismatchPath);
    fs.copyFileSync(`${backupPath}.manifest.json`, `${hashMismatchPath}.manifest.json`);
    const descriptor = fs.openSync(hashMismatchPath, "r+");
    try {
      fs.writeSync(descriptor, Buffer.from([0xff]), 0, 1, 0);
    } finally {
      fs.closeSync(descriptor);
    }
    await expect(verifyBackupArtifact(hashMismatchPath, {
      expectedSchemaVersion: 5,
    })).rejects.toThrow("SHA-256");
    await closeConnection(connection);
  });

  test("takes an offline media snapshot and verifies every copied file", async () => {
    const sourcePath = path.join(tempDirectory, "source.db");
    const backupPath = path.join(tempDirectory, "complete.sqlite3");
    const roomUploads = path.join(tempDirectory, "room-uploads");
    const catalogMedia = path.join(tempDirectory, "catalog-media");
    fs.mkdirSync(roomUploads);
    fs.mkdirSync(path.join(catalogMedia, ".staging"), { recursive: true });
    fs.writeFileSync(path.join(roomUploads, "room.mp3"), "room-audio");
    fs.writeFileSync(path.join(catalogMedia, "track.mp3"), "catalog-audio");
    fs.writeFileSync(path.join(catalogMedia, ".staging", "partial.tmp"), "partial");
    const { connection } = await createFixture(sourcePath, ["media"]);
    await closeConnection(connection);

    const liveLock = acquireDatabaseLock(defaultLockPath(sourcePath));
    await expect(createSqliteBackup({
      sourceDatabasePath: sourcePath,
      destinationPath: path.join(tempDirectory, "online-while-live.sqlite3"),
      expectedSchemaVersion: 5,
    })).resolves.toMatchObject({
      manifest: { media: { consistency: "not-included" } },
    });
    await expect(createSqliteBackup({
      sourceDatabasePath: sourcePath,
      destinationPath: backupPath,
      expectedSchemaVersion: 5,
      includeMedia: true,
      mediaRoots: [
        { label: "room-uploads", sourcePath: roomUploads },
        { label: "catalog-media", sourcePath: catalogMedia, exclude: [".staging"] },
      ],
    })).rejects.toMatchObject({ code: "DATABASE_ALREADY_LOCKED" });
    liveLock.release();

    await createSqliteBackup({
      sourceDatabasePath: sourcePath,
      destinationPath: backupPath,
      expectedSchemaVersion: 5,
      includeMedia: true,
      mediaRoots: [
        { label: "room-uploads", sourcePath: roomUploads },
        { label: "catalog-media", sourcePath: catalogMedia, exclude: [".staging"] },
      ],
    });
    const verified = await verifyBackupArtifact(backupPath, {
      expectedSchemaVersion: 5,
      verifyMedia: true,
    });
    expect(verified.media).toMatchObject({ included: true, files: 2 });
    expect(fs.existsSync(`${backupPath}.media/catalog-media/.staging`)).toBe(false);
    const roots = [
      { label: "room-uploads", sourcePath: roomUploads },
      { label: "catalog-media", sourcePath: catalogMedia, exclude: [".staging"] },
    ];
    await expect(verifyMediaRootsAgainstManifest(verified.manifest, roots))
      .resolves.toMatchObject({ matched: true, files: 2 });
    fs.writeFileSync(path.join(roomUploads, "room.mp3"), "changed");
    await expect(verifyMediaRootsAgainstManifest(verified.manifest, roots))
      .rejects.toThrow("does not match backup");
  });

  test("restores only with force and no live process, preserving the old database", async () => {
    const sourcePath = path.join(tempDirectory, "source.db");
    const targetPath = path.join(tempDirectory, "target.db");
    const backupPath = path.join(tempDirectory, "restore.sqlite3");
    const source = await createFixture(sourcePath, ["from-backup"]);
    await createSqliteBackup({
      sourceConnection: source.connection,
      sourceDatabasePath: sourcePath,
      destinationPath: backupPath,
      expectedSchemaVersion: 5,
    });
    await closeConnection(source.connection);
    const target = await createFixture(targetPath, ["must-be-preserved"]);
    await closeConnection(target.connection);

    await expect(restoreSqliteBackup({
      backupPath,
      databasePath: targetPath,
      expectedSchemaVersion: 5,
    })).rejects.toThrow("--force");

    const liveLock = acquireDatabaseLock(defaultLockPath(targetPath));
    await expect(restoreSqliteBackup({
      backupPath,
      databasePath: targetPath,
      expectedSchemaVersion: 5,
      force: true,
    })).rejects.toMatchObject({ code: "DATABASE_ALREADY_LOCKED" });
    liveLock.release();

    const restored = await restoreSqliteBackup({
      backupPath,
      databasePath: targetPath,
      expectedSchemaVersion: 5,
      force: true,
    });
    expect(await valuesIn(targetPath)).toEqual(["from-backup"]);
    expect(restored.preservedDatabasePath).toBeTruthy();
    await expect(verifySqliteDatabase(restored.preservedDatabasePath, {
      expectedSchemaVersion: 5,
    })).resolves.toMatchObject({ integrity: "ok" });
    expect(await valuesIn(restored.preservedDatabasePath)).toEqual(["must-be-preserved"]);
  });
});
