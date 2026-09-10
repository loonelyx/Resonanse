const crypto = require("crypto");
const { AsyncLocalStorage } = require("async_hooks");

const logContext = new AsyncLocalStorage();
const sensitiveDetailKey = /\b(user|owner|room|activeRoom|leader|catalog|file|track)=([^\s]+)/gi;
const bearerSecret = /\bBearer\s+[A-Za-z0-9._~+/-]+=*/gi;
const tokenQuery = /([?&](?:token|ticket|signature)=)[^&\s]+/gi;
// Media capabilities are path segments, not query parameters: /media/<token>/…,
// /catalog/media/<expires>/<signature>/… and the signed relay URLs
// /catalog/audio/<expires>/<signature>/…. Redacting only the query string left
// a replayable download credential in every access-log line.
const catalogMediaPath = /(\/catalog\/(?:media|audio)\/)[^/\s]+\/[^/\s]+/gi;
const roomMediaPath = /(\/media\/)(?!\[redacted\])[^/\s]+/gi;
const windowsPath = /\b[A-Za-z]:\\[^\s|]+/g;
const unixPrivatePath = /\/(?:home|Users|storage|data)\/[^\s|]+/g;

function redactLogDetails(details) {
  if (details == null || details === "") return "";
  return String(details)
    .replace(sensitiveDetailKey, "$1=[redacted]")
    .replace(bearerSecret, "Bearer [redacted]")
    .replace(tokenQuery, "$1[redacted]")
    .replace(catalogMediaPath, "$1[redacted]/[redacted]")
    .replace(roomMediaPath, "$1[redacted]")
    .replace(windowsPath, "[path]")
    .replace(unixPrivatePath, "[path]");
}

function logLevel(event) {
  const normalized = String(event).toUpperCase();
  if (normalized.startsWith("ERROR") || normalized.includes(" FAILED")) {
    return "error";
  }
  if (normalized.includes("REJECTED") || normalized.includes("DEFERRED")) {
    return "warn";
  }
  return "info";
}

function log(event, details = "") {
  const context = logContext.getStore() || {};
  const record = {
    timestamp: new Date().toISOString(),
    level: logLevel(event),
    event: String(event),
    ...(context.requestId ? { requestId: context.requestId } : {}),
    ...(context.connectionId ? { connectionId: context.connectionId } : {}),
    ...(details ? { details: redactLogDetails(details) } : {}),
  };
  // One JSON object per line keeps stdout compatible with journald, Docker and
  // common log shippers without coupling the process to a vendor SDK.
  console.log(JSON.stringify(record));
}

function withLogContext(context, callback) {
  return logContext.run({ ...context }, callback);
}

function requestContextMiddleware(req, res, next) {
  const requestId = crypto.randomUUID();
  req.resonanseRequestId = requestId;
  res.setHeader("X-Request-Id", requestId);
  const startedAt = process.hrtime.bigint();
  withLogContext({ requestId }, () => {
    if (
      process.env.NODE_ENV !== "test" ||
      process.env.RESONANSE_TEST_ACCESS_LOGS === "true"
    ) {
      res.once("finish", () => {
        const durationMs = Number(process.hrtime.bigint() - startedAt) / 1e6;
        log(
          "HTTP request",
          `method=${req.method} path=${req.path} status=${res.statusCode} durationMs=${durationMs.toFixed(1)}`,
        );
      });
    }
    next();
  });
}

module.exports = {
  log,
  redactLogDetails,
  requestContextMiddleware,
  withLogContext,
};
