const crypto = require("crypto");
const fs = require("fs");
const os = require("os");
const path = require("path");

const LOCK_FORMAT = "resonanse-database-lock";
const LOCK_VERSION = 1;

class DatabaseLockedError extends Error {
  constructor(lockPath, metadata = null) {
    const owner = metadata?.pid
      ? `pid=${metadata.pid}${metadata.hostname ? ` host=${metadata.hostname}` : ""}`
      : "unknown owner";
    super(`Database is already locked (${owner}): ${lockPath}`);
    this.name = "DatabaseLockedError";
    this.code = "DATABASE_ALREADY_LOCKED";
    this.lockPath = lockPath;
    this.owner = metadata;
  }
}

function defaultLockPath(databasePath) {
  return `${path.resolve(databasePath)}.lock`;
}

function hardenPathPermissions(targetPath, mode) {
  if (process.platform === "win32") return false;
  fs.chmodSync(targetPath, mode);
  return true;
}

function ensurePrivateDirectory(directoryPath) {
  fs.mkdirSync(directoryPath, { recursive: true, mode: 0o700 });
  hardenPathPermissions(directoryPath, 0o700);
}

function isProcessAlive(pid) {
  if (!Number.isSafeInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    // EPERM means a process exists but this account cannot signal it.
    if (error.code === "EPERM") return true;
    if (error.code === "ESRCH") return false;
    throw error;
  }
}

function readLockMetadata(lockPath) {
  try {
    const parsed = JSON.parse(fs.readFileSync(lockPath, "utf8"));
    if (!parsed || typeof parsed !== "object") return null;
    return parsed;
  } catch (error) {
    if (error.code === "ENOENT") return null;
    if (error instanceof SyntaxError) return null;
    throw error;
  }
}

function inspectDatabaseLock(lockPath, {
  processAlive = isProcessAlive,
  hostname = os.hostname(),
} = {}) {
  const resolvedPath = path.resolve(lockPath);
  let stat;
  try {
    stat = fs.lstatSync(resolvedPath);
  } catch (error) {
    if (error.code === "ENOENT") {
      return { exists: false, live: false, lockPath: resolvedPath, metadata: null };
    }
    throw error;
  }
  if (!stat.isFile()) {
    return { exists: true, live: true, lockPath: resolvedPath, metadata: null };
  }
  const metadata = readLockMetadata(resolvedPath);
  const valid = metadata?.format === LOCK_FORMAT &&
    metadata?.version === LOCK_VERSION &&
    Number.isSafeInteger(metadata?.pid) &&
    typeof metadata?.instanceId === "string";
  // A pid is only meaningful on the host that produced it. On a shared volume
  // (NFS/SMB) another machine's live lock carries a pid that means nothing
  // locally — `processAlive` would call it stale and delete it, putting two
  // processes on one SQLite file. A foreign hostname is therefore treated as
  // live regardless of pid: refusing to start is recoverable, sharing the
  // database is not.
  const foreignHost = typeof metadata?.hostname === "string" &&
    metadata.hostname !== "" &&
    metadata.hostname !== hostname;
  return {
    exists: true,
    // An unreadable/foreign lock is treated as live. Silently deleting it
    // would make a malformed file a process-lock bypass.
    live: valid ? (foreignHost || processAlive(metadata.pid)) : true,
    foreignHost,
    lockPath: resolvedPath,
    metadata,
  };
}

function writeNewLock(lockPath, metadata) {
  const descriptor = fs.openSync(
    lockPath,
    fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY,
    0o600,
  );
  try {
    fs.writeFileSync(descriptor, `${JSON.stringify(metadata, null, 2)}\n`, "utf8");
    fs.fsyncSync(descriptor);
  } catch (error) {
    try {
      fs.closeSync(descriptor);
    } catch (closeError) {
      error.closeError = closeError;
    }
    try {
      fs.unlinkSync(lockPath);
    } catch (cleanupError) {
      if (cleanupError.code !== "ENOENT") error.cleanupError = cleanupError;
    }
    throw error;
  }
  fs.closeSync(descriptor);
  hardenPathPermissions(lockPath, 0o600);
}

function acquireDatabaseLock(lockPath, {
  pid = process.pid,
  hostname = os.hostname(),
  now = () => new Date(),
  processAlive = isProcessAlive,
  hardenDirectory = false,
} = {}) {
  const resolvedPath = path.resolve(lockPath);
  fs.mkdirSync(path.dirname(resolvedPath), { recursive: true });
  if (hardenDirectory) ensurePrivateDirectory(path.dirname(resolvedPath));
  const instanceId = crypto.randomBytes(16).toString("hex");
  const metadata = {
    format: LOCK_FORMAT,
    version: LOCK_VERSION,
    pid,
    hostname,
    startedAt: now().toISOString(),
    instanceId,
  };

  for (let attempt = 0; attempt < 8; attempt += 1) {
    try {
      writeNewLock(resolvedPath, metadata);
      let released = false;
      return {
        lockPath: resolvedPath,
        metadata,
        release() {
          if (released) return false;
          const current = readLockMetadata(resolvedPath);
          if (current?.instanceId !== instanceId) {
            throw new Error(`Refusing to release a lock owned by another process: ${resolvedPath}`);
          }
          fs.unlinkSync(resolvedPath);
          released = true;
          return true;
        },
      };
    } catch (error) {
      if (error.code !== "EEXIST") throw error;
    }

    const state = inspectDatabaseLock(resolvedPath, { processAlive, hostname });
    if (!state.exists) continue;
    if (state.live) throw new DatabaseLockedError(resolvedPath, state.metadata);

    // Rename is the claim on the stale inode. It avoids unlinking a newly
    // created live lock if another contender wins between inspection/removal.
    const stalePath = `${resolvedPath}.stale-${pid}-${instanceId}-${attempt}`;
    try {
      fs.renameSync(resolvedPath, stalePath);
    } catch (error) {
      if (error.code === "ENOENT" || error.code === "EEXIST") continue;
      throw error;
    }
    try {
      fs.unlinkSync(stalePath);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
  }

  throw new Error(`Could not acquire database lock after concurrent retries: ${resolvedPath}`);
}

module.exports = {
  DatabaseLockedError,
  acquireDatabaseLock,
  defaultLockPath,
  ensurePrivateDirectory,
  hardenPathPermissions,
  inspectDatabaseLock,
  isProcessAlive,
  readLockMetadata,
};
