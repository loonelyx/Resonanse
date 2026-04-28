const http = require('http');
const fs = require('fs');
const path = require('path');
const express = require('express');
const cors = require('cors');
const multer = require('multer');
const WebSocket = require('ws');

const app = express();
app.use(cors());
app.use(express.json());
const MAX_PARTICIPANTS_PER_ROOM = 4;

const uploadsDir = path.join(__dirname, 'uploads');
if (!fs.existsSync(uploadsDir)) {
  fs.mkdirSync(uploadsDir, { recursive: true });
}
app.use('/uploads', express.static(uploadsDir));

const upload = multer({
  storage: multer.diskStorage({
    destination: (_req, _file, cb) => cb(null, uploadsDir),
    filename: (_req, file, cb) => {
      const ext = path.extname(file.originalname || '.mp3');
      const safeExt = ext && ext.length <= 8 ? ext : '.mp3';
      cb(null, `${Date.now()}-${Math.random().toString(36).slice(2, 8)}${safeExt}`);
    },
  }),
  limits: {
    fileSize: 50 * 1024 * 1024, // 50MB
  },
});

const rooms = {};
const roomSockets = {};
const socketState = new Map();
const userCurrentRoom = new Map();
const userSockets = new Map();

function nowIso() {
  return new Date().toISOString();
}

function log(event, details = '') {
  const suffix = details ? ` | ${details}` : '';
  console.log(`[${nowIso()}] ${event}${suffix}`);
}

function createRoomState(roomId) {
  if (!rooms[roomId]) {
    rooms[roomId] = {
      roomId,
      name: `Комната ${roomId}`,
      users: [],
      userNicknames: {},
      userUsernames: {},
      leaderId: null,
      currentTrack: null,
      isPlaying: false,
      position: 0,
      lastStartedAt: null,
      createdAt: nowIso(),
    };
    roomSockets[roomId] = new Set();
    log('ROOM created', `room=${roomId}`);
  }
  return rooms[roomId];
}

function activeRoomIds() {
  return Object.keys(rooms).filter((roomId) => rooms[roomId].users.length > 0);
}

function activeRooms() {
  return activeRoomIds().map((roomId) => {
    const room = rooms[roomId];
    return {
      id: roomId,
      name: room?.name || `Комната ${roomId}`,
      participantsCount: room?.users?.length || 0,
      maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
    };
  });
}

function roomSnapshot(roomId) {
  const room = createRoomState(roomId);
  let position = room.position;
  if (room.isPlaying && room.lastStartedAt) {
    position += Date.now() - room.lastStartedAt;
  }
  return {
    isPlaying: room.isPlaying,
    currentTrack: room.currentTrack,
    position,
    leaderId: room.leaderId,
  };
}

function safeSend(ws, data) {
  if (ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(data));
  }
}

function broadcastToRoom(roomId, data) {
  const sockets = roomSockets[roomId];
  if (!sockets) {
    return;
  }
  for (const socket of sockets) {
    safeSend(socket, data);
  }
}

function broadcastRoomUsers(roomId) {
  const room = createRoomState(roomId);
  const usersWithProfiles = room.users.map((userId) => ({
    userId,
    username: room.userUsernames[userId] || null,
    nickname: room.userNicknames[userId] || null,
  }));
  broadcastToRoom(roomId, {
    type: 'roomState',
    users: room.users,
    usersWithProfiles,
    leaderId: room.leaderId,
  });
  log('ROOM state broadcast', `room=${roomId} users=${room.users.length}`);
}

function activeRoomForUser(userId) {
  const roomId = userCurrentRoom.get(userId);
  if (!roomId) {
    return null;
  }
  const room = rooms[roomId];
  if (!room || !room.users.includes(userId)) {
    userCurrentRoom.delete(userId);
    return null;
  }
  return roomId;
}

function clearRoom(roomId, reason) {
  const room = rooms[roomId];
  if (!room) {
    return;
  }
  const sockets = roomSockets[roomId] || new Set();
  for (const socket of sockets) {
    const state = socketState.get(socket);
    if (state?.userId) {
      userCurrentRoom.delete(state.userId);
      const ownedSockets = userSockets.get(state.userId);
      ownedSockets?.delete(socket);
      if (ownedSockets && ownedSockets.size === 0) {
        userSockets.delete(state.userId);
      }
    }
    if (state) {
      state.roomId = null;
    }
    safeSend(socket, { type: 'roomClosed', reason });
  }
  delete roomSockets[roomId];
  delete rooms[roomId];
  log('ROOM removed', `room=${roomId} reason=${reason}`);
}

