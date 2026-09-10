const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const sqlite3 = require("sqlite3").verbose();
const {
  acquireDatabaseLock,
  defaultLockPath,
  ensurePrivateDirectory,
  hardenPathPermissions,
} = require("./database_lock");

const BACKUP_FORMAT = "resonanse-sqlite-backup";
const BACKUP_FORMAT_VERSION = 1;
const SYNCHRONOUS_VALUES = Object.freeze({ EXTRA: 3, FULL: 2, NORMAL: 1 });
// PRAGMA temp_store: 0 = default, 1 = FILE, 2 = MEMORY.
const TEMP_STORE_MEMORY = 2;

// VACUUM is intentionally an operator action. Running it in the server's
// write queue would take a database-wide lock and defeat the online profile.
const VACUUM_POLICY = "manual";

function getVacuumPolicy() {
  return VACUUM_POLICY;
}

function readIntegerSetting(env, name, fallback, { min, max }) {
  const raw = String(env[name] ?? "").trim();
  if (!raw) return fallback;
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    throw new Error(`${name} must be an integer between ${min} and ${max}`);
  }
  return value;
}

function resolveSqliteProfile(env = process.env) {
  const production = env.NODE_ENV === "production";
  const synchronous = String(
    env.RESONANSE_DB_SYNCHRONOUS || (production ? "FULL" : "NORMAL"),
  ).trim().toUpperCase();
  if (!Object.hasOwn(SYNCHRONOUS_VALUES, synchronous)) {
    throw new Error("RESONANSE_DB_SYNCHRONOUS must be NORMAL, FULL, or EXTRA");
  }
  if (production && synchronous === "NORMAL") {
    throw new Error("Production SQLite synchronous mode must be FULL or EXTRA");
  }
  return Object.freeze({
    production,
    synchronous,
    busyTimeoutMs: readIntegerSetting(
      env,
      "RESONANSE_DB_BUSY_TIMEOUT_MS",
      5000,
      { min: 100, max: 60000 },
    ),
    walAutoCheckpointPages: readIntegerSetting(
      env,
      "RESONANSE_DB_WAL_AUTOCHECKPOINT_PAGES",
      1000,
      { min: 1, max: 100000 },
    ),
    journalSizeLimitBytes: readIntegerSetting(
      env,
      "RESONANSE_DB_JOURNAL_SIZE_LIMIT_BYTES",
      64 * 1024 * 1024,
      { min: 1024 * 1024, max: 1024 * 1024 * 1024 },
    ),
    checkpointIntervalMs: readIntegerSetting(
      env,
      "RESONANSE_DB_CHECKPOINT_INTERVAL_MS",
      5 * 60 * 1000,
      { min: 10000, max: 24 * 60 * 60 * 1000 },
    ),
    // SQLite's stock page cache is 2 MiB per connection, so a room list plus a
    // catalog page evicts the b-tree interior pages that the next query needs.
    // The budget is expressed in KiB (applied as a negative cache_size) so it
    // stays fixed regardless of page size.
    cacheSizeKib: readIntegerSetting(
      env,
      "RESONANSE_DB_CACHE_SIZE_KIB",
      16 * 1024,
      { min: 512, max: 256 * 1024 },
    ),
    // Memory-mapped reads skip a user-space copy per page. 0 disables it for
    // filesystems where mmap is a bad idea (some network mounts).
    mmapSizeBytes: readIntegerSetting(
      env,
      "RESONANSE_DB_MMAP_SIZE_BYTES",
      256 * 1024 * 1024,
      { min: 0, max: 0x7fff0000 },
    ),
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

function openDatabase(databasePath, flags = sqlite3.OPEN_READONLY) {
  return new Promise((resolve, reject) => {
    const connection = new sqlite3.Database(databasePath, flags, (error) => {
      if (error) reject(error);
      else resolve(connection);
    });
  });
}

async function readAppliedSqliteProfile(connection) {
  const [
    journal,
    synchronous,
    foreignKeys,
    busyTimeout,
    autoCheckpoint,
    journalLimit,
    cacheSize,
    mmapSize,
    tempStore,
  ] = await Promise.all([
    connectionGet(connection, "PRAGMA journal_mode"),
    connectionGet(connection, "PRAGMA synchronous"),
    connectionGet(connection, "PRAGMA foreign_keys"),
    connectionGet(connection, "PRAGMA busy_timeout"),
    connectionGet(connection, "PRAGMA wal_autocheckpoint"),
    connectionGet(connection, "PRAGMA journal_size_limit"),
    connectionGet(connection, "PRAGMA cache_size"),
    connectionGet(connection, "PRAGMA mmap_size"),
    connectionGet(connection, "PRAGMA temp_store"),
  ]);
  return {
    journalMode: String(journal?.journal_mode || "").toLowerCase(),
    synchronous: Number(synchronous?.synchronous),
    foreignKeys: Number(foreignKeys?.foreign_keys),
    busyTimeoutMs: Number(busyTimeout?.timeout),
    walAutoCheckpointPages: Number(autoCheckpoint?.wal_autocheckpoint),
    journalSizeLimitBytes: Number(journalLimit?.journal_size_limit),
    cacheSizeKib: -Number(cacheSize?.cache_size),
    mmapSizeBytes: Number(mmapSize?.mmap_size),
    tempStore: Number(tempStore?.temp_store),
  };
}

async function applySqliteProfile(connection, profile, {
  enableWal = false,
  verify = true,
} = {}) {
  connection.configure("busyTimeout", profile.busyTimeoutMs);
  await connectionRun(connection, "PRAGMA foreign_keys = ON");
  if (enableWal) {
    const journal = await connectionGet(connection, "PRAGMA journal_mode = WAL");
    if (String(journal?.journal_mode || "").toLowerCase() !== "wal") {
      throw new Error("SQLite refused WAL journal mode");
    }
  }
  await connectionRun(connection, `PRAGMA synchronous = ${profile.synchronous}`);
  await connectionRun(connection, `PRAGMA busy_timeout = ${profile.busyTimeoutMs}`);
  await connectionRun(
    connection,
    `PRAGMA wal_autocheckpoint = ${profile.walAutoCheckpointPages}`,
  );
  await connectionRun(
    connection,
    `PRAGMA journal_size_limit = ${profile.journalSizeLimitBytes}`,
  );
  // A negative cache_size is a KiB budget rather than a page count, so the cache
  // does not silently shrink if the page size ever changes.
  await connectionRun(
    connection,
    `PRAGMA cache_size = -${profile.cacheSizeKib}`,
  );
  await connectionRun(connection, `PRAGMA mmap_size = ${profile.mmapSizeBytes}`);
  // Sorting and the temp b-trees behind GROUP BY / DISTINCT stay in memory
  // instead of writing a spill file next to the database.
  await connectionRun(connection, "PRAGMA temp_store = MEMORY");
  if (!verify) return null;
  const applied = await readAppliedSqliteProfile(connection);
  const expectedSynchronous = SYNCHRONOUS_VALUES[profile.synchronous];
  if (
    applied.journalMode !== "wal" ||
    applied.synchronous !== expectedSynchronous ||
    applied.foreignKeys !== 1 ||
    applied.busyTimeoutMs !== profile.busyTimeoutMs ||
    applied.walAutoCheckpointPages !== profile.walAutoCheckpointPages ||
    applied.journalSizeLimitBytes !== profile.journalSizeLimitBytes ||
    applied.cacheSizeKib !== profile.cacheSizeKib ||
    applied.mmapSizeBytes !== profile.mmapSizeBytes ||
    applied.tempStore !== TEMP_STORE_MEMORY
  ) {
    throw new Error(`SQLite profile verification failed: ${JSON.stringify(applied)}`);
  }
  return applied;
}

async function checkpointWal(connection, mode = "PASSIVE") {
  const normalizedMode = String(mode).trim().toUpperCase();
  if (!["PASSIVE", "FULL", "RESTART", "TRUNCATE"].includes(normalizedMode)) {
    throw new Error("SQLite checkpoint mode must be PASSIVE, FULL, RESTART, or TRUNCATE");
  }
  const row = await connectionGet(
    connection,
    `PRAGMA wal_checkpoint(${normalizedMode})`,
  );
  return {
    mode: normalizedMode,
    busy: Number(row?.busy || 0),
    logFrames: Number(row?.log ?? -1),
    checkpointedFrames: Number(row?.checkpointed ?? -1),
  };
}

function hardenDatabaseStorage(databasePath, { production = false } = {}) {
  if (!production || process.platform === "win32") return false;
  const resolvedPath = path.resolve(databasePath);
  ensurePrivateDirectory(path.dirname(resolvedPath));
  for (const suffix of ["", "-wal", "-shm", ".lock"]) {
    const candidate = `${resolvedPath}${suffix}`;
    if (fs.existsSync(candidate)) hardenPathPermissions(candidate, 0o600);
  }
  return true;
}

function backupConnection(connection, destinationPath) {
  return new Promise((resolve, reject) => {
    let backup;
    let settled = false;
    const settle = (error) => {
      if (settled) return;
      settled = true;
      if (error) reject(error);
      else resolve();
    };
    backup = connection.backup(destinationPath, (initError) => {
      if (initError) {
        backup.finish(() => settle(initError));
        return;
      }
      backup.step(-1, (stepError) => {
        backup.finish((finishError) => settle(stepError || finishError || null));
      });
    });
  });
}

function fsyncFile(filePath) {
  const descriptor = fs.openSync(filePath, "r+");
  try {
    fs.fsyncSync(descriptor);
  } finally {
    fs.closeSync(descriptor);
  }
}

function fsyncDirectory(directoryPath) {
  if (process.platform === "win32") return;
  const descriptor = fs.openSync(directoryPath, "r");
  try {
    fs.fsyncSync(descriptor);
  } finally {
    fs.closeSync(descriptor);
  }
}

function sha256File(filePath) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash("sha256");
    const input = fs.createReadStream(filePath);
    input.on("error", reject);
    input.on("data", (chunk) => hash.update(chunk));
    input.on("end", () => resolve(hash.digest("hex")));
  });
}

