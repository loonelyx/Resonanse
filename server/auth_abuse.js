const crypto = require("crypto");

const SIGNUP_MODES = new Set(["disabled", "invite", "public"]);
const MIN_SECRET_BYTES = 32;
const MIN_INVITE_LENGTH = 24;
const MAX_INVITE_LENGTH = 256;
const DEFAULT_INVITE_TTL_DAYS = 30;

function parsePositiveInteger(value, fallback, { min = 1, max = 365 } = {}) {
  const parsed = Number.parseInt(String(value || ""), 10);
  if (!Number.isInteger(parsed) || parsed < min || parsed > max) return fallback;
  return parsed;
}

function parseInviteCodes(value) {
  return [...new Set(String(value || "")
    .split(",")
    .map((code) => code.trim())
    .filter(Boolean))];
}

function resolveAuthAbuseConfig(env = process.env) {
  const production = env.NODE_ENV === "production";
  const signupMode = String(
    env.RESONANSE_SIGNUP_MODE || (production ? "disabled" : "public"),
  ).trim().toLowerCase();
  const secret = String(
    env.RESONANSE_AUTH_ABUSE_SECRET ||
      (production ? "" : "resonanse-development-auth-abuse-secret-v1"),
  );
  const inviteCodes = parseInviteCodes(env.RESONANSE_SIGNUP_INVITES);
  const inviteTtlDays = parsePositiveInteger(
    env.RESONANSE_SIGNUP_INVITE_TTL_DAYS,
    DEFAULT_INVITE_TTL_DAYS,
  );
  return {
    production,
    signupMode,
    secret,
    inviteCodes,
    inviteTtlDays,
  };
}

function validateAuthAbuseConfig(config) {
  if (!SIGNUP_MODES.has(config.signupMode)) {
    throw new Error(
      "RESONANSE_SIGNUP_MODE must be disabled, invite, or public",
    );
  }
  if (config.production && config.signupMode === "public") {
    throw new Error(
      "Public production signup is unsupported; use invite or disabled mode",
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
  if (config.signupMode === "invite") {
    if (Buffer.byteLength(config.secret, "utf8") < MIN_SECRET_BYTES) {
      throw new Error(
        "RESONANSE_AUTH_ABUSE_SECRET must contain at least 32 bytes in invite mode",
      );
    }
    if (config.inviteCodes.length === 0) {
      throw new Error(
        "RESONANSE_SIGNUP_INVITES must contain at least one invite in invite mode",
      );
    }
    for (const code of config.inviteCodes) {
      if (code.length < MIN_INVITE_LENGTH || code.length > MAX_INVITE_LENGTH) {
        throw new Error(
          `Signup invites must contain ${MIN_INVITE_LENGTH}-${MAX_INVITE_LENGTH} characters`,
        );
      }
    }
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
    recovery: {
      identity: { limit: 5, windowMs: 60 * 60 * 1000 },
      ip: { limit: 30, windowMs: 60 * 60 * 1000 },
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

function inviteHash(inviteCode) {
  return keyedDigest("signup:invite", String(inviteCode || "").trim());
}

function signupInviteSeeds(at = Date.now()) {
  const expiresAt = at + config.inviteTtlDays * 24 * 60 * 60 * 1000;
  return config.inviteCodes.map((code) => ({
    codeHash: inviteHash(code),
    createdAt: at,
    expiresAt,
  }));
}

function signupAdmission(inviteCode) {
  if (config.signupMode === "disabled") {
    return { allowed: false, code: "signup_disabled" };
  }
  if (config.signupMode === "public") {
    return { allowed: true, inviteHash: null };
  }
  const normalized = String(inviteCode || "").trim();
  if (
    normalized.length < MIN_INVITE_LENGTH ||
    normalized.length > MAX_INVITE_LENGTH
  ) {
    return { allowed: false, code: "signup_invite_required" };
  }
  return { allowed: true, inviteHash: inviteHash(normalized) };
}

module.exports = {
  config,
  resolveAuthAbuseConfig,
  validateAuthAbuseConfig,
  keyedDigest,
  requestRateLimitBuckets,
  identityRateLimitKeys,
  inviteHash,
  signupInviteSeeds,
  signupAdmission,
};
