const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const serverDirectory = path.resolve(__dirname, "..");

function runNode(source, env = {}) {
  const scriptPath = path.join(
    fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-open-")),
    "probe.js",
  );
  fs.writeFileSync(scriptPath, source, "utf8");
  try {
    return spawnSync(process.execPath, [scriptPath], {
      cwd: serverDirectory,
      env: { ...process.env, ...env },
      encoding: "utf8",
    });
  } finally {
    fs.rmSync(path.dirname(scriptPath), { recursive: true, force: true });
  }
}

describe("SQLite open failure handling", () => {
  let tempDirectory;

  beforeEach(() => {
    tempDirectory = fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-cantopen-"));
  });

  afterEach(() => {
    fs.rmSync(tempDirectory, { recursive: true, force: true });
  });

  test("initDatabase rejects instead of terminating the process", () => {
    // A directory can never be opened as a database file, which is the same
    // class of failure as SQLITE_CANTOPEN or EMFILE in production.
    const unopenablePath = path.join(tempDirectory, "as-a-directory.db");
    fs.mkdirSync(unopenablePath, { recursive: true });

    const result = runNode(
      `const db = require(${JSON.stringify(path.join(serverDirectory, "database.js"))});
       db.initDatabase().then(
         () => { process.stdout.write("UNEXPECTED_SUCCESS"); process.exit(0); },
         (error) => { process.stdout.write("REJECTED:" + (error.code || error.message)); process.exit(0); },
       );`,
      {
        NODE_ENV: "development",
        RESONANSE_DB_PATH: unopenablePath,
        RESONANSE_DB_LOCK_PATH: path.join(tempDirectory, "probe.lock"),
      },
    );

    expect(result.status).toBe(0);
    expect(result.stdout).toContain("REJECTED:");
    expect(result.stdout).not.toContain("UNEXPECTED_SUCCESS");
  }, 30000);

  test("startServer surfaces the open failure without an unhandled crash", () => {
    const unopenablePath = path.join(tempDirectory, "server-directory.db");
    fs.mkdirSync(unopenablePath, { recursive: true });

    const result = runNode(
      `const { startServer } = require(${JSON.stringify(path.join(serverDirectory, "index.js"))});
       startServer({ installSignalHandlers: false }).then(
         () => { process.stdout.write("UNEXPECTED_SUCCESS"); process.exit(0); },
         (error) => { process.stdout.write("THREW:" + (error.code || error.message)); process.exit(0); },
       );`,
      {
        NODE_ENV: "development",
        HTTP_PORT: "0",
        WS_PORT: "0",
        RESONANSE_DB_PATH: unopenablePath,
        RESONANSE_DB_LOCK_PATH: path.join(tempDirectory, "server.lock"),
        RESONANSE_CATALOG_ENABLED: "false",
      },
    );

    expect(result.stdout).toContain("THREW:");
    expect(result.status).toBe(0);
  }, 30000);
});
