const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const WebSocket = require('ws');

const uploadsDir = fs.mkdtempSync(path.join(os.tmpdir(), 'resonanse-upload-test-'));
process.env.HOST = '127.0.0.1';
process.env.HTTP_PORT = '0';
process.env.WS_PORT = '0';
process.env.SYNC_BROADCAST_INTERVAL_MS = '60000';
process.env.MAX_UPLOAD_FILE_BYTES = '1024';
process.env.MAX_UPLOAD_BODY_BYTES = '1536';
process.env.MAX_UPLOAD_STORAGE_BYTES = '1200';
process.env.RESONANSE_UPLOADS_DIR = uploadsDir;

const { startServer } = require('../index');

const protocolHeaders = {
  'x-resonanse-client': 'Resonanse',
  'x-resonanse-protocol': '1',
};
const rawRequests = new Set();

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
        const waiter = { predicate, resolve, timer: null };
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

async function createUploadRoom(baseUrl, label, marker) {
  const safeLabel = label.replace(/[^a-z0-9_]/gi, '_');
  const username = `${safeLabel}_${Date.now().toString(36)}_${marker}`.slice(0, 32);
  const signup = await jsonRequest(baseUrl, '/auth/signup', {
    method: 'POST',
    body: {
      username,
      nickname: label,
      password: `upload-test-${marker.repeat(12)}`,
      ownershipKey: marker.repeat(43),
      policyAccepted: true,
      acceptedPolicyVersion: '2026-08-03',
    },
  });
  expect(signup.response.status).toBe(201);

  const room = await jsonRequest(baseUrl, '/rooms', {
    method: 'POST',
    token: signup.data.token,
    body: { name: `${label} room`, isPrivate: false },
  });
  expect(room.response.status).toBe(201);

  const ticket = await jsonRequest(baseUrl, '/auth/ws-ticket', {
    method: 'POST', token: signup.data.token, body: {},
  });
  const wsUrl = new URL(baseUrl);
  wsUrl.protocol = 'ws:';
  wsUrl.searchParams.set('ticket', ticket.data.ticket);
  const ws = new WebSocket(wsUrl, { headers: protocolHeaders });
  await new Promise((resolve, reject) => {
    ws.once('open', resolve);
    ws.once('error', reject);
  });
  const messages = inbox(ws);
  ws.send(JSON.stringify({
    type: 'join', roomId: room.data.roomId, userId: signup.data.userId,
  }));
  await messages.next((message) => message.type === 'joinAccepted');
  const credentials = await messages.next((message) => message.type === 'roomCredentials');
  return {
    ws,
    messages,
    roomId: room.data.roomId,
    authToken: signup.data.token,
    uploadToken: credentials.uploadToken,
  };
}

function audioBytes(size = 700) {
  if (size < 44) return Buffer.alloc(size, 0);
  const bytes = Buffer.alloc(size, 128);
  bytes.write('RIFF', 0, 'ascii');
  bytes.writeUInt32LE(size - 8, 4);
  bytes.write('WAVE', 8, 'ascii');
  bytes.write('fmt ', 12, 'ascii');
  bytes.writeUInt32LE(16, 16);
  bytes.writeUInt16LE(1, 20);
  bytes.writeUInt16LE(1, 22);
  bytes.writeUInt32LE(8000, 24);
  bytes.writeUInt32LE(8000, 28);
  bytes.writeUInt16LE(1, 32);
  bytes.writeUInt16LE(8, 34);
  bytes.write('data', 36, 'ascii');
  bytes.writeUInt32LE(size - 44, 40);
  return bytes;
}

function magicOnlyWavBytes(size = 700) {
  const bytes = Buffer.alloc(size, 0);
  bytes.write('RIFF', 0, 'ascii');
  bytes.writeUInt32LE(size - 8, 4);
  bytes.write('WAVE', 8, 'ascii');
  return bytes;
}

async function deterministicAudioProbe(filename) {
  const bytes = await fs.promises.readFile(filename);
  const hasPcmChunks = bytes.length >= 44 &&
    bytes.subarray(12, 16).toString('ascii') === 'fmt ' &&
    bytes.subarray(36, 40).toString('ascii') === 'data';
  if (!hasPcmChunks) {
    const error = new Error('Файл не содержит поддерживаемую аудиодорожку');
    error.code = 'upload_audio_invalid';
    error.status = 400;
    throw error;
  }
  return { codec: 'pcm_u8', durationMs: Math.max(1, bytes.length - 44) / 8 };
}