function removeUserFromRoom(ws, reason) {
  const state = socketState.get(ws);
  if (!state || !state.roomId || !state.userId) {
    return;
  }
  const { roomId, userId } = state;
  const room = rooms[roomId];
  state.roomId = null;
  if (!room) {
    userCurrentRoom.delete(userId);
    userSockets.get(userId)?.delete(ws);
    return;
  }

  roomSockets[roomId]?.delete(ws);
  room.users = room.users.filter((user) => user !== userId);
  userCurrentRoom.delete(userId);
  const ownedSockets = userSockets.get(userId);
  ownedSockets?.delete(ws);
  if (ownedSockets && ownedSockets.size === 0) {
    userSockets.delete(userId);
  }

  log('WS disconnected', `room=${roomId} user=${userId} users=${room.users.length}`);

  if (room.leaderId === userId) {
    clearRoom(roomId, 'leader_left');
    return;
  }
  if (room.users.length === 0) {
    clearRoom(roomId, reason || 'empty');
    return;
  }
  broadcastRoomUsers(roomId);
}

app.get('/rooms', (_req, res) => {
  log('HTTP /rooms', `active=${activeRoomIds().length}`);
  res.json({ rooms: activeRooms() });
});

app.post('/rooms', (req, res) => {
  const ownerId = String(req.body?.ownerId || '').trim();
  if (ownerId) {
    const existingRoomId = activeRoomForUser(ownerId);
    if (existingRoomId) {
      log('HTTP /rooms rejected', `owner=${ownerId} activeRoom=${existingRoomId}`);
      return res.status(409).json({
        error: 'owner_has_active_room',
        roomId: existingRoomId,
      });
    }
  }
  const roomId = `room_${Date.now()}`;
  const room = createRoomState(roomId);
  const requestedName = String(req.body?.name || '').trim();
  if (requestedName) {
    room.name = requestedName.slice(0, 80);
  }
  log('HTTP /rooms created', `room=${roomId} name="${room.name}"`);
  return res.status(201).json({ roomId, name: room.name });
});

app.post('/upload', upload.single('file'), (req, res) => {
  if (!req.file) {
    return res.status(400).json({ error: 'Файл не передан' });
  }
  const host = req.headers.host;
  const fileUrl = `${req.protocol}://${host}/uploads/${req.file.filename}`;
  log('HTTP /upload', `file=${req.file.filename} size=${req.file.size}`);
  return res.status(201).json({
    url: fileUrl,
    filename: req.file.filename,
    size: req.file.size,
  });
});

const httpServer = http.createServer(app);
httpServer.listen(3000, '0.0.0.0', () => {
  console.log('HTTP server listening on http://0.0.0.0:3000');
});

const wss = new WebSocket.Server({ port: 8080, host: '0.0.0.0' });
console.log('WebSocket server listening on ws://0.0.0.0:8080');