async function verifySqliteDatabase(databasePath, {
  expectedSchemaVersion = null,
} = {}) {
  const resolvedPath = path.resolve(databasePath);
  if (!fs.existsSync(resolvedPath) || !fs.statSync(resolvedPath).isFile()) {
    throw new Error(`SQLite database does not exist: ${resolvedPath}`);
  }
  const connection = await openDatabase(resolvedPath);
  try {
    connection.configure("busyTimeout", 5000);
    await connectionRun(connection, "PRAGMA query_only = ON");
    const integrityRows = await connectionAll(connection, "PRAGMA integrity_check");
    const integrityMessages = integrityRows.map((row) => row.integrity_check);
    if (integrityMessages.length !== 1 || integrityMessages[0] !== "ok") {
      throw new Error(`SQLite integrity_check failed: ${integrityMessages.join("; ")}`);
    }
    const foreignKeyViolations = await connectionAll(connection, "PRAGMA foreign_key_check");
    if (foreignKeyViolations.length > 0) {
      throw new Error(
        `SQLite foreign_key_check found ${foreignKeyViolations.length} violation(s)`,
      );
    }
    const versionRow = await connectionGet(connection, "PRAGMA user_version");
    const schemaVersion = Number(versionRow?.user_version || 0);
    if (
      expectedSchemaVersion !== null &&
      schemaVersion !== Number(expectedSchemaVersion)
    ) {
      throw new Error(
        `SQLite schema v${schemaVersion} does not match expected v${expectedSchemaVersion}`,
      );
    }
    return {
      databasePath: resolvedPath,
      schemaVersion,
      integrity: "ok",
      foreignKeyViolations: 0,
    };
  } finally {
    await closeConnection(connection);
  }
}

