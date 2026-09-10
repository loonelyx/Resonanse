const crypto = require("crypto");
const net = require("net");

function parseProxyHops(value, fallback) {
  const raw = value == null || String(value).trim() === "" ? String(fallback) : String(value);
  if (!/^\d+$/.test(raw.trim())) return NaN;
  const hops = Number(raw);
  return Number.isSafeInteger(hops) && hops >= 0 && hops <= 16 ? hops : NaN;
}

function resolveProxyConfig(env = process.env) {
  const production = env.NODE_ENV === "production";
  return {
    production,
    host: String(env.HOST || (production ? "127.0.0.1" : "0.0.0.0")).trim(),
    trustProxyHops: parseProxyHops(env.TRUST_PROXY_HOPS, production ? 1 : 0),
    edgeSecret: String(env.RESONANSE_EDGE_SECRET || "").trim(),
  };
}

function isPrivateOrLoopbackHost(host) {
  const normalized = String(host || "").trim().toLowerCase();
  if (normalized === "localhost") return true;
  const version = net.isIP(normalized);
  if (version === 4) {
    const parts = normalized.split(".").map(Number);
    return parts[0] === 127 || parts[0] === 10 ||
      (parts[0] === 172 && parts[1] >= 16 && parts[1] <= 31) ||
      (parts[0] === 192 && parts[1] === 168);
  }
  if (version === 6) {
    return normalized === "::1" || normalized.startsWith("fc") ||
      normalized.startsWith("fd") || normalized.startsWith("fe8") ||
      normalized.startsWith("fe9") || normalized.startsWith("fea") ||
      normalized.startsWith("feb");
  }
  return false;
}

function validateProductionProxyConfig(config) {
  if (!config.production) return;
  if (!isPrivateOrLoopbackHost(config.host)) {
    throw new Error("Production HOST must be a private or loopback IP address");
  }
  if (config.trustProxyHops !== 1) {
    throw new Error("Production supports exactly one trusted reverse proxy hop");
  }
  if (Buffer.byteLength(config.edgeSecret, "utf8") < 32) {
    throw new Error("RESONANSE_EDGE_SECRET must contain at least 32 random bytes");
  }
}

// The expected secret's digest is constant, so hashing it on every request was
// pure repeat work on the auth path. The cache is keyed by the secret itself and
// holds a single entry: the configured value never changes at runtime.
let cachedExpectedSecret = null;
let cachedExpectedDigest = null;

function expectedSecretDigest(expected) {
  const value = String(expected || "");
  if (cachedExpectedSecret !== value) {
    cachedExpectedSecret = value;
    cachedExpectedDigest = crypto.createHash("sha256").update(value).digest();
  }
  return cachedExpectedDigest;
}

function secretMatches(expected, supplied) {
  const suppliedDigest = crypto.createHash("sha256").update(String(supplied || "")).digest();
  return crypto.timingSafeEqual(expectedSecretDigest(expected), suppliedDigest);
}

function singleHeader(headers, name) {
  const value = headers?.[name];
  return Array.isArray(value) ? value.join(",") : String(value || "").trim();
}

function checkEdgeRequest(headers, config) {
  if (config.edgeSecret && !secretMatches(
    config.edgeSecret,
    singleHeader(headers, "x-resonanse-edge-secret"),
  )) {
    return { allowed: false, reason: "edge_secret" };
  }
  if (!config.production) return { allowed: true };

  // The supported proxy must overwrite, not append, client forwarding headers.
  // A comma proves that more than one value/hop reached this single-proxy origin.
  const forwardedFor = singleHeader(headers, "x-forwarded-for");
  if (!forwardedFor || forwardedFor.includes(",") || net.isIP(forwardedFor) === 0) {
    return { allowed: false, reason: "forwarded_for" };
  }
  if (singleHeader(headers, "x-forwarded-proto").toLowerCase() !== "https") {
    return { allowed: false, reason: "forwarded_proto" };
  }
  if (singleHeader(headers, "forwarded") || singleHeader(headers, "x-real-ip")) {
    return { allowed: false, reason: "ambiguous_forwarding" };
  }
  return { allowed: true, clientIp: forwardedFor };
}

module.exports = {
  resolveProxyConfig,
  isPrivateOrLoopbackHost,
  validateProductionProxyConfig,
  secretMatches,
  checkEdgeRequest,
};
