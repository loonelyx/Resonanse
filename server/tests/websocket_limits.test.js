const WebSocket = require("ws");

process.env.HOST = "127.0.0.1";
process.env.HTTP_PORT = "0";
process.env.WS_PORT = "0";
process.env.SYNC_BROADCAST_INTERVAL_MS = "60000";
process.env.MAX_WS_CLIENTS_PER_USER = "2";

const { startServer, safeSend, wsLimits } = require("../index");

const protocolHeaders = {
  "x-resonanse-client": "Resonanse",
  "x-resonanse-protocol": "1",
};

async function jsonRequest(baseUrl, pathName, { method = "GET", token, body } = {}) {
  const response = await fetch(`${baseUrl}${pathName}`, {
    method,
    headers: {
      ...protocolHeaders,
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = response.status === 204 ? null : await response.json().catch(() => null);
  return { response, data };
}

async function signUpTestAccount(baseUrl, label, marker) {
  const { response, data } = await jsonRequest(baseUrl, "/auth/signup", {
    method: "POST",
    body: {
      username: label.replaceAll("-", "_").slice(0, 32),
      nickname: label.slice(0, 30),
      password: `test-password-${marker.repeat(8)}`,
      ownershipKey: marker.repeat(43),
      policyAccepted: true,
      acceptedPolicyVersion: "2026-08-03",
    },
  });
  expect(response.status).toBe(201);
  return { token: data.token, userId: data.userId };
}

async function issueTicket(baseUrl, token) {
  const ticket = await jsonRequest(baseUrl, "/auth/ws-ticket", {
    method: "POST",
    token,
    body: {},
  });
  expect(ticket.response.status).toBe(200);
  return ticket.data.ticket;
}

function openSocketWithTicket(baseUrl, ticket) {
  const url = new URL(baseUrl);
  url.protocol = "ws:";
  url.searchParams.set("ticket", ticket);
  const ws = new WebSocket(url, { headers: protocolHeaders });
  return new Promise((resolve) => {
    ws.once("open", () => resolve({ ws, status: 101 }));
    ws.once("unexpected-response", (_request, response) => {
      response.resume();
      resolve({ ws: null, status: response.statusCode });
    });
    ws.once("error", () => resolve({ ws: null, status: 0 }));
  });
}

async function openSocket(baseUrl, token) {
  return openSocketWithTicket(baseUrl, await issueTicket(baseUrl, token));
}

describe("WebSocket availability limits", () => {
  jest.setTimeout(30_000);
  let runtime;
  let baseUrl;
  const sockets = [];

  beforeAll(async () => {
    runtime = await startServer({
      installSignalHandlers: false,
      audioProbeFile: async () => ({ codec: "pcm_u8", durationMs: 82 }),
    });
    baseUrl = `http://127.0.0.1:${runtime.port}`;
  });

  afterAll(async () => {
    for (const ws of sockets) ws?.terminate();
    if (runtime) await runtime.close("TEST");
  });

  test("caps concurrent sockets per account instead of only globally", async () => {
    expect(wsLimits.maxClientsPerUser).toBe(2);
    const account = await signUpTestAccount(
      baseUrl,
      `sockcap${Date.now().toString(36)}`,
      "s",
    );

    const first = await openSocket(baseUrl, account.token);
    const second = await openSocket(baseUrl, account.token);
    sockets.push(first.ws, second.ws);
    expect(first.status).toBe(101);
    expect(second.status).toBe(101);

    const third = await openSocket(baseUrl, account.token);
    expect(third.status).toBe(429);

    first.ws.close();
    await new Promise((resolve) => setTimeout(resolve, 300));
    const replacement = await openSocket(baseUrl, account.token);
    sockets.push(replacement.ws);
    expect(replacement.status).toBe(101);
  });

  test("a per-account rejection does not consume the ticket", async () => {
    const account = await signUpTestAccount(
      baseUrl,
      `ticketkeep${Date.now().toString(36)}`,
      "t",
    );
    const first = await openSocket(baseUrl, account.token);
    const second = await openSocket(baseUrl, account.token);
    sockets.push(first.ws, second.ws);
    expect(first.status).toBe(101);
    expect(second.status).toBe(101);

    // Tickets are rate-limited and short-lived. Burning one on every attempt
    // that fails the per-account cap let a client with stale sockets run out
    // of tickets before it could reconnect at all.
    const ticket = await issueTicket(baseUrl, account.token);
    const rejected = await openSocketWithTicket(baseUrl, ticket);
    expect(rejected.status).toBe(429);

    first.ws.close();
    await new Promise((resolve) => setTimeout(resolve, 300));
    const retried = await openSocketWithTicket(baseUrl, ticket);
    sockets.push(retried.ws);
    expect(retried.status).toBe(101);

    // Once admitted, the ticket is spent: a replay is refused.
    const replayed = await openSocketWithTicket(baseUrl, ticket);
    expect(replayed.status).toBe(401);
  });

  test("terminates a socket whose send queue exceeds the backpressure budget", () => {
    const terminate = jest.fn();
    const send = jest.fn();
    const stalled = {
      readyState: WebSocket.OPEN,
      bufferedAmount: wsLimits.maxBufferedBytes + 1,
      send,
      terminate,
    };

    expect(safeSend(stalled, { type: "ping" })).toBe(false);
    expect(send).not.toHaveBeenCalled();
    expect(terminate).toHaveBeenCalledTimes(1);
  });

  test("still delivers while the queue is within budget", () => {
    const send = jest.fn();
    const terminate = jest.fn();
    const healthy = {
      readyState: WebSocket.OPEN,
      bufferedAmount: 1024,
      send,
      terminate,
    };

    expect(safeSend(healthy, { type: "ping" })).toBe(true);
    expect(send).toHaveBeenCalledWith(JSON.stringify({ type: "ping" }));
    expect(terminate).not.toHaveBeenCalled();
  });

  test("does not send on a closing socket", () => {
    const send = jest.fn();
    expect(safeSend(
      { readyState: WebSocket.CLOSING, bufferedAmount: 0, send, terminate: jest.fn() },
      { type: "ping" },
    )).toBe(false);
    expect(send).not.toHaveBeenCalled();
  });
});