function temporarySibling(targetPath, label) {
  return `${targetPath}.${label}-${process.pid}-${crypto.randomBytes(8).toString("hex")}`;
}

function publishFileExclusive(temporaryPath, targetPath) {
  fs.linkSync(temporaryPath, targetPath);
  fs.unlinkSync(temporaryPath);
  fsyncDirectory(path.dirname(targetPath));
}

function writeJsonExclusive(targetPath, value) {
  const temporaryPath = temporarySibling(targetPath, "tmp");
  const descriptor = fs.openSync(
    temporaryPath,
    fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY,
    0o600,
  );
  try {
    fs.writeFileSync(descriptor, `${JSON.stringify(value, null, 2)}\n`, "utf8");
    fs.fsyncSync(descriptor);
  } finally {
    fs.closeSync(descriptor);
  }
  hardenPathPermissions(temporaryPath, 0o600);
  try {
    publishFileExclusive(temporaryPath, targetPath);
  } catch (error) {
    try {
      fs.unlinkSync(temporaryPath);
    } catch (cleanupError) {
      if (cleanupError.code !== "ENOENT") throw cleanupError;
    }
    throw error;
  }
}

function normalizeMediaRoots(mediaRoots = []) {
  const labels = new Set();
  return mediaRoots.map((root) => {
    const label = String(root.label || "").trim();
    if (!/^[a-z][a-z0-9-]*$/.test(label) || labels.has(label)) {
      throw new Error(`Invalid or duplicate media root label: ${label || "<empty>"}`);
    }
    labels.add(label);
    return {
      label,
      sourcePath: path.resolve(root.sourcePath),
      exclude: new Set((root.exclude || []).map((item) => String(item).replace(/\\/g, "/"))),
    };
  });
}

