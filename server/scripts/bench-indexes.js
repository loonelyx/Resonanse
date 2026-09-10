#!/usr/bin/env node
"use strict";

/**
 * Measures the v8 index migration on a synthetic database at production row
 * counts, using the same sqlite3 driver the server uses.
 *
 * Numbers from reasoning about indexes are worthless: EXPLAIN QUERY PLAN proves
 * a SCAN exists, only a timing says whether removing it matters. Run:
 *
 *   node scripts/bench-indexes.js
 *
 * Every case builds one database, times the operation without the candidate
 * index, adds the index, and times it again on the same data.
 */

const fs = require("fs");
const os = require("os");
const path = require("path");
const sqlite3 = require("sqlite3");

const MESSAGES = Number(process.env.BENCH_MESSAGES || 40_000);
const REPORTS = Number(process.env.BENCH_REPORTS || 40_000);
const TRACKS = Number(process.env.BENCH_TRACKS || 20_000);

function run(db, sql, params = []) {
  return new Promise((resolve, reject) => {
    db.run(sql, params, function callback(err) {
      if (err) reject(err);
      else resolve(this);
    });
  });
}

function all(db, sql, params = []) {
  return new Promise((resolve, reject) => {
    db.all(sql, params, (err, rows) => (err ? reject(err) : resolve(rows || [])));
  });
}

function openDatabase(file) {
  return new Promise((resolve, reject) => {
    const db = new sqlite3.Database(file, (err) =>
      err ? reject(err) : resolve(db),
    );
  });
}

function closeDatabase(db) {
  return new Promise((resolve) => db.close(() => resolve()));
}

