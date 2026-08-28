const WebSocket = require('ws');
const db = require('../database');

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

function wavBytes(size = 700) {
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

async function signUpTestAccount(baseUrl, label, marker) {
  const username = label.replaceAll('-', '_').slice(0, 32);
  const { response, data } = await jsonRequest(baseUrl, '/auth/signup', {
    method: 'POST',
    body: {
      username,
      nickname: label.slice(0, 30),
      password: `test-password-${marker.repeat(8)}`,
      ownershipKey: marker.repeat(43),
      policyAccepted: true,
      acceptedPolicyVersion: '2026-08-03',
    },
  });
  expect(response.status).toBe(201);
  return { token: data.token, userId: data.userId };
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
    runtime = await startServer({
      installSignalHandlers: false,
      // Production still fails closed when the reviewed system FFprobe is
      // unavailable. This integration suite supplies a deterministic probe so
      // room/WS/media lifecycle behavior does not depend on host tooling.
      audioProbeFile: async () => ({ codec: 'pcm_u8', durationMs: 82 }),
    });
    baseUrl = `http://127.0.0.1:${runtime.port}`;
  });

  afterAll(async () => {
    for (const ws of sockets) ws.terminate();
    if (runtime) await runtime.close('TEST');
  });

  test('authenticates, joins, enforces leadership and transfers it', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const leaderAccount = await signUpTestAccount(baseUrl, `lead-${suffix}`, 'a');
    const memberAccount = await signUpTestAccount(baseUrl, `user-${suffix}`, 'b');
    const { userId: leaderId, token: leaderToken } = leaderAccount;
    const { userId: memberId, token: memberToken } = memberAccount;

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
    const roomState = await member.messages.next((m) => m.type === 'roomState');
    expect(roomState).toMatchObject({
      ownerId: leaderId,
      ownerNickname: `lead-${suffix}`,
      usersWithProfiles: expect.arrayContaining([
        expect.objectContaining({ userId: leaderId, nickname: `lead-${suffix}` }),
        expect.objectContaining({ userId: memberId, nickname: `user-${suffix}` }),
      ]),
    });
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect((await member.messages.next((m) => m.type === 'error')).message).toContain('лидер');

    leader.ws.close();
    const changed = await member.messages.next((m) => m.type === 'leaderChanged');
    expect(changed).toMatchObject({ oldLeaderId: leaderId, newLeaderId: memberId });
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect((await member.messages.next((m) => m.type === 'pause')).leaderId).toBe(memberId);
  });

  test('keeps the owner as initial leader when a guest joins first', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `first-owner-${suffix}`, 'h');
    const guestAccount = await signUpTestAccount(baseUrl, `first-guest-${suffix}`, 'i');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST',
      token: ownerAccount.token,
      body: { name: 'Owner first leadership', isPrivate: false },
    });
    expect(roomResult.response.status).toBe(201);
    const roomId = roomResult.data.roomId;

    const guest = await connect(baseUrl, guestAccount.token);
    const owner = await connect(baseUrl, ownerAccount.token);
    sockets.push(guest.ws, owner.ws);

    guest.ws.send(JSON.stringify({
      type: 'join', roomId, userId: guestAccount.userId,
    }));
    await guest.messages.next((message) => message.type === 'joinAccepted');
    expect(await guest.messages.next((message) => message.type === 'roomState')).toMatchObject({
      ownerId: ownerAccount.userId,
      leaderId: ownerAccount.userId,
    });
    guest.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await guest.messages.next((message) => message.type === 'error')).toMatchObject({
      message: expect.stringContaining('лидер'),
    });

    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    owner.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await owner.messages.next((message) => message.type === 'pause')).toMatchObject({
      leaderId: ownerAccount.userId,
    });
  });

  test('filters blocked authors from live chat and restores them after unblock', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const authorAccount = await signUpTestAccount(baseUrl, `chat-author-${suffix}`, 'o');
    const viewerAccount = await signUpTestAccount(baseUrl, `chat-viewer-${suffix}`, 'p');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST',
      token: authorAccount.token,
      body: { name: 'Blocked chat', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const author = await connect(baseUrl, authorAccount.token);
    const viewer = await connect(baseUrl, viewerAccount.token);
    sockets.push(author.ws, viewer.ws);
    author.ws.send(JSON.stringify({
      type: 'join', roomId, userId: authorAccount.userId,
    }));
    await author.messages.next((message) => message.type === 'joinAccepted');
    viewer.ws.send(JSON.stringify({
      type: 'join', roomId, userId: viewerAccount.userId,
    }));
    await viewer.messages.next((message) => message.type === 'joinAccepted');

    const blocked = await jsonRequest(
      baseUrl,
      `/moderation/blocks/${encodeURIComponent(authorAccount.userId)}`,
      { method: 'PUT', token: viewerAccount.token, body: {} },
    );
    expect(blocked.response.status).toBe(204);
    author.ws.send(JSON.stringify({ type: 'chat', text: 'must stay hidden' }));
    await author.messages.next((message) =>
      message.type === 'chat' && message.text === 'must stay hidden');
    await expect(viewer.messages.next((message) =>
      message.type === 'chat' && message.text === 'must stay hidden', 250))
      .rejects.toThrow('Timed out');

    const unblocked = await jsonRequest(
      baseUrl,
      `/moderation/blocks/${encodeURIComponent(authorAccount.userId)}`,
      { method: 'DELETE', token: viewerAccount.token },
    );
    expect(unblocked.response.status).toBe(204);
    author.ws.send(JSON.stringify({ type: 'chat', text: 'visible again' }));
    expect(await viewer.messages.next((message) =>
      message.type === 'chat' && message.text === 'visible again')).toMatchObject({
      userId: authorAccount.userId,
      messageId: expect.any(Number),
    });
  });

  test('lets the leader transfer control explicitly to a current participant', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `xfer-owner-${suffix}`, 'j');
    const memberAccount = await signUpTestAccount(baseUrl, `xfer-member-${suffix}`, 'k');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: ownerAccount.token,
      body: { name: 'Explicit leadership transfer', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const owner = await connect(baseUrl, ownerAccount.token);
    const member = await connect(baseUrl, memberAccount.token);
    sockets.push(owner.ws, member.ws);

    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    member.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberAccount.userId,
    }));
    await member.messages.next((message) => message.type === 'joinAccepted');

    owner.ws.send(JSON.stringify({
      type: 'transferLeadership', targetUserId: memberAccount.userId,
    }));
    expect(await owner.messages.next((message) => message.type === 'leaderChanged')).toMatchObject({
      oldLeaderId: ownerAccount.userId,
      newLeaderId: memberAccount.userId,
      reason: 'transferred',
      transferredBy: ownerAccount.userId,
    });

    owner.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await owner.messages.next((message) => message.type === 'error')).toMatchObject({
      code: 'leader_required',
    });
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await member.messages.next((message) => message.type === 'pause')).toMatchObject({
      leaderId: memberAccount.userId,
    });

    owner.ws.close();
    await new Promise((resolve) => owner.ws.once('close', resolve));
    await member.messages.next((message) => message.type === 'roomState'
      && !message.users.includes(ownerAccount.userId));

    const returningOwner = await connect(baseUrl, ownerAccount.token);
    sockets.push(returningOwner.ws);
    returningOwner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await returningOwner.messages.next((message) => message.type === 'joinAccepted');
    returningOwner.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await returningOwner.messages.next((message) =>
      message.type === 'error')).toMatchObject({ code: 'leader_required' });
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await member.messages.next((message) => message.type === 'pause')).toMatchObject({
      leaderId: memberAccount.userId,
    });
  });

  test('promotes the longest-present participant when the owner leaves', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `order-owner-${suffix}`, 'l');
    const oldestAccount = await signUpTestAccount(baseUrl, `order-oldest-${suffix}`, 'm');
    const newerAccount = await signUpTestAccount(baseUrl, `order-newer-${suffix}`, 'n');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: ownerAccount.token,
      body: { name: 'Ordered leadership transfer', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const owner = await connect(baseUrl, ownerAccount.token);
    const oldest = await connect(baseUrl, oldestAccount.token);
    const newer = await connect(baseUrl, newerAccount.token);
    sockets.push(owner.ws, oldest.ws, newer.ws);

    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    oldest.ws.send(JSON.stringify({
      type: 'join', roomId, userId: oldestAccount.userId,
    }));
    await oldest.messages.next((message) => message.type === 'joinAccepted');
    await new Promise((resolve) => setTimeout(resolve, 5));
    newer.ws.send(JSON.stringify({
      type: 'join', roomId, userId: newerAccount.userId,
    }));
    await newer.messages.next((message) => message.type === 'joinAccepted');

    owner.ws.close();
    expect(await oldest.messages.next((message) => message.type === 'leaderChanged')).toMatchObject({
      oldLeaderId: ownerAccount.userId,
      newLeaderId: oldestAccount.userId,
    });
    oldest.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await oldest.messages.next((message) => message.type === 'pause')).toMatchObject({
      leaderId: oldestAccount.userId,
    });
  });

  test('atomically admits one account to only one of two rooms', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const firstOwner = await signUpTestAccount(baseUrl, `race-owner-a-${suffix}`, 'h');
    const secondOwner = await signUpTestAccount(baseUrl, `race-owner-b-${suffix}`, 'i');
    const member = await signUpTestAccount(baseUrl, `race-member-${suffix}`, 'j');
    const firstRoom = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: firstOwner.token, body: { name: 'Race A', isPrivate: false },
    });
    const secondRoom = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: secondOwner.token, body: { name: 'Race B', isPrivate: false },
    });
    expect(firstRoom.response.status).toBe(201);
    expect(secondRoom.response.status).toBe(201);

    const firstSocket = await connect(baseUrl, member.token);
    const secondSocket = await connect(baseUrl, member.token);
    sockets.push(firstSocket.ws, secondSocket.ws);
    firstSocket.ws.send(JSON.stringify({
      type: 'join', roomId: firstRoom.data.roomId, userId: member.userId,
    }));
    secondSocket.ws.send(JSON.stringify({
      type: 'join', roomId: secondRoom.data.roomId, userId: member.userId,
    }));

    const outcomes = await Promise.all([
      firstSocket.messages.next((message) =>
        message.type === 'joinAccepted' || message.type === 'joinRejected'),
      secondSocket.messages.next((message) =>
        message.type === 'joinAccepted' || message.type === 'joinRejected'),
    ]);
    expect(outcomes.map((message) => message.type).sort()).toEqual([
      'joinAccepted',
      'joinRejected',
    ]);
    const accepted = outcomes.find((message) => message.type === 'joinAccepted');
    const rejected = outcomes.find((message) => message.type === 'joinRejected');
    expect(rejected).toMatchObject({
      reason: 'already_in_room',
      activeRoomId: accepted.roomId,
    });
  });

  test('rejects a missing ticket during the HTTP upgrade', async () => {
    const url = new URL(baseUrl);
    url.protocol = 'ws:';
    const ws = new WebSocket(url, { headers: protocolHeaders });
    ws.on('error', () => {});
    const statusCode = await new Promise((resolve, reject) => {
      ws.once('open', () => reject(new Error('Unauthenticated socket was opened')));
      ws.once('unexpected-response', (_request, response) => {
        response.resume();
        resolve(response.statusCode);
      });
    });
    expect(statusCode).toBe(401);
  });

  test('closes an authenticated socket after repeated malformed messages', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const account = await signUpTestAccount(baseUrl, `invalid-${suffix}`, 'k');
    const client = await connect(baseUrl, account.token);
    sockets.push(client.ws);

    const closed = new Promise((resolve) => client.ws.once('close', (code) => resolve(code)));
    client.ws.send('{');
    client.ws.send('{');
    client.ws.send('{');

    await expect(closed).resolves.toBe(1008);
  });

  test('lists private rooms without exposing their media URL and enforces the password', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `pown-${suffix}`, 'd');
    const memberAccount = await signUpTestAccount(baseUrl, `pmem-${suffix}`, 'e');
    const { userId: ownerId, token: ownerToken } = ownerAccount;
    const { userId: memberId, token: memberToken } = memberAccount;
    const password = 'private-room-password';

    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST',
      token: ownerToken,
      body: { name: 'Private room', isPrivate: true, password },
    });
    expect(roomResult.response.status).toBe(201);
    const roomId = roomResult.data.roomId;

    const owner = await connect(baseUrl, ownerToken);
    sockets.push(owner.ws);
    owner.ws.send(JSON.stringify({ type: 'join', roomId, userId: ownerId, password }));
    await owner.messages.next((m) => m.type === 'joinAccepted');
    const credentials = await owner.messages.next((m) => m.type === 'roomCredentials');

    const validAudio = wavBytes();
    const accepted = await upload(
      baseUrl, credentials.uploadToken, validAudio, 'private.wav', 'audio/wav',
    );
    expect(accepted.response.status).toBe(201);
    owner.ws.send(JSON.stringify({
      type: 'play',
      trackUrl: accepted.data.url,
      trackTitle: 'Private song',
      trackArtist: 'Private artist',
    }));
    const firstPlay = await owner.messages.next((m) => m.type === 'play');
    await new Promise((resolve) => setTimeout(resolve, 25));
    owner.ws.send(JSON.stringify({ type: 'play', trackUrl: accepted.data.url }));
    const repeatedPlay = await owner.messages.next((m) => m.type === 'play'
      && m.playbackVersion > firstPlay.playbackVersion);
    expect(repeatedPlay.position).toBeGreaterThan(firstPlay.position);

    const roomsResult = await jsonRequest(baseUrl, '/rooms', { token: memberToken });
    expect(roomsResult.response.status).toBe(200);
    const listedRoom = roomsResult.data.rooms.find((room) => room.id === roomId);
    expect(listedRoom).toMatchObject({
      isPrivate: true,
      hasCurrentTrack: true,
      trackTitle: 'Private song',
      artist: 'Private artist',
      nowPlaying: 'Private artist - Private song',
    });
    expect(listedRoom).not.toHaveProperty('currentTrack');
    expect(JSON.stringify(listedRoom)).not.toContain(accepted.data.url);

    const wrongPasswordClient = await connect(baseUrl, memberToken);
    sockets.push(wrongPasswordClient.ws);
    wrongPasswordClient.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberId, password: 'wrong-password',
    }));
    expect(await wrongPasswordClient.messages.next((m) => m.type === 'joinRejected')).toMatchObject({
      reason: 'invalid_password',
    });

    const member = await connect(baseUrl, memberToken);
    sockets.push(member.ws);
    member.ws.send(JSON.stringify({ type: 'join', roomId, userId: memberId, password }));
    await member.messages.next((m) => m.type === 'joinAccepted');
    expect(await member.messages.next((m) => m.type === 'sync')).toMatchObject({
      state: { trackTitle: 'Private song', trackArtist: 'Private artist' },
    });

    owner.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await owner.messages.next((m) => m.type === 'roomClosed');
  });

  test('keeps membership and leadership while another socket for the user remains', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const leaderAccount = await signUpTestAccount(baseUrl, `multi-lead-${suffix}`, 'f');
    const memberAccount = await signUpTestAccount(baseUrl, `multi-user-${suffix}`, 'g');
    const { userId: leaderId, token: leaderToken } = leaderAccount;
    const { userId: memberId, token: memberToken } = memberAccount;
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: leaderToken, body: { name: 'Reconnect room', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;

    const firstLeaderSocket = await connect(baseUrl, leaderToken);
    const member = await connect(baseUrl, memberToken);
    const replacementLeaderSocket = await connect(baseUrl, leaderToken);
    sockets.push(firstLeaderSocket.ws, member.ws, replacementLeaderSocket.ws);

    firstLeaderSocket.ws.send(JSON.stringify({ type: 'join', roomId, userId: leaderId }));
    await firstLeaderSocket.messages.next((m) => m.type === 'joinAccepted');
    member.ws.send(JSON.stringify({ type: 'join', roomId, userId: memberId }));
    await member.messages.next((m) => m.type === 'joinAccepted');
    replacementLeaderSocket.ws.send(JSON.stringify({ type: 'join', roomId, userId: leaderId }));
    await replacementLeaderSocket.messages.next((m) => m.type === 'joinAccepted');

    firstLeaderSocket.ws.close();
    await new Promise((resolve) => firstLeaderSocket.ws.once('close', resolve));
    await expect(member.messages.next((m) => m.type === 'leaderChanged', 250)).rejects.toThrow(
      'Timed out',
    );

    replacementLeaderSocket.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await replacementLeaderSocket.messages.next((m) => m.type === 'pause')).toMatchObject({
      leaderId,
    });
    const roomsResult = await jsonRequest(baseUrl, '/rooms', { token: memberToken });
    expect(roomsResult.data.rooms.find((room) => room.id === roomId)).toMatchObject({
      participantsCount: 2,
    });

    replacementLeaderSocket.ws.close();
    expect(await member.messages.next((m) => m.type === 'leaderChanged')).toMatchObject({
      oldLeaderId: leaderId,
      newLeaderId: memberId,
    });
  });

  test('serializes commands from two sockets of the same leader per room', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const account = await signUpTestAccount(baseUrl, `ordered-${suffix}`, 'o');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: account.token, body: { name: 'Ordered commands', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const first = await connect(baseUrl, account.token);
    const second = await connect(baseUrl, account.token);
    sockets.push(first.ws, second.ws);

    first.ws.send(JSON.stringify({
      type: 'join', roomId, userId: account.userId,
    }));
    await first.messages.next((message) => message.type === 'joinAccepted');
    const credentials = await first.messages.next((message) => message.type === 'roomCredentials');
    second.ws.send(JSON.stringify({
      type: 'join', roomId, userId: account.userId,
    }));
    await second.messages.next((message) => message.type === 'joinAccepted');

    const validAudio = wavBytes();
    const uploaded = await upload(
      baseUrl, credentials.uploadToken, validAudio, 'ordered.wav', 'audio/wav',
    );
    expect(uploaded.response.status).toBe(201);

    const originalUpdateRoomState = db.updateRoomState;
    let releaseFirstWrite;
    let markFirstWriteStarted;
    const firstWriteGate = new Promise((resolve) => { releaseFirstWrite = resolve; });
    const firstWriteStarted = new Promise((resolve) => { markFirstWriteStarted = resolve; });
    let delayedFirstWrite = false;
    const updateSpy = jest.spyOn(db, 'updateRoomState').mockImplementation(
      async (targetRoomId, roomState) => {
        if (targetRoomId === roomId && roomState.isPlaying && !delayedFirstWrite) {
          delayedFirstWrite = true;
          markFirstWriteStarted();
          await firstWriteGate;
        }
        return originalUpdateRoomState(targetRoomId, roomState);
      },
    );

    try {
      first.ws.send(JSON.stringify({
        type: 'play',
        trackUrl: uploaded.data.url,
        trackTitle: 'Ordered track',
        trackArtist: 'Resonanse',
      }));
      await firstWriteStarted;
      second.ws.send(JSON.stringify({ type: 'pause' }));
      await new Promise((resolve) => setTimeout(resolve, 25));
      releaseFirstWrite();

      const firstControlEvent = await first.messages.next(
        (message) => message.type === 'play' || message.type === 'pause',
      );
      const secondControlEvent = await first.messages.next(
        (message) => message.type === 'play' || message.type === 'pause',
      );
      expect([firstControlEvent.type, secondControlEvent.type]).toEqual(['play', 'pause']);
      expect(secondControlEvent.stateVersion).toBeGreaterThan(firstControlEvent.stateVersion);
      await expect(db.getRoom(roomId)).resolves.toMatchObject({ is_playing: 0 });
    } finally {
      releaseFirstWrite();
      updateSpy.mockRestore();
    }
  });

  test('measures monotonic RTT independently for each socket', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const account = await signUpTestAccount(baseUrl, `rtt-${suffix}`, 'p');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: account.token, body: { name: 'Per socket RTT', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const slower = await connect(baseUrl, account.token);
    const faster = await connect(baseUrl, account.token);
    sockets.push(slower.ws, faster.ws);

    slower.ws.send(JSON.stringify({
      type: 'join', roomId, userId: account.userId,
    }));
    await slower.messages.next((message) => message.type === 'joinAccepted');
    const slowerProbe = await slower.messages.next((message) => message.type === 'ping');
    await new Promise((resolve) => setTimeout(resolve, 80));
    slower.ws.send(JSON.stringify({ type: 'pong', probeId: slowerProbe.probeId }));

    faster.ws.send(JSON.stringify({
      type: 'join', roomId, userId: account.userId,
    }));
    await faster.messages.next((message) => message.type === 'joinAccepted');
    const fasterProbe = await faster.messages.next((message) => message.type === 'ping');
    faster.ws.send(JSON.stringify({ type: 'pong', probeId: fasterProbe.probeId }));
    await new Promise((resolve) => setTimeout(resolve, 20));

    // A forged client wall clock receives a compatibility pong, but it cannot
    // write the server's RTT sample.
    slower.ws.send(JSON.stringify({
      type: 'ping', clientTimestamp: Date.now() + 24 * 60 * 60 * 1000,
    }));
    expect(await slower.messages.next((message) => message.type === 'pong')).toMatchObject({
      rtt: null,
    });

    slower.ws.send(JSON.stringify({ type: 'sync' }));
    faster.ws.send(JSON.stringify({ type: 'sync' }));
    const slowerSync = await slower.messages.next(
      (message) => message.type === 'sync' && message.reason === 'requested',
    );
    const fasterSync = await faster.messages.next(
      (message) => message.type === 'sync' && message.reason === 'requested',
    );
    expect(slowerSync.rtt).toBeGreaterThanOrEqual(70);
    expect(fasterSync.rtt).toBeGreaterThanOrEqual(0);
    expect(fasterSync.rtt).toBeLessThan(slowerSync.rtt);
  });

  test('rejects joins without mutating runtime when room persistence reads or writes fail', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const owner = await signUpTestAccount(baseUrl, `fail-join-owner-${suffix}`, 'o');
    const lookupUser = await signUpTestAccount(baseUrl, `fail-join-read-${suffix}`, 'p');
    const insertUser = await signUpTestAccount(baseUrl, `fail-join-write-${suffix}`, 'q');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: owner.token,
      body: { name: 'Fail closed joins', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const lookupClient = await connect(baseUrl, lookupUser.token);
    const insertClient = await connect(baseUrl, insertUser.token);
    sockets.push(lookupClient.ws, insertClient.ws);

    const lookupSpy = jest.spyOn(db, 'getUserActiveRoom')
      .mockRejectedValueOnce(new Error('forced active-room lookup failure'));
    try {
      lookupClient.ws.send(JSON.stringify({
        type: 'join', roomId, userId: lookupUser.userId,
      }));
      expect(await lookupClient.messages.next((message) =>
        message.type === 'joinRejected')).toMatchObject({ reason: 'server_error' });
    } finally {
      lookupSpy.mockRestore();
    }

    const insertSpy = jest.spyOn(db, 'addParticipant')
      .mockRejectedValueOnce(new Error('forced participant insert failure'));
    try {
      insertClient.ws.send(JSON.stringify({
        type: 'join', roomId, userId: insertUser.userId,
      }));
      expect(await insertClient.messages.next((message) =>
        message.type === 'joinRejected')).toMatchObject({ reason: 'server_error' });
    } finally {
      insertSpy.mockRestore();
    }

    await expect(db.getRoomParticipants(roomId)).resolves.toEqual([]);
    const roomsResult = await jsonRequest(baseUrl, '/rooms', { token: owner.token });
    expect(roomsResult.data.rooms.some((room) => room.id === roomId)).toBe(false);
  });

  test('keeps leadership and playback memory unchanged when state persistence fails', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `fail-state-owner-${suffix}`, 'r');
    const memberAccount = await signUpTestAccount(baseUrl, `fail-state-member-${suffix}`, 's');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: ownerAccount.token,
      body: { name: 'Fail closed state', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const owner = await connect(baseUrl, ownerAccount.token);
    const member = await connect(baseUrl, memberAccount.token);
    sockets.push(owner.ws, member.ws);
    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    member.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberAccount.userId,
    }));
    await member.messages.next((message) => message.type === 'joinAccepted');

    const transferSpy = jest.spyOn(db, 'updateRoomState')
      .mockRejectedValueOnce(new Error('forced leadership write failure'));
    try {
      owner.ws.send(JSON.stringify({
        type: 'transferLeadership', targetUserId: memberAccount.userId,
      }));
      expect(await owner.messages.next((message) =>
        message.code === 'room_persistence_failed')).toMatchObject({ type: 'error' });
    } finally {
      transferSpy.mockRestore();
    }
    await expect(db.getRoom(roomId)).resolves.toMatchObject({
      leader_id: ownerAccount.userId,
    });

    const seekSpy = jest.spyOn(db, 'updateRoomState')
      .mockRejectedValueOnce(new Error('forced seek write failure'));
    try {
      owner.ws.send(JSON.stringify({ type: 'seek', position: 12_345 }));
      expect(await owner.messages.next((message) =>
        message.code === 'room_persistence_failed')).toMatchObject({ type: 'error' });
      await expect(member.messages.next((message) =>
        message.type === 'seek', 250)).rejects.toThrow('Timed out');
    } finally {
      seekSpy.mockRestore();
    }

    owner.ws.send(JSON.stringify({ type: 'sync' }));
    expect(await owner.messages.next((message) =>
      message.type === 'sync' && message.reason === 'requested')).toMatchObject({
      state: {
        leaderId: ownerAccount.userId,
        position: 0,
        stateVersion: 0,
        playbackVersion: 0,
      },
    });
    member.ws.send(JSON.stringify({ type: 'pause' }));
    expect(await member.messages.next((message) =>
      message.code === 'leader_required')).toMatchObject({ type: 'error' });
  });

  test('does not broadcast a chat message that SQLite did not commit', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `fail-chat-owner-${suffix}`, 't');
    const memberAccount = await signUpTestAccount(baseUrl, `fail-chat-member-${suffix}`, 'u');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: ownerAccount.token,
      body: { name: 'Fail closed chat', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const owner = await connect(baseUrl, ownerAccount.token);
    const member = await connect(baseUrl, memberAccount.token);
    sockets.push(owner.ws, member.ws);
    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    member.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberAccount.userId,
    }));
    await member.messages.next((message) => message.type === 'joinAccepted');

    const saveSpy = jest.spyOn(db, 'saveChatMessage')
      .mockRejectedValueOnce(new Error('forced chat write failure'));
    try {
      owner.ws.send(JSON.stringify({ type: 'chat', text: 'must not escape' }));
      expect(await owner.messages.next((message) =>
        message.code === 'room_persistence_failed')).toMatchObject({ type: 'error' });
      await expect(member.messages.next((message) =>
        message.type === 'chat' && message.text === 'must not escape', 250))
        .rejects.toThrow('Timed out');
    } finally {
      saveSpy.mockRestore();
    }
    await expect(db.getChatHistory(roomId, 100)).resolves.toEqual([]);
  });

  test('quarantines a room when participant removal cannot be persisted', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `fail-leave-owner-${suffix}`, 'v');
    const memberAccount = await signUpTestAccount(baseUrl, `fail-leave-member-${suffix}`, 'w');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: ownerAccount.token,
      body: { name: 'Quarantined leave', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const owner = await connect(baseUrl, ownerAccount.token);
    const member = await connect(baseUrl, memberAccount.token);
    sockets.push(owner.ws, member.ws);
    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    member.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberAccount.userId,
    }));
    await member.messages.next((message) => message.type === 'joinAccepted');

    const removeSpy = jest.spyOn(db, 'removeParticipant')
      .mockRejectedValueOnce(new Error('forced participant removal failure'));
    try {
      member.ws.close();
      expect(await owner.messages.next((message) =>
        message.type === 'roomClosed')).toMatchObject({ reason: 'persistence_error' });
    } finally {
      removeSpy.mockRestore();
    }

    const reconnect = await connect(baseUrl, memberAccount.token);
    sockets.push(reconnect.ws);
    reconnect.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberAccount.userId,
    }));
    // Quarantine is not permanent: joining retries the failed deactivation, so
    // the room is reported as gone rather than as a server error, and the row
    // stops being active. Otherwise every member stayed locked out of all rooms
    // until the process restarted.
    expect(await reconnect.messages.next((message) =>
      message.type === 'joinRejected')).toMatchObject({ reason: 'room_not_found' });
    await expect(db.getRoom(roomId)).resolves.toMatchObject({ is_active: 0 });

    const freshRoom = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: memberAccount.token,
      body: { name: 'After quarantine', isPrivate: false },
    });
    expect(freshRoom.response.status).toBe(201);
    reconnect.ws.send(JSON.stringify({
      type: 'join', roomId: freshRoom.data.roomId, userId: memberAccount.userId,
    }));
    await reconnect.messages.next((message) => message.type === 'joinAccepted');
  });

  test('quarantines instead of choosing a leader when atomic succession fails', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const ownerAccount = await signUpTestAccount(baseUrl, `fail-leader-owner-${suffix}`, 'x');
    const memberAccount = await signUpTestAccount(baseUrl, `fail-leader-member-${suffix}`, 'y');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: ownerAccount.token,
      body: { name: 'Quarantined succession', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const owner = await connect(baseUrl, ownerAccount.token);
    const member = await connect(baseUrl, memberAccount.token);
    sockets.push(owner.ws, member.ws);
    owner.ws.send(JSON.stringify({
      type: 'join', roomId, userId: ownerAccount.userId,
    }));
    await owner.messages.next((message) => message.type === 'joinAccepted');
    member.ws.send(JSON.stringify({
      type: 'join', roomId, userId: memberAccount.userId,
    }));
    await member.messages.next((message) => message.type === 'joinAccepted');

    const successionSpy = jest.spyOn(db, 'removeParticipantAndTransferLeadership')
      .mockRejectedValueOnce(new Error('forced succession transaction failure'));
    try {
      owner.ws.close();
      expect(await member.messages.next((message) =>
        message.type === 'roomClosed')).toMatchObject({ reason: 'persistence_error' });
    } finally {
      successionSpy.mockRestore();
    }
    await expect(db.getRoom(roomId)).resolves.toMatchObject({
      is_active: 1,
      leader_id: ownerAccount.userId,
    });
  });

  test('quarantines a room when deactivation fails', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const account = await signUpTestAccount(baseUrl, `fail-close-${suffix}`, 'z');
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token: account.token,
      body: { name: 'Quarantined close', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const client = await connect(baseUrl, account.token);
    sockets.push(client.ws);
    client.ws.send(JSON.stringify({ type: 'join', roomId, userId: account.userId }));
    await client.messages.next((message) => message.type === 'joinAccepted');

    const deactivateSpy = jest.spyOn(db, 'deactivateRoom')
      .mockRejectedValueOnce(new Error('forced room deactivation failure'));
    try {
      client.ws.send(JSON.stringify({ type: 'playlistEnded' }));
      expect(await client.messages.next((message) =>
        message.type === 'roomClosed')).toMatchObject({ reason: 'persistence_error' });
    } finally {
      deactivateSpy.mockRestore();
    }

    const reconnect = await connect(baseUrl, account.token);
    sockets.push(reconnect.ws);
    reconnect.ws.send(JSON.stringify({ type: 'join', roomId, userId: account.userId }));
    // The retry on join clears the quarantine, so the owner is told the room is
    // gone and is free to create or join another one.
    expect(await reconnect.messages.next((message) =>
      message.type === 'joinRejected')).toMatchObject({ reason: 'room_not_found' });
    await expect(db.getRoom(roomId)).resolves.toMatchObject({ is_active: 0 });
  });

  test('validates audio, enforces absolute media expiry and revokes it with the room', async () => {
    const suffix = `${Date.now()}${Math.random().toString(36).slice(2, 6)}`;
    const account = await signUpTestAccount(baseUrl, `media-${suffix}`, 'c');
    const { userId, token } = account;
    const roomResult = await jsonRequest(baseUrl, '/rooms', {
      method: 'POST', token, body: { name: 'Media room', isPrivate: false },
    });
    const roomId = roomResult.data.roomId;
    const client = await connect(baseUrl, token);
    sockets.push(client.ws);
    client.ws.send(JSON.stringify({ type: 'join', roomId, userId }));
    await client.messages.next((m) => m.type === 'joinAccepted');
    const credentials = await client.messages.next((m) => m.type === 'roomCredentials');
    const validAudio = wavBytes();

    client.ws.send(JSON.stringify({ type: 'requestUploadToken' }));
    const refreshedCredentials = await client.messages.next(
      (m) => m.type === 'roomCredentials' && m.uploadToken !== credentials.uploadToken,
    );
    const revoked = await upload(
      baseUrl, credentials.uploadToken, validAudio, 'revoked.wav', 'audio/wav',
    );
    expect(revoked.response.status).toBe(403);

    const fake = await upload(
      baseUrl, refreshedCredentials.uploadToken, Buffer.from('not audio'), 'fake.mp3', 'audio/mpeg',
    );
    expect(fake.response.status).toBe(400);

    const accepted = await upload(
      baseUrl, refreshedCredentials.uploadToken, validAudio, 'track.wav', 'audio/wav',
    );
    expect(accepted.response.status).toBe(201);
    expect((await fetch(accepted.data.url)).status).toBe(200);
    const ranged = await fetch(accepted.data.url, {
      headers: { Range: 'bytes=0-9' },
    });
    expect(ranged.status).toBe(206);
    expect(Buffer.from(await ranged.arrayBuffer())).toHaveLength(10);
    const multiRange = await fetch(accepted.data.url, {
      headers: { Range: 'bytes=0-1,5-6' },
    });
    expect(multiRange.status).toBe(416);
    expect(await multiRange.json()).toMatchObject({ code: 'media_range_invalid' });

    client.ws.send(JSON.stringify({
      type: 'track',
      trackUrl: accepted.data.url,
      trackTitle: 'Expiring track',
      trackArtist: 'Resonanse',
    }));
    await client.messages.next((message) => message.type === 'track');

    const tokenCreatedAround = Date.now();
    const nowSpy = jest.spyOn(Date, 'now');
    try {
      nowSpy.mockReturnValue(tokenCreatedAround + 11 * 60 * 60 * 1000);
      expect((await fetch(accepted.data.url)).status).toBe(200);
      nowSpy.mockReturnValue(tokenCreatedAround + 13 * 60 * 60 * 1000);
      expect((await fetch(accepted.data.url)).status).toBe(404);
    } finally {
      nowSpy.mockRestore();
    }

    client.ws.send(JSON.stringify({ type: 'playlistEnded' }));
    await client.messages.next((m) => m.type === 'roomClosed');
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect((await fetch(accepted.data.url)).status).toBe(404);
  });
});