function pathIsInside(parentPath, candidatePath) {
  const relative = path.relative(parentPath, candidatePath);
  return relative === "" || (!relative.startsWith("..") && !path.isAbsolute(relative));
}

async function copyMediaDirectory(sourceRoot, destinationRoot, exclude) {
  const files = [];
  if (!fs.existsSync(sourceRoot)) return { exists: false, files };
  if (!fs.statSync(sourceRoot).isDirectory()) {
    throw new Error(`Media root is not a directory: ${sourceRoot}`);
  }
  const walk = async (relativeDirectory = "") => {
    const sourceDirectory = path.join(sourceRoot, relativeDirectory);
    const entries = fs.readdirSync(sourceDirectory, { withFileTypes: true })
      .sort((left, right) => left.name.localeCompare(right.name));
    for (const entry of entries) {
      const relativePath = path.join(relativeDirectory, entry.name);
      const portablePath = relativePath.replace(/\\/g, "/");
      if ([...exclude].some(
        (prefix) => portablePath === prefix || portablePath.startsWith(`${prefix}/`),
      )) continue;
      const sourcePath = path.join(sourceRoot, relativePath);
      const destinationPath = path.join(destinationRoot, relativePath);
      if (entry.isSymbolicLink()) {
        throw new Error(`Symbolic links are unsupported in media backups: ${sourcePath}`);
      }
      if (entry.isDirectory()) {
        fs.mkdirSync(destinationPath, { recursive: true, mode: 0o700 });
        await walk(relativePath);
        continue;
      }
      if (!entry.isFile()) {
        throw new Error(`Unsupported media filesystem entry: ${sourcePath}`);
      }
      fs.mkdirSync(path.dirname(destinationPath), { recursive: true, mode: 0o700 });
      fs.copyFileSync(sourcePath, destinationPath, fs.constants.COPYFILE_EXCL);
      hardenPathPermissions(destinationPath, 0o600);
      fsyncFile(destinationPath);
      const stat = fs.statSync(destinationPath);
      files.push({
        path: portablePath,
        sizeBytes: stat.size,
        sha256: await sha256File(destinationPath),
      });
    }
  };
  fs.mkdirSync(destinationRoot, { recursive: true, mode: 0o700 });
  await walk();
  return { exists: true, files };
}

async function createMediaSnapshot(mediaRoots, temporaryDirectory, finalDirectory) {
  const roots = normalizeMediaRoots(mediaRoots);
  for (const root of roots) {
    if (pathIsInside(root.sourcePath, finalDirectory)) {
      throw new Error("Media backup destination must be outside every media root");
    }
  }
  fs.mkdirSync(temporaryDirectory, { recursive: false, mode: 0o700 });
  const result = [];
  for (const root of roots) {
    const destinationRoot = path.join(temporaryDirectory, root.label);
    const inventory = await copyMediaDirectory(
      root.sourcePath,
      destinationRoot,
      root.exclude,
    );
    result.push({
      label: root.label,
      directory: root.label,
      exists: inventory.exists,
      files: inventory.files,
    });
  }
  fsyncDirectory(temporaryDirectory);
  return result;
}

