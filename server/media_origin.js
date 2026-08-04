const net = require("net");

function parsePublicOrigin(value, { production = process.env.NODE_ENV === "production" } = {}) {
  const raw = String(value || "").trim();
  if (!raw) return "";
  let parsed;
  try {
    parsed = new URL(raw);
  } catch (_error) {
    throw new Error("RESONANSE_PUBLIC_BASE_URL must be an absolute HTTP(S) origin");
  }
  if (!["http:", "https:"].includes(parsed.protocol) || parsed.username || parsed.password) {
    throw new Error("RESONANSE_PUBLIC_BASE_URL must be an HTTP(S) origin without credentials");
  }
  if (production && parsed.protocol !== "https:") {
    throw new Error("RESONANSE_PUBLIC_BASE_URL must use HTTPS in production");
  }
  if (parsed.pathname !== "/" || parsed.search || parsed.hash) {
    throw new Error("RESONANSE_PUBLIC_BASE_URL must not contain a path, query or fragment");
  }
  return parsed.origin;
}

function normalizeSocketAddress(value) {
  let address = String(value || "").trim();
  if (address.toLowerCase().startsWith("::ffff:")) address = address.slice(7);
  return net.isIP(address.split("%")[0]) ? address : "127.0.0.1";
}

function formatUrlHost(address) {
  if (net.isIP(address.split("%")[0]) === 6) {
    return `[${address.replace("%", "%25")}]`;
  }
  return address;
}

function requestMediaOrigin(req, { publicOrigin = "" } = {}) {
  if (publicOrigin) return publicOrigin;
  const protocol = req.socket?.encrypted ? "https:" : "http:";
  const address = normalizeSocketAddress(req.socket?.localAddress);
  const port = Number(req.socket?.localPort);
  const defaultPort = protocol === "https:" ? 443 : 80;
  const portSuffix = Number.isInteger(port) && port > 0 && port !== defaultPort
    ? `:${port}`
    : "";
  return `${protocol}//${formatUrlHost(address)}${portSuffix}`;
}

module.exports = {
  parsePublicOrigin,
  normalizeSocketAddress,
  requestMediaOrigin,
};