async function withDatabase(fn) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "resonanse-bench-"));
  const file = path.join(dir, "bench.db");
  const db = await openDatabase(file);
  try {
    // Mirror the server's runtime profile: WAL, foreign keys on (that is what
    // makes an unindexed FK child column expensive) and synchronous=FULL, which
    // is what production runs.
    await run(db, "PRAGMA journal_mode = WAL");
    await run(db, "PRAGMA foreign_keys = ON");
    await run(db, "PRAGMA synchronous = FULL");
    return await fn(db);
  } finally {
    await closeDatabase(db);
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

async function createSchema(db) {
  await run(
    db,
    `CREATE TABLE users (
       user_id INTEGER PRIMARY KEY AUTOINCREMENT,
       username TEXT UNIQUE NOT NULL
     )`,
  );
  await run(
    db,
    `CREATE TABLE rooms (
       room_id TEXT PRIMARY KEY,
       owner_id INTEGER,
       is_active INTEGER NOT NULL DEFAULT 1,
       updated_at TEXT NOT NULL,
       FOREIGN KEY(owner_id) REFERENCES users(user_id) ON DELETE SET NULL
     )`,
  );
  await run(
    db,
    `CREATE TABLE chat_messages (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       room_id TEXT NOT NULL,
       user_id INTEGER,
       text TEXT NOT NULL,
       timestamp TEXT NOT NULL,
       FOREIGN KEY(room_id) REFERENCES rooms(room_id) ON DELETE CASCADE,
       FOREIGN KEY(user_id) REFERENCES users(user_id) ON DELETE SET NULL
     )`,
  );
  await run(
    db,
    "CREATE INDEX idx_chat_messages_room ON chat_messages(room_id, timestamp)",
  );
  await run(
    db,
    `CREATE TABLE abuse_reports (
       report_id INTEGER PRIMARY KEY AUTOINCREMENT,
       reporter_id INTEGER,
       reported_user_id INTEGER,
       room_id TEXT,
       message_id INTEGER,
       status TEXT NOT NULL DEFAULT 'open',
       created_at TEXT NOT NULL,
       FOREIGN KEY(reporter_id) REFERENCES users(user_id) ON DELETE SET NULL,
       FOREIGN KEY(reported_user_id) REFERENCES users(user_id) ON DELETE SET NULL,
       FOREIGN KEY(room_id) REFERENCES rooms(room_id) ON DELETE SET NULL,
       FOREIGN KEY(message_id) REFERENCES chat_messages(id) ON DELETE SET NULL
     )`,
  );
  await run(
    db,
    "CREATE INDEX idx_abuse_reports_status ON abuse_reports(status, created_at)",
  );
  await run(
    db,
    `CREATE TABLE catalog_tracks (
       catalog_id TEXT PRIMARY KEY,
       stored_filename TEXT,
       storage_state TEXT NOT NULL DEFAULT 'remote'
     )`,
  );
  await run(
    db,
    `CREATE TABLE user_catalog_tracks (
       user_id INTEGER NOT NULL,
       catalog_id TEXT NOT NULL,
       added_at TEXT NOT NULL,
       PRIMARY KEY(user_id, catalog_id),
       FOREIGN KEY(user_id) REFERENCES users(user_id) ON DELETE CASCADE,
       FOREIGN KEY(catalog_id) REFERENCES catalog_tracks(catalog_id) ON DELETE CASCADE
     )`,
  );
}

async function seed(db) {
  await run(db, "BEGIN");
  for (let i = 1; i <= 200; i += 1) {
    await run(db, "INSERT INTO users (username) VALUES (?)", [`user${i}`]);
  }
  for (let i = 1; i <= 50; i += 1) {
    await run(
      db,
      "INSERT INTO rooms (room_id, owner_id, is_active, updated_at) VALUES (?, ?, ?, ?)",
      [`room${i}`, (i % 200) + 1, i % 3 === 0 ? 0 : 1, new Date().toISOString()],
    );
  }
  for (let i = 0; i < MESSAGES; i += 1) {
    await run(
      db,
      "INSERT INTO chat_messages (room_id, user_id, text, timestamp) VALUES (?, ?, ?, ?)",
      [
        `room${(i % 50) + 1}`,
        (i % 200) + 1,
        `message ${i}`,
        new Date(Date.now() - (MESSAGES - i) * 1000).toISOString(),
      ],
    );
  }
  for (let i = 0; i < REPORTS; i += 1) {
    await run(
      db,
      `INSERT INTO abuse_reports
         (reporter_id, reported_user_id, room_id, message_id, status, created_at)
       VALUES (?, ?, ?, ?, 'open', ?)`,
      [
        (i % 200) + 1,
        ((i + 7) % 200) + 1,
        `room${(i % 50) + 1}`,
        // Most reports point at a message; a scan of this table is what the
        // FK check has to do without an index on message_id.
        i % 4 === 0 ? null : (i % MESSAGES) + 1,
        new Date(Date.now() - (REPORTS - i) * 1000).toISOString(),
      ],
    );
  }
  for (let i = 0; i < TRACKS; i += 1) {
    await run(
      db,
      "INSERT INTO catalog_tracks (catalog_id, stored_filename, storage_state) VALUES (?, ?, ?)",
      [
        `sc:${i}`,
        i % 3 === 0 ? null : `${String(i).padStart(64, "0")}.mp3`,
        i % 3 === 0 ? "remote" : "stored",
      ],
    );
  }
  // Half the catalog is referenced by a user; the prune sweep looks for the
  // other half.
  for (let i = 0; i < TRACKS; i += 2) {
    await run(
      db,
      "INSERT INTO user_catalog_tracks (user_id, catalog_id, added_at) VALUES (?, ?, ?)",
      [(i % 200) + 1, `sc:${i}`, new Date().toISOString()],
    );
  }
  await run(db, "COMMIT");
}

async function timed(label, fn) {
  const started = process.hrtime.bigint();
  const result = await fn();
  const elapsedMs = Number(process.hrtime.bigint() - started) / 1e6;
  return { label, elapsedMs, result };
}

function report(name, before, after) {
  const speedup = before.elapsedMs / after.elapsedMs;
  console.log(
    `${name.padEnd(46)} ${before.elapsedMs.toFixed(1).padStart(10)} ms  ->` +
      `${after.elapsedMs.toFixed(1).padStart(10)} ms   x${speedup.toFixed(1)}`,
  );
}

/** saveChatMessage: insert + trim to 100, with abuse_reports FK on message_id. */
async function benchChatWrite(db, { indexed }) {
  if (indexed) {
    await run(
      db,
      "CREATE INDEX IF NOT EXISTS idx_abuse_reports_message ON abuse_reports(message_id)",
    );
  }
  return timed("chat write", async () => {
    for (let i = 0; i < 20; i += 1) {
      await run(db, "BEGIN IMMEDIATE");
      await run(
        db,
        "INSERT INTO chat_messages (room_id, user_id, text, timestamp) VALUES (?, ?, ?, ?)",
        ["room1", 1, `bench ${i}`, new Date().toISOString()],
      );
      await run(
        db,
        `DELETE FROM chat_messages
         WHERE room_id = ?
           AND id NOT IN (
             SELECT id FROM chat_messages WHERE room_id = ?
             ORDER BY timestamp DESC, id DESC LIMIT 100
           )`,
        ["room1", "room1"],
      );
      await run(db, "COMMIT");
    }
  });
}

/** pruneUnreferencedCatalogTracks: NOT EXISTS over user_catalog_tracks. */
async function benchPrune(db, { indexed }) {
  if (indexed) {
    await run(
      db,
      "CREATE INDEX IF NOT EXISTS idx_user_catalog_track ON user_catalog_tracks(catalog_id)",
    );
  }
  return timed("catalog prune", () =>
    all(
      db,
      `SELECT ct.catalog_id FROM catalog_tracks ct
       WHERE NOT EXISTS (
         SELECT 1 FROM user_catalog_tracks uct WHERE uct.catalog_id = ct.catalog_id
       )`,
    ),
  );
}

/** Shared-file reference count before deleting a stored MP3. */
async function benchStoredFilenameCount(db, { indexed }) {
  if (indexed) {
    await run(
      db,
      `CREATE INDEX IF NOT EXISTS idx_catalog_tracks_file
         ON catalog_tracks(stored_filename) WHERE stored_filename IS NOT NULL`,
    );
  }
  return timed("stored_filename count x100", async () => {
    for (let i = 1; i <= 100; i += 1) {
      await all(
        db,
        "SELECT COUNT(*) AS total FROM catalog_tracks WHERE stored_filename = ?",
        [`${String(i).padStart(64, "0")}.mp3`],
      );
    }
  });
}

/** Account export: every message a user ever wrote. */
async function benchExport(db, { indexed }) {
  if (indexed) {
    await run(
      db,
      `CREATE INDEX IF NOT EXISTS idx_chat_messages_user
         ON chat_messages(user_id, timestamp, id)`,
    );
  }
  return timed("chat export by user x20", async () => {
    for (let i = 1; i <= 20; i += 1) {
      await all(
        db,
        `SELECT id, room_id, text, timestamp FROM chat_messages
         WHERE user_id = ? ORDER BY timestamp DESC, id DESC LIMIT 5001`,
        [i],
      );
    }
  });
}

const CASES = [
  ["saveChatMessage x20 (trim + abuse FK)", benchChatWrite],
  ["pruneUnreferencedCatalogTracks", benchPrune],
  ["COUNT by stored_filename x100", benchStoredFilenameCount],
  ["chat export by user_id x20", benchExport],
];

async function main() {
  console.log(
    `synthetic db: ${MESSAGES} messages, ${REPORTS} reports, ${TRACKS} tracks ` +
      "(sqlite3, WAL, synchronous=FULL, foreign_keys=ON)\n",
  );
  for (const [name, bench] of CASES) {
    // A fresh database per case: an index created for one case must not
    // accidentally speed up the "before" measurement of the next.
    const before = await withDatabase(async (db) => {
      await createSchema(db);
      await seed(db);
      return bench(db, { indexed: false });
    });
    const after = await withDatabase(async (db) => {
      await createSchema(db);
      await seed(db);
      return bench(db, { indexed: true });
    });
    report(name, before, after);
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