async function createSqliteBackup({
  sourceConnection,
  sourceDatabasePath,
  destinationPath,
  expectedSchemaVersion = null,
  purpose = "operator-backup",
  mediaRoots = [],
  includeMedia = false,
  lockPath = defaultLockPath(sourceDatabasePath),
  production = process.env.NODE_ENV === "production",
}) {
  const resolvedSource = path.resolve(sourceDatabasePath);
  const resolvedDestination = path.resolve(destinationPath);
  const manifestPath = `${resolvedDestination}.manifest.json`;
  const mediaDirectory = `${resolvedDestination}.media`;
  if (resolvedSource === resolvedDestination) {
    throw new Error("Backup destination must differ from the source database");
  }
  for (const candidate of [resolvedDestination, manifestPath]) {
    if (fs.existsSync(candidate)) throw new Error(`Backup output already exists: ${candidate}`);
  }
  if (includeMedia && fs.existsSync(mediaDirectory)) {
    throw new Error(`Backup media output already exists: ${mediaDirectory}`);
  }
  fs.mkdirSync(path.dirname(resolvedDestination), { recursive: true });
  if (production) ensurePrivateDirectory(path.dirname(resolvedDestination));

  let offlineLock = null;
  let temporaryDatabase = null;
  let temporaryMedia = null;
  let ownsConnection = false;
  let connection = sourceConnection;
  try {
    if (includeMedia) {
      offlineLock = acquireDatabaseLock(lockPath, { hardenDirectory: production });
    }
    if (!connection) {
      connection = await openDatabase(resolvedSource);
      connection.configure("busyTimeout", 5000);
      ownsConnection = true;
    }
    temporaryDatabase = temporarySibling(resolvedDestination, "tmp");
    await backupConnection(connection, temporaryDatabase);
    fsyncFile(temporaryDatabase);
    hardenPathPermissions(temporaryDatabase, 0o600);
    const verification = await verifySqliteDatabase(temporaryDatabase, {
      expectedSchemaVersion,
    });

    let media = null;
    if (includeMedia) {
      temporaryMedia = temporarySibling(mediaDirectory, "tmp");
      const roots = await createMediaSnapshot(
        mediaRoots,
        temporaryMedia,
        mediaDirectory,
      );
      media = {
        consistency: "offline-database-lock-held",
        directory: path.basename(mediaDirectory),
        roots,
      };
    }

    const stat = fs.statSync(temporaryDatabase);
    const manifest = {
      format: BACKUP_FORMAT,
      formatVersion: BACKUP_FORMAT_VERSION,
      purpose,
      createdAt: new Date().toISOString(),
      database: {
        filename: path.basename(resolvedDestination),
        sizeBytes: stat.size,
        sha256: await sha256File(temporaryDatabase),
        schemaVersion: verification.schemaVersion,
        consistency: "sqlite-online-backup-api",
      },
      media: media || {
        consistency: "not-included",
        warning: "This artifact restores SQLite only; media roots require a separate offline snapshot.",
      },
    };

    if (temporaryMedia) {
      fs.renameSync(temporaryMedia, mediaDirectory);
      temporaryMedia = null;
      fsyncDirectory(path.dirname(mediaDirectory));
    }
    publishFileExclusive(temporaryDatabase, resolvedDestination);
    temporaryDatabase = null;
    hardenPathPermissions(resolvedDestination, 0o600);
    writeJsonExclusive(manifestPath, manifest);
    return {
      backupPath: resolvedDestination,
      manifestPath,
      mediaDirectory: includeMedia ? mediaDirectory : null,
      manifest,
    };
  } finally {
    if (ownsConnection && connection) await closeConnection(connection).catch(() => {});
    if (temporaryDatabase && fs.existsSync(temporaryDatabase)) {
      fs.unlinkSync(temporaryDatabase);
    }
    if (temporaryMedia && fs.existsSync(temporaryMedia)) {
      fs.rmSync(temporaryMedia, { recursive: true, force: true });
    }
    offlineLock?.release();
  }
}

