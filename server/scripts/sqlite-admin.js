#!/usr/bin/env node

const path = require("path");
const {
  createSqliteBackup,
  restoreSqliteBackup,
  verifyBackupArtifact,
  verifyMediaRootsAgainstManifest,
} = require("../sqlite_maintenance");
const { CURRENT_SCHEMA_VERSION } = require("../schema_version");

const serverDirectory = path.resolve(__dirname, "..");

function parseArguments(argv) {
  const [command, ...rest] = argv;
  const options = {};
  for (let index = 0; index < rest.length; index += 1) {
    const argument = rest[index];
    if (!argument.startsWith("--")) throw new Error(`Unexpected argument: ${argument}`);
    const name = argument.slice(2);
    const next = rest[index + 1];
    if (next && !next.startsWith("--")) {
      options[name] = next;
      index += 1;
    } else {
      options[name] = true;
    }
  }
  return { command, options };
}

function assertKnownOptions(options, allowed) {
  for (const name of Object.keys(options)) {
    if (!allowed.includes(name)) throw new Error(`Unknown option: --${name}`);
  }
}

function databasePath(options) {
  return path.resolve(
    String(options.db || process.env.RESONANSE_DB_PATH || path.join(serverDirectory, "resonanse.db")),
  );
}

function lockPath(options, resolvedDatabasePath) {
  const configured = String(
    options.lock || process.env.RESONANSE_DB_LOCK_PATH || "",
  ).trim();
  return configured ? path.resolve(configured) : `${resolvedDatabasePath}.lock`;
}

function defaultBackupPath() {
  const directory = path.resolve(
    process.env.RESONANSE_BACKUP_DIR || path.join(serverDirectory, "backups"),
  );
  const timestamp = new Date().toISOString().replace(/[:.]/g, "-");
  return path.join(directory, `resonanse-${timestamp}.sqlite3`);
}

function mediaRoots() {
  const catalogMedia = path.resolve(
    process.env.RESONANSE_CATALOG_MEDIA_DIR || path.join(serverDirectory, "catalog-media"),
  );
  return [
    {
      label: "room-uploads",
      sourcePath: path.resolve(
        process.env.RESONANSE_UPLOADS_DIR || path.join(serverDirectory, "uploads"),
      ),
    },
    {
      label: "catalog-media",
      sourcePath: catalogMedia,
      exclude: [".staging"],
    },
  ];
}

function printUsage() {
  process.stdout.write(`Resonanse SQLite administration\n\n` +
    `  sqlite-admin.js backup [--db PATH] [--output PATH] [--include-media]\n` +
    `  sqlite-admin.js verify --backup PATH [--manifest PATH] [--media] [--media-target]\n` +
    `  sqlite-admin.js restore --backup PATH [--manifest PATH] [--db PATH] --force\n\n` +
    `Online backup is safe while the server is running. --include-media is offline:\n` +
    `it acquires the server process lock and therefore requires the server to be stopped.\n`);
}

async function run() {
  const { command, options } = parseArguments(process.argv.slice(2));
  if (!command || command === "help" || options.help) {
    printUsage();
    return;
  }

  if (command === "backup") {
    assertKnownOptions(options, ["db", "lock", "output", "include-media", "help"]);
    const sourceDatabasePath = databasePath(options);
    const result = await createSqliteBackup({
      sourceDatabasePath,
      destinationPath: path.resolve(String(options.output || defaultBackupPath())),
      expectedSchemaVersion: CURRENT_SCHEMA_VERSION,
      includeMedia: options["include-media"] === true,
      mediaRoots: mediaRoots(),
      lockPath: lockPath(options, sourceDatabasePath),
    });
    const mediaFiles = result.manifest.media?.roots?.reduce(
      (total, root) => total + (root.files?.length || 0),
      0,
    ) || 0;
    process.stdout.write(`${JSON.stringify({
      backupPath: result.backupPath,
      manifestPath: result.manifestPath,
      mediaDirectory: result.mediaDirectory,
      schemaVersion: result.manifest.database.schemaVersion,
      mediaConsistency: result.manifest.media.consistency,
      mediaFiles,
    }, null, 2)}\n`);
    return;
  }

  if (command === "verify") {
    assertKnownOptions(options, ["backup", "manifest", "media", "media-target", "help"]);
    if (!options.backup || options.backup === true) {
      throw new Error("verify requires --backup PATH");
    }
    const result = await verifyBackupArtifact(path.resolve(options.backup), {
      manifestPath: options.manifest && options.manifest !== true
        ? path.resolve(options.manifest)
        : undefined,
      expectedSchemaVersion: CURRENT_SCHEMA_VERSION,
      verifyMedia: options.media === true,
    });
    if (options["media-target"] === true) {
      result.liveMedia = await verifyMediaRootsAgainstManifest(
        result.manifest,
        mediaRoots(),
      );
    }
    process.stdout.write(`${JSON.stringify({
      backupPath: result.backupPath,
      manifestPath: result.manifestPath,
      database: result.database,
      media: result.media,
      liveMedia: result.liveMedia || null,
    }, null, 2)}\n`);
    return;
  }

  if (command === "restore") {
    assertKnownOptions(options, ["backup", "manifest", "db", "lock", "force", "help"]);
    if (!options.backup || options.backup === true) {
      throw new Error("restore requires --backup PATH");
    }
    const targetDatabasePath = databasePath(options);
    const result = await restoreSqliteBackup({
      backupPath: path.resolve(options.backup),
      manifestPath: options.manifest && options.manifest !== true
        ? path.resolve(options.manifest)
        : undefined,
      databasePath: targetDatabasePath,
      expectedSchemaVersion: CURRENT_SCHEMA_VERSION,
      force: options.force === true,
      lockPath: lockPath(options, targetDatabasePath),
    });
    process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
    return;
  }

  throw new Error(`Unknown command: ${command}`);
}

run().catch((error) => {
  process.stderr.write(`SQLite administration failed: ${error.message}\n`);
  process.exitCode = 1;
});
