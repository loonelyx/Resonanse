const { spawnSync } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");

const {
  DatabaseLockedError,
  acquireDatabaseLock,
  inspectDatabaseLock,
  readLockMetadata,
} = require("../database_lock");

describe("database process lock", () => {
  let tempDirectory;
  let lockPath;

  beforeEach(() => {
    tempDirectory = fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-lock-"));
    lockPath = path.join(tempDirectory, "resonanse.db.lock");
  });

  afterEach(() => {
    fs.rmSync(tempDirectory, { recursive: true, force: true });
  });

  test("rejects a second process while the owner is alive", () => {
    const lock = acquireDatabaseLock(lockPath);
    try {
      expect(() => acquireDatabaseLock(lockPath)).toThrow(DatabaseLockedError);
      const script = `
        const { acquireDatabaseLock } = require(${JSON.stringify(
          path.resolve(__dirname, "../database_lock.js"),
        )});
        try {
          acquireDatabaseLock(process.argv[1]);
          process.exit(0);
        } catch (error) {
          process.exit(error.code === "DATABASE_ALREADY_LOCKED" ? 23 : 24);
        }
      `;
      const child = spawnSync(process.execPath, ["-e", script, lockPath], {
        encoding: "utf8",
      });
      expect(child.status).toBe(23);
      expect(inspectDatabaseLock(lockPath)).toMatchObject({ exists: true, live: true });
    } finally {
      lock.release();
    }
    expect(fs.existsSync(lockPath)).toBe(false);
  });

  test("atomically reclaims a stale lock and leaves malformed locks fail-closed", () => {
    fs.writeFileSync(lockPath, JSON.stringify({
      format: "resonanse-database-lock",
      version: 1,
      pid: 99999999,
      hostname: "stale-host",
      startedAt: "2026-01-01T00:00:00.000Z",
      instanceId: "stale-instance",
    }));
    // Same host as the recorded owner: a dead pid here really is stale.
    const replacement = acquireDatabaseLock(lockPath, {
      processAlive: () => false,
      hostname: "stale-host",
    });
    expect(replacement.metadata.instanceId).not.toBe("stale-instance");
    expect(fs.readdirSync(tempDirectory).filter((name) => name.includes(".stale-")))
      .toEqual([]);
    replacement.release();

    fs.writeFileSync(lockPath, "not-json");
    expect(() => acquireDatabaseLock(lockPath, { processAlive: () => false }))
      .toThrow(DatabaseLockedError);
  });

  // On a shared volume another machine's pid means nothing locally. Trusting
  // processAlive there would delete a live lock and put two servers on one
  // SQLite file.
  test("treats a lock owned by another host as live even when the pid looks dead", () => {
    fs.writeFileSync(lockPath, JSON.stringify({
      format: "resonanse-database-lock",
      version: 1,
      pid: 4242,
      hostname: "other-machine",
      startedAt: "2026-01-01T00:00:00.000Z",
      instanceId: "remote-instance",
    }));

    expect(
      inspectDatabaseLock(lockPath, {
        processAlive: () => false,
        hostname: "this-machine",
      }),
    ).toMatchObject({ exists: true, live: true, foreignHost: true });

    expect(() => acquireDatabaseLock(lockPath, {
      processAlive: () => false,
      hostname: "this-machine",
    })).toThrow(DatabaseLockedError);

    // The foreign lock must survive the refused acquisition.
    expect(readLockMetadata(lockPath)).toMatchObject({
      instanceId: "remote-instance",
    });
  });

  test("uses restrictive POSIX permissions when requested", () => {
    if (process.platform === "win32") return;
    const lock = acquireDatabaseLock(lockPath, { hardenDirectory: true });
    try {
      expect(fs.statSync(tempDirectory).mode & 0o777).toBe(0o700);
      expect(fs.statSync(lockPath).mode & 0o777).toBe(0o600);
    } finally {
      lock.release();
    }
  });
});