function loadBackupManifest(manifestPath) {
  let manifest;
  try {
    manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  } catch (error) {
    throw new Error(`Cannot read backup manifest ${manifestPath}: ${error.message}`);
  }
  if (
    manifest?.format !== BACKUP_FORMAT ||
    manifest?.formatVersion !== BACKUP_FORMAT_VERSION ||
    !manifest?.database
  ) {
    throw new Error(`Unsupported backup manifest: ${manifestPath}`);
  }
  return manifest;
}

async function verifyMediaSnapshot(manifest, backupPath) {
  if (manifest.media?.consistency === "not-included") {
    return { included: false, files: 0 };
  }
  if (manifest.media?.consistency !== "offline-database-lock-held") {
    throw new Error("Unsupported media consistency marker in backup manifest");
  }
  const backupDirectory = path.dirname(path.resolve(backupPath));
  const mediaDirectory = path.resolve(
    backupDirectory,
    manifest.media.directory,
  );
  if (mediaDirectory === backupDirectory || !pathIsInside(backupDirectory, mediaDirectory)) {
    throw new Error("Media backup directory escapes the backup directory");
  }
  let fileCount = 0;
  for (const root of manifest.media.roots || []) {
    const rootDirectory = path.resolve(mediaDirectory, root.directory);
    if (rootDirectory === mediaDirectory || !pathIsInside(mediaDirectory, rootDirectory)) {
      throw new Error(`Media root escapes the snapshot directory: ${root.label}`);
    }
    if (!root.exists) {
      if (fs.existsSync(rootDirectory) && fs.readdirSync(rootDirectory).length > 0) {
        throw new Error(`Unexpected files for absent media root: ${root.label}`);
      }
      continue;
    }
    const expectedPaths = new Set();
    for (const file of root.files || []) {
      const filePath = path.resolve(rootDirectory, ...file.path.split("/"));
      if (
        filePath === rootDirectory ||
        !pathIsInside(rootDirectory, filePath) ||
        !fs.existsSync(filePath)
      ) {
        throw new Error(`Missing media backup file: ${root.label}/${file.path}`);
      }
      if (expectedPaths.has(file.path)) {
        throw new Error(`Duplicate media backup entry: ${root.label}/${file.path}`);
      }
      expectedPaths.add(file.path);
      const stat = fs.statSync(filePath);
      if (!stat.isFile() || stat.size !== file.sizeBytes) {
        throw new Error(`Media backup size mismatch: ${root.label}/${file.path}`);
      }
      if ((await sha256File(filePath)) !== file.sha256) {
        throw new Error(`Media backup checksum mismatch: ${root.label}/${file.path}`);
      }
      fileCount += 1;
    }
    const actualPaths = [];
    const walk = (directory, relativeDirectory = "") => {
      for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
        const relativePath = path.join(relativeDirectory, entry.name);
        const portablePath = relativePath.replace(/\\/g, "/");
        const entryPath = path.join(directory, entry.name);
        if (entry.isSymbolicLink()) {
          throw new Error(`Symbolic link found in media backup: ${root.label}/${portablePath}`);
        }
        if (entry.isDirectory()) walk(entryPath, relativePath);
        else if (entry.isFile()) actualPaths.push(portablePath);
        else throw new Error(`Unsupported entry in media backup: ${root.label}/${portablePath}`);
      }
    };
    walk(rootDirectory);
    actualPaths.sort();
    const expectedSorted = [...expectedPaths].sort();
    if (JSON.stringify(actualPaths) !== JSON.stringify(expectedSorted)) {
      throw new Error(`Media backup inventory mismatch: ${root.label}`);
    }
  }
  return { included: true, files: fileCount, mediaDirectory };
}

