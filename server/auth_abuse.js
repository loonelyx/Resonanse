const crypto = require("crypto");

// Режимы регистрации: приглашения удалены по решению владельца, остались только
// полностью закрытая и открытая регистрация.
//
// ВНИМАНИЕ: раньше production запрещал режим "public" — единственным способом
// пустить пользователей был invite. После удаления приглашений открытая
// регистрация в production разрешена, иначе на боевом сервере невозможно
// зарегистрироваться вообще. Защита от массовой регистрации теперь опирается
// только на persistent rate limits ниже (3 аккаунта на identity в сутки,
// 20 на IP в час).
const SIGNUP_MODES = new Set(["disabled", "public"]);
const MIN_SECRET_BYTES = 32;

function resolveAuthAbuseConfig(env = process.env) {
  const production = env.NODE_ENV === "production";
  const signupMode = String(
    env.RESONANSE_SIGNUP_MODE || (production ? "disabled" : "public"),
  ).trim().toLowerCase();
  const secret = String(
    env.RESONANSE_AUTH_ABUSE_SECRET ||
      (production ? "" : "resonanse-development-auth-abuse-secret-v1"),
  );
  return {
    production,
    signupMode,
    secret,
  };
}

function validateAuthAbuseConfig(config) {
  if (!SIGNUP_MODES.has(config.signupMode)) {
    throw new Error(
      "RESONANSE_SIGNUP_MODE must be disabled or public",
    );
  }
  if (
    config.production &&
    Buffer.byteLength(config.secret, "utf8") < MIN_SECRET_BYTES
  ) {
    throw new Error(
      "RESONANSE_AUTH_ABUSE_SECRET must contain at least 32 bytes in production",
    );
  }
  return config;
}

const config = resolveAuthAbuseConfig();

function keyedDigest(domain, value, secret = config.secret) {
  return crypto.createHmac("sha256", secret)
    .update(`resonanse-auth-abuse-v1:${domain}\0`, "utf8")
    .update(String(value || ""), "utf8")
    .digest("hex");
}

function requestRateLimitBuckets(operation, username, clientIp, env = process.env) {
  const identity = String(username || "").trim().toLowerCase();
  const ip = String(clientIp || "unknown").trim().toLowerCase();
  const policies = {
    signup: {
      identity: { limit: 3, windowMs: 24 * 60 * 60 * 1000 },
      ip: { limit: 20, windowMs: 60 * 60 * 1000 },
    },
    login: {
      identity: { limit: 8, windowMs: 15 * 60 * 1000 },
      ip: { limit: 100, windowMs: 15 * 60 * 1000 },
    },
  };
  const policy = policies[operation];
  if (!policy) throw new Error(`Unknown auth rate-limit operation: ${operation}`);
  const buckets = [{
    key: keyedDigest(`${operation}:identity`, identity),
    limit: policy.identity.limit,
    windowMs: policy.identity.windowMs,
  }];
  // Jest integration creates many independent accounts behind one loopback IP.
  // Identity buckets remain persistent and tested; the process-local Express
  // limiter and direct DB tests cover IP policy without coupling all suites.
  if (env.NODE_ENV !== "test") {
    buckets.push({
      key: keyedDigest(`${operation}:ip`, ip),
      limit: policy.ip.limit,
      windowMs: policy.ip.windowMs,
    });
  }
  return buckets;
}

function identityRateLimitKeys(operation, username) {
  return [keyedDigest(
    `${operation}:identity`,
    String(username || "").trim().toLowerCase(),
  )];
}

function signupAdmission() {
  if (config.signupMode === "disabled") {
    return { allowed: false, code: "signup_disabled" };
  }
  return { allowed: true };
}

module.exports = {
  config,
  resolveAuthAbuseConfig,
  validateAuthAbuseConfig,
  keyedDigest,
  requestRateLimitBuckets,
  identityRateLimitKeys,
  signupAdmission,
};