function multipartBody(bytes, boundary, filename = 'track.wav') {
  return Buffer.concat([
    Buffer.from(
      `--${boundary}\r\n` +
      `Content-Disposition: form-data; name="file"; filename="${filename}"\r\n` +
      'Content-Type: audio/wav\r\n\r\n',
    ),
    bytes,
    Buffer.from(`\r\n--${boundary}--\r\n`),
  ]);
}

async function upload(baseUrl, uploadToken, bytes = audioBytes()) {
  const form = new FormData();
  form.append('file', new Blob([bytes], { type: 'audio/wav' }), 'track.wav');
  const response = await fetch(`${baseUrl}/upload`, {
    method: 'POST',
    headers: { ...protocolHeaders, 'x-upload-token': uploadToken },
    body: form,
  });
  return { response, data: await response.json().catch(() => null) };
}

function rawUpload(baseUrl, uploadToken, {
  body,
  boundary,
  contentLength = body?.length,
  contentType = boundary ? `multipart/form-data; boundary=${boundary}` : 'application/octet-stream',
  holdAfterBytes = null,
} = {}) {
  const target = new URL('/upload', baseUrl);
  const request = http.request({
    hostname: target.hostname,
    port: target.port,
    path: target.pathname,
    method: 'POST',
    headers: {
      ...protocolHeaders,
      Connection: 'close',
      'x-upload-token': uploadToken,
      'Content-Type': contentType,
      ...(contentLength == null ? {} : { 'Content-Length': contentLength }),
    },
  });
  rawRequests.add(request);
  const response = new Promise((resolve) => {
    request.once('response', (incoming) => {
      const chunks = [];
      incoming.on('data', (chunk) => chunks.push(chunk));
      incoming.on('end', () => {
        rawRequests.delete(request);
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve({
          status: incoming.statusCode,
          data: raw ? JSON.parse(raw) : null,
        });
      });
    });
    request.once('error', (error) => {
      rawRequests.delete(request);
      resolve({ aborted: true, error });
    });
  });

  if (holdAfterBytes == null && contentLength == null) {
    request.write(body);
    request.end();
  } else if (holdAfterBytes == null) request.end(body);
  else {
    request.flushHeaders();
    request.write(body.subarray(0, holdAfterBytes));
  }
  return {
    request,
    response,
    finish() {
      request.end(body.subarray(holdAfterBytes));
    },
    abort() {
      request.destroy();
    },
  };
}

async function waitUntil(predicate, timeoutMs = 2_000) {
  const deadline = Date.now() + timeoutMs;
  while (!(await predicate())) {
    if (Date.now() >= deadline) throw new Error('Timed out waiting for condition');
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
}

async function closeRoom(room) {
  room.ws.send(JSON.stringify({ type: 'playlistEnded' }));
  await room.messages.next((message) => message.type === 'roomClosed');
  await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);
}