async function inventoryMediaRoot(root) {
  const files = [];
  if (!fs.existsSync(root.sourcePath)) return { exists: false, files };
  if (!fs.statSync(root.sourcePath).isDirectory()) {
    throw new Error(`Media root is not a directory: ${root.sourcePath}`);
  }
  const walk = async (directory, relativeDirectory = "") => {
    const entries = fs.readdirSync(directory, { withFileTypes: true })
      .sort((left, right) => left.name.localeCompare(right.name));
    for (const entry of entries) {
      const relativePath = path.join(relativeDirectory, entry.name);
      const portablePath = relativePath.replace(/\\/g, "/");
      if ([...root.exclude].some(
        (prefix) => portablePath === prefix || portablePath.startsWith(`${prefix}/`),
      )) continue;
      const entryPath = path.join(directory, entry.name);
      if (entry.isSymbolicLink()) {
        throw new Error(`Symbolic link found in media root: ${entryPath}`);
      }
      if (entry.isDirectory()) await walk(entryPath, relativePath);
      else if (entry.isFile()) {
        const stat = fs.statSync(entryPath);
        files.push({
          path: portablePath,
          sizeBytes: stat.size,
          sha256: await sha256File(entryPath),
        });
      } else throw new Error(`Unsupported entry in media root: ${entryPath}`);
    }
  };
  await walk(root.sourcePath);
  return { exists: true, files };
}

async function verifyMediaRootsAgainstManifest(manifest, mediaRoots) {
  if (manifest.media?.consistency !== "offline-database-lock-held") {
    throw new Error("Backup does not contain an offline media snapshot");
  }
  const configuredRoots = new Map(
    normalizeMediaRoots(mediaRoots).map((root) => [root.label, root]),
  );
  let fileCount = 0;
  for (const expectedRoot of manifest.media.roots || []) {
    const configuredRoot = configuredRoots.get(expectedRoot.label);
    if (!configuredRoot) {
      throw new Error(`No target path configured for media root: ${expectedRoot.label}`);
    }
    const actual = await inventoryMediaRoot(configuredRoot);
    const expectedFiles = [...(expectedRoot.files || [])]
      .sort((left, right) => left.path.localeCompare(right.path));
    actual.files.sort((left, right) => left.path.localeCompare(right.path));
    if (
      expectedRoot.exists !== actual.exists ||
      JSON.stringify(expectedFiles) !== JSON.stringify(actual.files)
    ) {
      throw new Error(`Live media root does not match backup: ${expectedRoot.label}`);
    }
    fileCount += actual.files.length;
  }
  return { matched: true, roots: manifest.media.roots.length, files: fileCount };
}

async function verifyBackupArtifact(backupPath, {
  manifestPath = `${path.resolve(backupPath)}.manifest.json`,
  expectedSchemaVersion = null,
  verifyMedia = false,
} = {}) {
  const resolvedBackup = path.resolve(backupPath);
  const resolvedManifest = path.resolve(manifestPath);
  const manifest = loadBackupManifest(resolvedManifest);
  const stat = fs.statSync(resolvedBackup);
  if (stat.size !== manifest.database.sizeBytes) {
    throw new Error("Backup size does not match its manifest");
  }
  const digest = await sha256File(resolvedBackup);
  if (digest !== manifest.database.sha256) {
    throw new Error("Backup SHA-256 does not match its manifest");
  }
  const requiredVersion = expectedSchemaVersion ?? manifest.database.schemaVersion;
  const database = await verifySqliteDatabase(resolvedBackup, {
    expectedSchemaVersion: requiredVersion,
  });
  if (database.schemaVersion !== manifest.database.schemaVersion) {
    throw new Error("Backup schema version does not match its manifest");
  }
  const media = verifyMedia
    ? await verifyMediaSnapshot(manifest, resolvedBackup)
    : { included: manifest.media?.consistency !== "not-included", verified: false };
  return {
    backupPath: resolvedBackup,
    manifestPath: resolvedManifest,
    manifest,
    database,
    media,
  };
}

function moveDatabaseSet(sourceBase, destinationBase) {
  const moved = [];
  try {
    for (const suffix of ["", "-wal", "-shm"]) {
      const source = `${sourceBase}${suffix}`;
      if (!fs.existsSync(source)) continue;
      const destination = `${destinationBase}${suffix}`;
      if (fs.existsSync(destination)) {
        throw new Error(`Refusing to overwrite preserved database file: ${destination}`);
      }
      fs.renameSync(source, destination);
      moved.push({ source, destination });
    }
    return moved;
  } catch (error) {
    rollbackMovedSet(moved);
    throw error;
  }
}

