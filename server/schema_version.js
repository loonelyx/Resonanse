// Single source of truth for the SQLite schema version.
//
// `database.js` opens a SQLite connection at module load, so administrative
// tooling (scripts/sqlite-admin.js) must not require it just to learn the
// expected schema version. Keeping the constant in its own side-effect-free
// module guarantees server and CLI can never drift apart again.
const CURRENT_SCHEMA_VERSION = 7;

module.exports = { CURRENT_SCHEMA_VERSION };
