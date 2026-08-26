#!/usr/bin/env node

// Live verification of the SoundCloud catalog chain against a running server:
// signup -> search -> remote playback -> ingest (ffmpeg transcode) -> stored
// library entry with a servable managed media URL. Intended for operators
// before releases and after dependency or tooling changes.
//
// Usage:
//   node scripts/catalog-live-smoke.js <baseUrl> [ingestTimeoutSeconds]
// Env:
//   RESONANSE_SMOKE_PASSWORD  password for the throwaway account
//                               (default: random, printed nowhere)
//
// Exit codes: 0 pass, 1 failure, 2 catalog unavailable on the target server.

const crypto = require("crypto");

const CLIENT_HEADERS = {
  "x-resonanse-client": "Resonanse",
  "x-resonanse-protocol": "1",
};

function fail(message) {
  throw new Error(message);
}

async function request(path, { method = "GET", headers = {}, body } = {}) {
  const response = await fetch(path, {
    method,
    headers: {
      ...CLIENT_HEADERS,
      ...(body === undefined ? {} : { "content-type": "application/json" }),
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch (_err) {
    // Non-JSON bodies are valid responses; callers decide.
  }
  return { status: response.status, json, text, headers: response.headers };
}

function requireOk(step, response, expectedStatuses) {
  const allowed = Array.isArray(expectedStatuses)
    ? expectedStatuses
    : [expectedStatuses];
  if (!allowed.includes(response.status)) {
    fail(
      `${step} failed: status=${response.status} ` +
        `body=${(response.text || "").slice(0, 300)}`,
    );
  }
  return response.json;
}

async function fetchRangeBytes(url, maxBytes) {
  const response = await fetch(url, {
    headers: { Range: `bytes=0-${maxBytes - 1}` },
  });
  if (![200, 206].includes(response.status)) {
    fail(`media fetch failed: status=${response.status}`);
  }
  const contentType = String(response.headers.get("content-type") || "");
  if (!contentType.startsWith("audio/")) {
    fail(`media fetch returned non-audio content type: ${contentType}`);
  }
  return contentType;
}

async function main() {
  const baseUrl = String(process.argv[2] || "").replace(/\/+$/, "");
  const ingestTimeoutMs =
    Number(process.argv[3] || 300) > 0 ? Number(process.argv[3]) * 1000 : 300_000;
  if (!baseUrl) {
    process.stderr.write(
      "Usage: node scripts/catalog-live-smoke.js <baseUrl> [ingestTimeoutSeconds]\n",
    );
    process.exitCode = 1;
    return;
  }
  const parsed = new URL(baseUrl);
  const allowHttp =
    parsed.hostname === "127.0.0.1" || parsed.hostname === "localhost";
  if ((!allowHttp && parsed.protocol !== "https:") ||
      parsed.username || parsed.password) {
    fail("Pass a credential-free base URL (HTTPS, or loopback HTTP)");
  }

  const health = requireOk(
    "/health/ready",
    await request(`${baseUrl}/health/ready`),
    [200],
  );
  if (health.ready !== true) fail("/health/ready reports not ready");

  // A fresh account per run keeps the smoke idempotent on shared servers.
  const username = `catlivesmoke${crypto.randomBytes(4).toString("hex")}`;
  const password =
    process.env.RESONANSE_SMOKE_PASSWORD ||
    `Sm!${crypto.randomBytes(18).toString("base64url")}9z`;
  const signup = requireOk(
    "/auth/signup",
    await request(`${baseUrl}/auth/signup`, {
      method: "POST",
      body: {
        username,
        nickname: "Catalog Live Smoke",
        password,
        ownershipKey: crypto.randomBytes(32).toString("hex"),
        policyAccepted: true,
        acceptedPolicyVersion: "2026-08-03",
      },
    }),
    [201],
  );
  const authHeaders = { Authorization: `Bearer ${signup.token}` };

  try {
    const searchResponse = await request(
      `${baseUrl}/catalog/search?q=lofi%20beats&limit=5`,
      { headers: authHeaders },
    );
    if (searchResponse.status === 503) {
      process.stdout.write(
        "Catalog is disabled or unconfigured on this server; skipping\n",
      );
      process.exitCode = 2;
      return;
    }
    const tracks = requireOk("/catalog/search", searchResponse, [200]).tracks;
    const candidate = (tracks || []).find((track) => track.sourceUrl);
    if (!candidate) fail("/catalog/search returned no playable candidates");
    process.stdout.write(
      `search ok: ${tracks.length} results, testing "${candidate.title}"\n`,
    );

    const play = requireOk(
      "/catalog/tracks/:id/play",
      await request(`${baseUrl}/catalog/tracks/${candidate.id}/play`, {
        method: "POST",
        headers: authHeaders,
        body: { sourceUrl: candidate.sourceUrl },
      }),
      [200],
    );
    if (play.playback?.mode !== "remote" && play.playback?.mode !== "managed") {
      fail(`unexpected playback mode: ${play.playback?.mode}`);
    }
    const streamType = await fetchRangeBytes(play.playback.url, 2048);
    process.stdout.write(
      `remote playback ok: mode=${play.playback.mode} type=${streamType}\n`,
    );

    requireOk(
      "/catalog/tracks/:id/ingest",
      await request(`${baseUrl}/catalog/tracks/${candidate.id}/ingest`, {
        method: "POST",
        headers: authHeaders,
        body: { sourceUrl: candidate.sourceUrl },
      }),
      [200, 202],
    );

    const deadline = Date.now() + ingestTimeoutMs;
    let track = null;
    for (;;) {
      track = requireOk(
        "/catalog/tracks/:id",
        await request(`${baseUrl}/catalog/tracks/${candidate.id}`, {
          headers: authHeaders,
        }),
        [200],
      ).track;
      if (track.stored || Date.now() > deadline) break;
      await new Promise((resolve) => setTimeout(resolve, 5000));
    }
    if (!track.stored) {
      fail(
        `ingest did not reach stored state in time: state=${track.storageState} ` +
          `error=${track.ingestion?.errorCode || "none"}`,
      );
    }
    process.stdout.write(
      `ingest ok: format=${track.format} bitrate=${track.bitrate}\n`,
    );

    const library = requireOk(
      "/catalog/library",
      await request(`${baseUrl}/catalog/library`, { headers: authHeaders }),
      [200],
    );
    if (!library.tracks.some((entry) => entry.id === candidate.id && entry.stored)) {
      fail("stored track missing from /catalog/library");
    }
    const managedType = await fetchRangeBytes(track.playbackUrl, 4096);
    process.stdout.write(`library + managed media ok: type=${managedType}\n`);
    process.stdout.write("Catalog live smoke passed\n");
  } finally {
    // Best effort: leave no smoke artifacts behind on shared deployments.
    await request(`${baseUrl}/account`, {
      method: "DELETE",
      headers: authHeaders,
    }).catch(() => {});
  }
}

main().catch((error) => {
  process.stderr.write(`${error.message}\n`);
  process.exitCode = 1;
});