function rollbackMovedSet(moved) {
  for (const item of [...moved].reverse()) {
    if (fs.existsSync(item.destination) && !fs.existsSync(item.source)) {
      fs.renameSync(item.destination, item.source);
    }
  }
}

async function restoreSqliteBackup({
  backupPath,
  databasePath,
  manifestPath = `${path.resolve(backupPath)}.manifest.json`,
  expectedSchemaVersion,
  force = false,
  lockPath = defaultLockPath(databasePath),
  production = process.env.NODE_ENV === "production",
}) {
  if (!force) throw new Error("Restore requires the explicit --force flag");
  const resolvedBackup = path.resolve(backupPath);
  const resolvedDatabase = path.resolve(databasePath);
  if (resolvedBackup === resolvedDatabase) {
    throw new Error("Restore source and target database must differ");
  }
  const artifact = await verifyBackupArtifact(resolvedBackup, {
    manifestPath,
    expectedSchemaVersion,
    verifyMedia: true,
  });

  fs.mkdirSync(path.dirname(resolvedDatabase), { recursive: true });
  if (production) ensurePrivateDirectory(path.dirname(resolvedDatabase));
  const lock = acquireDatabaseLock(lockPath, { hardenDirectory: production });
  const timestamp = new Date().toISOString().replace(/[:.]/g, "-");
  const preservedDatabasePath = `${resolvedDatabase}.pre-restore-${timestamp}`;
  const failedRestorePath = `${resolvedDatabase}.failed-restore-${timestamp}`;
  const stagePath = temporarySibling(resolvedDatabase, "restore-stage");
  let preserved = [];
  let installed = false;
  try {
    if (
      !fs.existsSync(resolvedDatabase) &&
      (fs.existsSync(`${resolvedDatabase}-wal`) || fs.existsSync(`${resolvedDatabase}-shm`))
    ) {
      throw new Error("Target has SQLite sidecars but no main database file");
    }
    fs.copyFileSync(resolvedBackup, stagePath, fs.constants.COPYFILE_EXCL);
    hardenPathPermissions(stagePath, 0o600);
    fsyncFile(stagePath);
    if ((await sha256File(stagePath)) !== artifact.manifest.database.sha256) {
      throw new Error("Restore staging checksum mismatch");
    }
    await verifySqliteDatabase(stagePath, { expectedSchemaVersion });

    preserved = moveDatabaseSet(resolvedDatabase, preservedDatabasePath);
    fs.renameSync(stagePath, resolvedDatabase);
    installed = true;
    fsyncDirectory(path.dirname(resolvedDatabase));
    hardenDatabaseStorage(resolvedDatabase, { production });
    await verifySqliteDatabase(resolvedDatabase, { expectedSchemaVersion });
    return {
      databasePath: resolvedDatabase,
      preservedDatabasePath: preserved.length > 0 ? preservedDatabasePath : null,
      backupPath: resolvedBackup,
    };
  } catch (error) {
    if (installed) {
      moveDatabaseSet(resolvedDatabase, failedRestorePath);
    } else if (fs.existsSync(stagePath)) {
      fs.unlinkSync(stagePath);
    }
    rollbackMovedSet(preserved);
    throw error;
  } finally {
    lock.release();
  }
}

module.exports = {
  BACKUP_FORMAT,
  BACKUP_FORMAT_VERSION,
  SYNCHRONOUS_VALUES,
  TEMP_STORE_MEMORY,
  getVacuumPolicy,
  applySqliteProfile,
  checkpointWal,
  closeConnection,
  connectionAll,
  connectionGet,
  connectionRun,
  createSqliteBackup,
  hardenDatabaseStorage,
  loadBackupManifest,
  openDatabase,
  readAppliedSqliteProfile,
  resolveSqliteProfile,
  restoreSqliteBackup,
  sha256File,
  verifyBackupArtifact,
  verifyMediaRootsAgainstManifest,
  verifyMediaSnapshot,
  verifySqliteDatabase,
};
