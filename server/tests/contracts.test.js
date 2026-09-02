const fs = require("fs");
const path = require("path");

const projectRoot = path.resolve(__dirname, "..", "..");

function readJson(relativePath) {
  return JSON.parse(fs.readFileSync(path.join(projectRoot, relativePath), "utf8"));
}

function referencedTypes(schema, definitionName) {
  const root = schema.$defs[definitionName];
  const types = new Set();
  const visit = (node) => {
    if (!node || typeof node !== "object") return;
    if (typeof node.const === "string") types.add(node.const);
    if (Array.isArray(node.enum)) {
      for (const value of node.enum) if (typeof value === "string") types.add(value);
    }
    if (node.$ref) {
      const name = node.$ref.split("/").at(-1);
      visit(schema.$defs[name]);
    }
    for (const value of Object.values(node)) visit(value);
  };
  visit(root);
  return [...types].sort();
}

describe("published protocol contracts", () => {
  test("OpenAPI is versioned and inventories every HTTP route", () => {
    const contract = readJson("docs/api/openapi.json");
    expect(contract.openapi).toBe("3.1.0");
    expect(contract["x-resonanse-protocol-version"]).toBe(1);
    expect(Object.keys(contract.paths).sort()).toEqual([
      "/account",
      "/account/export",
      "/admin/metrics",
      "/admin/moderation/reports",
      "/admin/moderation/reports/{reportId}",
      "/admin/moderation/users/{userId}/suspension",
      "/auth/login",
      "/auth/logout",
      "/auth/password",
      "/auth/refresh",
      "/auth/signup",
      "/auth/ws-ticket",
      "/catalog/artwork",
      "/catalog/audio/{expires}/{signature}/{cacheKey}",
      "/catalog/library",
      "/catalog/media/{expires}/{signature}/{catalogId}/{filename}",
      "/catalog/resolve-url",
      "/catalog/import-url",
      "/catalog/search",
      "/catalog/tracks/{catalogId}",
      "/catalog/tracks/{catalogId}/ingest",
      "/catalog/tracks/{catalogId}/play",
      "/health/live",
      "/health/ready",
      "/governance",
      "/governance/privacy",
      "/governance/terms",
      "/media/{token}/{filename}",
      "/moderation/blocks",
      "/moderation/blocks/{userId}",
      "/moderation/reports",
      "/profile",
      "/rooms",
      "/status",
      "/upload",
    ].sort());
  });

  test("WebSocket schema inventories both implemented directions", () => {
    const contract = readJson("docs/api/websocket.schema.json");
    expect(contract.properties.protocolVersion.const).toBe(1);
    expect(referencedTypes(contract, "ClientMessage")).toEqual([
      "chat",
      "join",
      "pause",
      "ping",
      "play",
      "playlistEnded",
      "pong",
      "profileUpdate",
      "requestUploadToken",
      "seek",
      "sync",
      "track",
      "transferLeadership",
    ]);
    expect(referencedTypes(contract, "ServerMessage")).toEqual([
      "authRevoked",
      "chat",
      "chatHistory",
      "error",
      "joinAccepted",
      "joinRejected",
      "leaderChanged",
      "pause",
      "ping",
      "play",
      "pong",
      "profileUpdate",
      "roomClosed",
      "roomCredentials",
      "roomState",
      "seek",
      "shutdown",
      "sync",
      "track",
    ]);
  });
});