wss.on('connection', (ws) => {
  log('WS connected', `clients=${wss.clients.size}`);
  socketState.set(ws, {
    roomId: null,
    userId: null,
    lastSeen: Date.now(),
  });

  ws.on('message', (raw) => {
    let payload;
    try {
      payload = JSON.parse(raw.toString());
    } catch (_error) {
      return;
    }

    const state = socketState.get(ws);
    if (!state) {
      return;
    }
    state.lastSeen = Date.now();

    if (payload.type === 'pong') {
      return;
    }

    if (payload.type === 'join') {
      const roomId = String(payload.roomId || '');
      const userId = String(payload.userId || '');
      const nickname = String(payload.nickname || '').trim();
      const username = String(payload.username || '').trim();
      if (!roomId || !userId) {
        log('WS join rejected', `room=${roomId} user=${userId} reason=missing_data`);
        return;
      }

      const existingRoomId = activeRoomForUser(userId);
      if (existingRoomId && existingRoomId !== roomId) {
        log('WS join rejected', `room=${roomId} user=${userId} reason=already_in_room activeRoom=${existingRoomId}`);
        safeSend(ws, {
          type: 'joinRejected',
          reason: 'already_in_room',
          activeRoomId: existingRoomId,
        });
        return;
      }

      const room = createRoomState(roomId);
      if (!room.users.includes(userId) && room.users.length >= MAX_PARTICIPANTS_PER_ROOM) {
        log('WS join rejected', `room=${roomId} user=${userId} reason=room_full`);
        safeSend(ws, {
          type: 'joinRejected',
          reason: 'room_full',
          maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
        });
        return;
      }
      if (!room.users.includes(userId)) {
        room.users.push(userId);
      }
      if (nickname) {
        room.userNicknames[userId] = nickname;
      }
      if (username) {
        room.userUsernames[userId] = username;
      }
      if (!room.leaderId) {
        room.leaderId = userId;
      }
      userCurrentRoom.set(userId, roomId);
      roomSockets[roomId].add(ws);
      if (!userSockets.has(userId)) {
        userSockets.set(userId, new Set());
      }
      userSockets.get(userId).add(ws);
      state.roomId = roomId;
      state.userId = userId;
      log('WS join', `room=${roomId} user=${userId} username=${username || 'none'} nickname=${nickname || 'none'} users=${room.users.length}`);

      safeSend(ws, { type: 'sync', state: roomSnapshot(roomId) });
      broadcastRoomUsers(roomId);
      return;
    }

    if (!state.roomId) {
      return;
    }
    const room = createRoomState(state.roomId);

    if (payload.type === 'play') {
      room.isPlaying = true;
      const incomingTrack = String(payload.trackUrl || '').trim();
      if (incomingTrack) {
        room.currentTrack = incomingTrack;
      }
      room.currentTrack = room.currentTrack || 'SoundHelix-Song-1.mp3';
      room.lastStartedAt = Date.now();
      log(
        'WS play',
        `room=${state.roomId} user=${state.userId} track=${room.currentTrack}`,
      );
      broadcastToRoom(state.roomId, { type: 'play', trackUrl: room.currentTrack });
      return;
    }

    if (payload.type === 'pause') {
      if (room.isPlaying && room.lastStartedAt) {
        room.position += Date.now() - room.lastStartedAt;
      }
      room.isPlaying = false;
      room.lastStartedAt = null;
      log('WS pause', `room=${state.roomId} user=${state.userId}`);
      broadcastToRoom(state.roomId, { type: 'pause' });
      return;
    }

    if (payload.type === 'chat') {
      const chatEvent = {
        type: 'chat',
        text: String(payload.text || ''),
        userId: String(payload.userId || state.userId || 'unknown'),
        username: String(payload.username || '').trim() || null,
        nickname: String(payload.nickname || '').trim() || null,
        timestamp: new Date().toISOString(),
      };

      // Обновляем профиль пользователя в комнате
      if (chatEvent.username) {
        room.userUsernames[chatEvent.userId] = chatEvent.username;
      }
      if (chatEvent.nickname) {
        room.userNicknames[chatEvent.userId] = chatEvent.nickname;
      }

      log('WS chat', `room=${state.roomId} user=${chatEvent.userId} username=${chatEvent.username || 'none'} nickname=${chatEvent.nickname || 'none'} text="${chatEvent.text}"`);
      broadcastToRoom(state.roomId, chatEvent);
      return;
    }

    if (payload.type === 'track') {
      const trackUrl = String(payload.trackUrl || '').trim();
      if (!trackUrl) {
        return;
      }
      room.currentTrack = trackUrl;
      log('WS track', `room=${state.roomId} user=${state.userId} track=${trackUrl}`);
      broadcastToRoom(state.roomId, {
        type: 'track',
        trackUrl,
        userId: state.userId,
      });
      return;
    }

    if (payload.type === 'sync') {
      log('WS sync request', `room=${state.roomId} user=${state.userId}`);
      safeSend(ws, {
        type: 'sync',
        state: roomSnapshot(state.roomId),
      });
      return;
    }

    if (payload.type === 'playlistEnded') {
      if (room.leaderId === state.userId) {
        clearRoom(state.roomId, 'playlist_ended');
      }
      return;
    }

    if (payload.type === 'profileUpdate') {
      const userId = state.userId;
      const username = String(payload.username || '').trim();
      const nickname = String(payload.nickname || '').trim();

      if (!userId) {
        return;
      }

      // Обновляем профиль в комнате
      if (username) {
        room.userUsernames[userId] = username;
      }
      if (nickname !== undefined) {
        room.userNicknames[userId] = nickname;
      }

      log('WS profileUpdate', `room=${state.roomId} user=${userId} username=${username || 'none'} nickname=${nickname || 'none'}`);

      // Рассылаем обновление всем участникам комнаты
      broadcastToRoom(state.roomId, {
        type: 'profileUpdate',
        userId,
        username: username || null,
        nickname: nickname || null,
      });
      return;
    }
  });

  ws.on('close', () => {
    removeUserFromRoom(ws, 'disconnect');
    socketState.delete(ws);
  });
});

// Heartbeat protocol: ping every 30 seconds, disconnect after 60+ seconds of inactivity.
setInterval(() => {
  const now = Date.now();
  for (const ws of wss.clients) {
    const state = socketState.get(ws);
    if (!state) {
      continue;
    }
    if (now - state.lastSeen > 60000) {
      log('WS timeout terminate', `room=${state.roomId || '-'} user=${state.userId || '-'}`);
      ws.terminate();
      continue;
    }
    safeSend(ws, { type: 'ping' });
  }
}, 30000);

// Log active rooms every 5 minutes
setInterval(() => {
  const activeRoomList = activeRoomIds();
  if (activeRoomList.length === 0) {
    log('ROOMS status', 'no active rooms');
    return;
  }

  log('ROOMS status', `active=${activeRoomList.length}`);
  for (const roomId of activeRoomList) {
    const room = rooms[roomId];
    if (!room) continue;

    const userProfiles = room.users.map((userId) => {
      const username = room.userUsernames[userId] || 'none';
      const nickname = room.userNicknames[userId] || 'none';
      return `${userId}(@${username}/${nickname})`;
    }).join(', ');

    log('ROOM detail', `room=${roomId} name="${room.name}" users=${room.users.length} leader=${room.leaderId} created=${room.createdAt} profiles=[${userProfiles}]`);
  }
}, 300000);