describe('Room upload limits', () => {
  jest.setTimeout(30_000);
  let runtime;
  let baseUrl;
  const sockets = [];

  beforeAll(async () => {
    runtime = await startServer({
      installSignalHandlers: false,
      // Upload admission/concurrency is under test here; use a deterministic
      // decoder substitute so the suite is independent of host FFprobe.
      audioProbeFile: deterministicAudioProbe,
    });
    baseUrl = `http://127.0.0.1:${runtime.port}`;
  });

  afterAll(async () => {
    for (const request of rawRequests) request.destroy();
    for (const ws of sockets) ws.terminate();
    if (runtime) await runtime.close('TEST');
    fs.rmSync(uploadsDir, { recursive: true, force: true });
  });

  test('rejects missing length, oversized envelopes and extra multipart parts', async () => {
    const room = await createUploadRoom(baseUrl, 'envelope', 'q');
    sockets.push(room.ws);
    const boundary = 'resonanse-envelope-boundary';
    const body = multipartBody(audioBytes(8), boundary);

    const wrongType = rawUpload(baseUrl, room.uploadToken, { body });
    expect(await wrongType.response).toMatchObject({
      status: 415, data: { code: 'multipart_required' },
    });

    const missingLength = rawUpload(baseUrl, room.uploadToken, {
      body,
      boundary,
      contentLength: null,
    });
    expect(await missingLength.response).toMatchObject({
      status: 411, data: { code: 'content_length_required' },
    });

    const oversized = rawUpload(baseUrl, room.uploadToken, {
      body: Buffer.alloc(1537),
      boundary,
      contentLength: 1537,
    });
    expect(await oversized.response).toMatchObject({
      status: 413, data: { code: 'upload_body_too_large' },
    });

    const form = new FormData();
    form.append('note', 'unexpected');
    form.append('file', new Blob([audioBytes(8)], { type: 'audio/wav' }), 'track.wav');
    const extraPart = await fetch(`${baseUrl}/upload`, {
      method: 'POST',
      headers: { ...protocolHeaders, 'x-upload-token': room.uploadToken },
      body: form,
    });
    expect(extraPart.status).toBe(400);
    expect(await extraPart.json()).toMatchObject({ error: 'Некорректная multipart-загрузка' });

    const duplicateFiles = new FormData();
    duplicateFiles.append(
      'file', new Blob([audioBytes(8)], { type: 'audio/wav' }), 'first.wav',
    );
    duplicateFiles.append(
      'file', new Blob([audioBytes(8)], { type: 'audio/wav' }), 'second.wav',
    );
    const duplicateResponse = await fetch(`${baseUrl}/upload`, {
      method: 'POST',
      headers: { ...protocolHeaders, 'x-upload-token': room.uploadToken },
      body: duplicateFiles,
    });
    expect(duplicateResponse.status).toBe(400);

    const tooLarge = await upload(baseUrl, room.uploadToken, audioBytes(1025));
    expect(tooLarge.response.status).toBe(413);

    const afterRejection = await upload(baseUrl, room.uploadToken);
    expect(afterRejection.response.status).toBe(201);

    await closeRoom(room);
  });

  test('rejects a magic-only file without a decodable audio stream', async () => {
    const room = await createUploadRoom(baseUrl, 'probe-invalid', 'v');
    sockets.push(room.ws);

    const rejected = await upload(baseUrl, room.uploadToken, magicOnlyWavBytes());
    expect(rejected.response.status).toBe(400);
    expect(rejected.data).toMatchObject({ code: 'upload_audio_invalid' });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);

    const accepted = await upload(baseUrl, room.uploadToken);
    expect(accepted.response.status).toBe(201);
    await closeRoom(room);
  });

  test('locks a room until an aborted upload is fully cleaned up', async () => {
    const room = await createUploadRoom(baseUrl, 'room-lock', 'r');
    sockets.push(room.ws);
    const boundary = 'resonanse-room-lock-boundary';
    const body = multipartBody(audioBytes(), boundary);
    const held = rawUpload(baseUrl, room.uploadToken, {
      body,
      boundary,
      holdAfterBytes: body.indexOf(Buffer.from('RIFF')) + 32,
    });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 1);

    const concurrent = await upload(baseUrl, room.uploadToken, audioBytes(8));
    expect(concurrent.response.status).toBe(409);
    expect(concurrent.data).toMatchObject({ code: 'upload_in_progress' });

    held.abort();
    await held.response;
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);

    const afterAbort = await upload(baseUrl, room.uploadToken);
    expect(afterAbort.response.status).toBe(201);
    await closeRoom(room);
  });

  test('reserves global storage before concurrent uploads write to disk', async () => {
    const firstRoom = await createUploadRoom(baseUrl, 'quota-first', 's');
    const secondRoom = await createUploadRoom(baseUrl, 'quota-second', 't');
    sockets.push(firstRoom.ws, secondRoom.ws);
    const boundary = 'resonanse-global-quota-boundary';
    const body = multipartBody(audioBytes(), boundary);
    const held = rawUpload(baseUrl, firstRoom.uploadToken, {
      body,
      boundary,
      holdAfterBytes: body.indexOf(Buffer.from('RIFF')) + 32,
    });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 1);

    const rejected = await upload(baseUrl, secondRoom.uploadToken);
    expect(rejected.response.status).toBe(507);
    expect(rejected.data).toMatchObject({ code: 'upload_storage_full' });

    held.abort();
    await held.response;
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);

    const accepted = await upload(baseUrl, secondRoom.uploadToken);
    expect(accepted.response.status).toBe(201);
    await closeRoom(secondRoom);
    await closeRoom(firstRoom);
  });

  test('keeps counting other rooms\' files when a delete interleaves with an upload', async () => {
    // Storage quota is 1200 bytes. Two rooms hold 300 bytes each; a third
    // room's upload is in flight when the first room closes (its file is
    // deleted, which invalidates the cached disk total). Committing the
    // in-flight upload must not seed the cache with just its own size: the
    // second room's 300 bytes are still on disk.
    const firstRoom = await createUploadRoom(baseUrl, 'interleave-first', 'w');
    const secondRoom = await createUploadRoom(baseUrl, 'interleave-second', 'x');
    const thirdRoom = await createUploadRoom(baseUrl, 'interleave-third', 'y');
    sockets.push(firstRoom.ws, secondRoom.ws, thirdRoom.ws);

    expect((await upload(baseUrl, firstRoom.uploadToken, audioBytes(300))).response.status).toBe(201);
    expect((await upload(baseUrl, secondRoom.uploadToken, audioBytes(300))).response.status).toBe(201);

    const boundary = 'resonanse-interleave-boundary';
    const body = multipartBody(audioBytes(300), boundary);
    const held = rawUpload(baseUrl, thirdRoom.uploadToken, {
      body,
      boundary,
      holdAfterBytes: body.indexOf(Buffer.from('RIFF')) + 32,
    });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 3);

    firstRoom.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await firstRoom.messages.next((message) => message.type === 'roomClosed');
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 2);

    held.finish();
    expect(await held.response).toMatchObject({ status: 201 });
    // Let the completed upload release its reservation before measuring.
    await new Promise((resolve) => setTimeout(resolve, 150));

    // Disk now holds 600 bytes (second + third room). A 600-byte file with
    // its multipart envelope (~785 bytes) must be refused: 600 + 785 > 1200.
    // With the cache seeded to 300 the server would have accepted it.
    const overQuota = await upload(baseUrl, secondRoom.uploadToken, audioBytes(600));
    expect(overQuota.response.status).toBe(507);
    expect(overQuota.data).toMatchObject({ code: 'upload_storage_full' });

    secondRoom.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await secondRoom.messages.next((message) => message.type === 'roomClosed');
    thirdRoom.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await thirdRoom.messages.next((message) => message.type === 'roomClosed');
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);
  });

  test('does not count an in-flight upload twice when the disk is rescanned', async () => {
    // An upload in progress is already accounted for by its reservation
    // (full Content-Length). A disk rescan triggered by an unrelated delete
    // must not add the partially written file on top of that, otherwise
    // uploads that fit the quota are refused with a false 507.
    const holdingRoom = await createUploadRoom(baseUrl, 'inflight-hold', 'f');
    const deletingRoom = await createUploadRoom(baseUrl, 'inflight-delete', 'g');
    const checkingRoom = await createUploadRoom(baseUrl, 'inflight-check', 'h');
    sockets.push(holdingRoom.ws, deletingRoom.ws, checkingRoom.ws);

    const boundary = 'resonanse-inflight-boundary';
    const body = multipartBody(audioBytes(300), boundary);
    // Most of the 300-byte file is on disk while the request is still open.
    const held = rawUpload(baseUrl, holdingRoom.uploadToken, {
      body,
      boundary,
      holdAfterBytes: body.length - 20,
    });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 1);

    expect((await upload(baseUrl, deletingRoom.uploadToken, audioBytes(100))).response.status).toBe(201);
    deletingRoom.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await deletingRoom.messages.next((message) => message.type === 'roomClosed');
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 1);

    // Reserved: ~485 bytes for the held upload. Stored (committed): 0. A
    // 500-byte file with its envelope (~685 bytes) fits: 485 + 685 < 1200.
    // Counting the ~280 partially written bytes again would push it over.
    const fitting = await upload(baseUrl, checkingRoom.uploadToken, audioBytes(500));
    expect(fitting.response.status).toBe(201);

    held.finish();
    expect(await held.response).toMatchObject({ status: 201 });

    holdingRoom.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await holdingRoom.messages.next((message) => message.type === 'roomClosed');
    checkingRoom.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await checkingRoom.messages.next((message) => message.type === 'roomClosed');
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);
  });

  test('does not commit an upload after its room closes', async () => {
    const room = await createUploadRoom(baseUrl, 'closing-room', 'u');
    sockets.push(room.ws);
    const boundary = 'resonanse-closing-room-boundary';
    const body = multipartBody(audioBytes(), boundary);
    const held = rawUpload(baseUrl, room.uploadToken, {
      body,
      boundary,
      holdAfterBytes: body.indexOf(Buffer.from('RIFF')) + 32,
    });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 1);

    room.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await room.messages.next((message) => message.type === 'roomClosed');
    await waitUntil(async () => {
      const rooms = await jsonRequest(baseUrl, '/rooms', { token: room.authToken });
      return !rooms.data.rooms.some((item) => item.id === room.roomId);
    });
    held.finish();
    expect(await held.response).toMatchObject({
      status: 409, data: { code: 'room_closed' },
    });
    await waitUntil(() => fs.readdirSync(uploadsDir).length === 0);
  });
});
