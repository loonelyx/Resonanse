const WebSocket = require('ws');

process.env.HOST = '127.0.0.1';
process.env.HTTP_PORT = '0';
process.env.WS_PORT = '0';
process.env.SYNC_BROADCAST_INTERVAL_MS = '60000';
const { startServer } = require('../index');

const protocolHeaders = {
  'x-resonanse-client': 'Resonanse',
  'x-resonanse-protocol': '1',
};

async function jsonRequest(baseUrl, pathName, { method = 'GET', token, body } = {}) {
  const response = await fetch(`${baseUrl}${pathName}`, {
    method,
    headers: {
      ...protocolHeaders,
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = response.status === 204 ? null : await response.json().catch(() => null);
  return { response, data };
}

function inbox(ws) {
  const queued = [];
  const waiters = [];
  ws.on('message', (raw) => {
    const message = JSON.parse(raw.toString());
    const waiterIndex = waiters.findIndex((waiter) => waiter.predicate(message));
    if (waiterIndex >= 0) {
      const [waiter] = waiters.splice(waiterIndex, 1);
      clearTimeout(waiter.timer);
      waiter.resolve(message);
    } else {
      queued.push(message);
    }
  });
  return {
    next(predicate, timeoutMs = 5_000) {
      const queuedIndex = queued.findIndex(predicate);
      if (queuedIndex >= 0) return Promise.resolve(queued.splice(queuedIndex, 1)[0]);
      return new Promise((resolve, reject) => {
        const waiter = { predicate, resolve, reject, timer: null };
        waiter.timer = setTimeout(() => {
          const index = waiters.indexOf(waiter);
          if (index >= 0) waiters.splice(index, 1);
          reject(new Error('Timed out waiting for WebSocket message'));
        }, timeoutMs);
        waiters.push(waiter);
      });
    },
  };
}

async function upload(baseUrl, uploadToken, bytes, filename, mimeType) {
  const form = new FormData();
  form.append('file', new Blob([bytes], { type: mimeType }), filename);
  const response = await fetch(`${baseUrl}/upload`, {
    method: 'POST',
    headers: { ...protocolHeaders, 'x-upload-token': uploadToken },
    body: form,
  });
  return { response, data: await response.json().catch(() => null) };
}

async function register(baseUrl, userId, marker) {
  const { response, data } = await jsonRequest(baseUrl, '/auth/register', {
    method: 'POST',
    body: { userId, ownershipKey: marker.repeat(43) },
  });
  expect(response.status).toBe(200);
  const profile = await jsonRequest(baseUrl, '/profile', {
    method: 'PUT',
    token: data.token,
    body: { username: userId.replaceAll('-', '_'), nickname: userId },
  });
  expect(profile.response.status).toBe(200);
  return data.token;
}

async function connect(baseUrl, token) {
  const ticketResult = await jsonRequest(baseUrl, '/auth/ws-ticket', {
    method: 'POST', token, body: {},
  });
  expect(ticketResult.response.status).toBe(200);
  const url = new URL(baseUrl);
  url.protocol = 'ws:';
  url.searchParams.set('ticket', ticketResult.data.ticket);
  const ws = new WebSocket(url, { headers: protocolHeaders });
  await new Promise((resolve, reject) => {
    ws.once('open', resolve);
    ws.once('error', reject);
  });
  return { ws, messages: inbox(ws) };
}

describe('WebSocket room integration', () => {
  jest.setTimeout(30_000);
  let runtime;
  let baseUrl;
  const sockets = [];

  beforeAll(async () => {
    runtime = await startServer({ installSignalHandlers: false });
    baseUrl = `http://127.0.0.1:${runtime.port}`;
  });

  afterAll(async () => {
    for (const ws of sockets) ws.terminate();
    if (runtime) await runtime.close('TEST');
  });

  test('authenticates, joins, enforces leadership and transfers it', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const leaderId = `lead-${suffix}`;
    const memberId = `user-${suffix}`;
    const leaderToken = await register(baseUrl, leaderId, 'a');
    const memberToken = await register(baseUrl, memberId, 'b');

    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: leaderToken, body: { name: 'Integration room', isPrivate: false },
    });
    expect(roomResult.response.status).toBe(201);
    const roomId = roomResult.data.roomId;

    const leader = await connect(baseUrl, leaderToken);
    const member = await connect(baseUrl, memberToken);
    sockets.push(leader.ws, member.ws);
    leader.ws.send(JSON.stringify({ type: 'join', roomId, userId: leaderId }));
    expect((await leader.messages.next((m) => m.type === 'joinAccepted')).roomId).toBe(roomId);
    leader.ws.send(JSON.stringify({ type: 'chat', text: 'hello' }));
    expect((await leader.messages.next((m) => m.type === 'chat')).text).toBe('hello');

    member.ws.send(JSON.stringify({ type: 'join', roomId, userId: memberId }));
    await member.messages.next((m) => m.type === 'joinAccepted');
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect((await member.messages.next((m) => m.type === 'error')).message).toContain('лидер');

    leader.ws.close();
    const changed = await member.messages.next((m) => m.type === 'leaderChanged');
    expect(changed).toMatchObject({ oldLeaderId: leaderId, newLeaderId: memberId });
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect((await member.messages.next((m) => m.type === 'pause')).leaderId).toBe(memberId);
  });

  test('rejects an unauthenticated join', async () => {
    const url = new URL(baseUrl);
    url.protocol = 'ws:';
    const ws = new WebSocket(url, { headers: protocolHeaders });
    sockets.push(ws);
    await new Promise((resolve, reject) => {
      ws.once('open', resolve);
      ws.once('error', reject);
    });
    const messages = inbox(ws);
    ws.send(JSON.stringify({ type: 'join', roomId: 'room_missing', userId: 'fake-user' }));
    expect(await messages.next((m) => m.type === 'joinRejected')).toMatchObject({
      reason: 'auth_required',
    });
  });

  test('accepts real audio signatures, rejects disguised files and revokes media with the room', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const userId = `media-${suffix}`;
    const token = await register(baseUrl, userId, 'c');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token, body: { name: 'Media room', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const client = await connect(baseUrl, token);
    sockets.push(client.ws);
    client.ws.send(JSON.stringify({ type: 'join', roomId, userId }));
    await client.messages.next((m) => m.type === 'joinAccepted');
    const credentials = await client.messages.next((m) => m.type === 'roomCredentials');

    const fake = await upload(
      baseUrl, credentials.uploadToken, Buffer.from('not audio'), 'fake.mp3', 'audio/mpeg',
    );
    expect(fake.response.status).toBe(400);

    const mp3Header = Buffer.from([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00]);
    const accepted = await upload(
      baseUrl, credentials.uploadToken, mp3Header, 'track.mp3', 'audio/mpeg',
    );
    expect(accepted.response.status).toBe(201);
    expect((await fetch(accepted.data.url)).status).toBe(200);

    client.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await client.messages.next((m) => m.type === 'roomClosed');
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect((await fetch(accepted.data.url)).status).toBe(404);
  });
});
