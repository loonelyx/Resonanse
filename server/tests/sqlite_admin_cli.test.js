const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");
const sqlite3 = require("sqlite3").verbose();

const {
  applySqliteProfile,
  closeConnection,
  connectionRun,
  resolveSqliteProfile,
} = require("../sqlite_maintenance");
const { CURRENT_SCHEMA_VERSION } = require("../schema_version");

const serverDirectory = path.resolve(__dirname, "..");
const script = path.join(serverDirectory, "scripts", "sqlite-admin.js");

function openWritable(databasePath) {
  return new Promise((resolve, reject) => {
    const connection = new sqlite3.Database(databasePath, (error) => {
      if (error) reject(error);
      else resolve(connection);
    });
  });
}

async function createProductionLikeDatabase(databasePath, schemaVersion) {
  const connection = await openWritable(databasePath);
  try {
    await applySqliteProfile(
      connection,
      resolveSqliteProfile({ NODE_ENV: "test" }),
      { enableWal: true },
    );
    await connectionRun(
      connection,
      "CREATE TABLE rooms (room_id TEXT PRIMARY KEY, name TEXT NOT NULL)",
    );
    await connectionRun(connection, "INSERT INTO rooms(room_id, name) VALUES (?, ?)", [
      "room-1",
      "Backup drill",
    ]);
    await connectionRun(connection, `PRAGMA user_version = ${Number(schemaVersion)}`);
  } finally {
    await closeConnection(connection);
  }
}

function runAdmin(args, env = {}) {
  return spawnSync(process.execPath, [script, ...args], {
    cwd: serverDirectory,
    env: { ...process.env, ...env },
    encoding: "utf8",
  });
}

describe("sqlite-admin CLI", () => {
  let tempDirectory;

  beforeEach(() => {
    tempDirectory = fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-admin-"));
  });

  afterEach(() => {
    fs.rmSync(tempDirectory, { recursive: true, force: true });
  });

  test("expects the same schema version the server writes", () => {
    // Regression guard: the CLI used to hardcode its own constant, which made
    // every backup command fail after a server-side migration.
    // database.js is not required here on purpose: importing it opens a SQLite
    // connection as a module side effect.
    const cliSource = fs.readFileSync(script, "utf8");
    expect(cliSource).toContain('require("../schema_version")');
    expect(cliSource).not.toMatch(/CURRENT_SCHEMA_VERSION\s*=\s*\d+/);
    const databaseSource = fs.readFileSync(
      path.join(serverDirectory, "database.js"),
      "utf8",
    );
    expect(databaseSource).toContain('require("./schema_version")');
    expect(databaseSource).not.toMatch(/CURRENT_SCHEMA_VERSION\s*=\s*\d+/);
  });

  test("backs up, verifies and restores a database at the current schema version", async () => {
    const databasePath = path.join(tempDirectory, "resonanse.db");
    const backupPath = path.join(tempDirectory, "backups", "snapshot.sqlite3");
    await createProductionLikeDatabase(databasePath, CURRENT_SCHEMA_VERSION);

    const backup = runAdmin(["backup", "--db", databasePath, "--output", backupPath]);
    expect(backup.stderr).toBe("");
    expect(backup.status).toBe(0);
    const report = JSON.parse(backup.stdout);
    expect(report.schemaVersion).toBe(CURRENT_SCHEMA_VERSION);
    expect(fs.existsSync(backupPath)).toBe(true);
    expect(fs.existsSync(`${backupPath}.manifest.json`)).toBe(true);

    const verify = runAdmin(["verify", "--backup", backupPath]);
    expect(verify.status).toBe(0);
    expect(JSON.parse(verify.stdout).database.schemaVersion).toBe(CURRENT_SCHEMA_VERSION);

    const restoreTarget = path.join(tempDirectory, "restored", "resonanse.db");
    const restore = runAdmin([
      "restore",
      "--backup", backupPath,
      "--db", restoreTarget,
      "--force",
    ]);
    expect(restore.stderr).toBe("");
    expect(restore.status).toBe(0);
    expect(fs.existsSync(restoreTarget)).toBe(true);
  }, 30000);

  test("refuses a snapshot whose schema version is stale", async () => {
    const databasePath = path.join(tempDirectory, "legacy.db");
    await createProductionLikeDatabase(databasePath, CURRENT_SCHEMA_VERSION - 1);

    const backup = runAdmin([
      "backup",
      "--db", databasePath,
      "--output", path.join(tempDirectory, "legacy-backup.sqlite3"),
    ]);

    expect(backup.status).toBe(1);
    expect(backup.stderr).toContain(
      `does not match expected v${CURRENT_SCHEMA_VERSION}`,
    );
  }, 30000);
});
