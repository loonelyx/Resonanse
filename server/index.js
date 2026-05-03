const http = require('http');
const fs = require('fs');
const path = require('path');
const express = require('express');
const cors = require('cors');
const multer = require('multer');
const WebSocket = require('ws');

// Импортируем новые модули
const db = require('./database');
const security = require('./security');
const syncManager = require('./sync');
const validation = require('./validation');

const app = express();
app.use(cors());
app.use(express.json());
const MAX_PARTICIPANTS_PER_ROOM = 4;
const MAX_TOTAL_ROOMS = 100;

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

// In-memory состояние для активных WebSocket соединений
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

// Создать состояние комнаты в памяти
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
    log('ROOM created in memory', `room=${roomId}`);
  }
  return rooms[roomId];
}

function activeRoomIds() {
  return Object.keys(rooms).filter((roomId) => rooms[roomId].users.length > 0);
}

async function activeRooms() {
  try {
    const dbRooms = await db.getActiveRooms();
    return dbRooms.map((room) => ({
      id: room.room_id,
      name: room.name,
      participantsCount: room.participants_count || 0,
      maxParticipants: MAX_PARTICIPANTS_PER_ROOM,
      isPrivate: room.is_private === 1,
      currentTrack: room.current_track,
    }));
  } catch (err) {
    log('ERROR fetching active rooms', err.message);
    return [];
  }
}

function roomSnapshot(roomId, userId = null) {
  const room = rooms[roomId];
  if (!room) {
    return null;
  }

  let position = room.position;
  if (room.isPlaying && room.lastStartedAt) {
    position += Date.now() - room.lastStartedAt;
  }

  // Компенсация сетевой задержки
  if (userId) {
    position = syncManager.compensatePosition(position, room.isPlaying, room.lastStartedAt, userId);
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

async function broadcastRoomUsers(roomId) {
  const room = rooms[roomId];
  if (!room) {
    return;
  }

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

async function activeRoomForUser(userId) {
  try {
    const room = await db.getUserActiveRoom(userId);
    return room ? room.room_id : null;
  } catch (err) {
    log('ERROR checking user active room', err.message);
    return null;
  }
}

async function clearRoom(roomId, reason) {
  const room = rooms[roomId];
  if (!room) {
    return;
  }

  const sockets = roomSockets[roomId] || new Set();
  for (const socket of sockets) {
    const state = socketState.get(socket);
    if (state?.userId) {
      userCurrentRoom.delete(state.userId);
      syncManager.removeUser(state.userId);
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

  // Деактивируем комнату в БД
  try {
    await db.deactivateRoom(roomId);
  } catch (err) {
    log('ERROR deactivating room', `room=${roomId} error=${err.message}`);
  }

  delete roomSockets[roomId];
  delete rooms[roomId];
  log('ROOM removed', `room=${roomId} reason=${reason}`);
}

async function removeUserFromRoom(ws, reason) {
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
    syncManager.removeUser(userId);
    return;
  }

  roomSockets[roomId]?.delete(ws);
  room.users = room.users.filter((user) => user !== userId);
  userCurrentRoom.delete(userId);
  syncManager.removeUser(userId);

  const ownedSockets = userSockets.get(userId);
  ownedSockets?.delete(ws);
  if (ownedSockets && ownedSockets.size === 0) {
    userSockets.delete(userId);
  }

  // Удаляем участника из БД
  try {
    await db.removeParticipant(roomId, userId);
  } catch (err) {
    log('ERROR removing participant from DB', err.message);
  }

  log('WS disconnected', `room=${roomId} user=${userId} users=${room.users.length}`);

  // Если вышел лидер, передаём лидерство следующему участнику
  if (room.leaderId === userId) {
    if (room.users.length === 0) {
      // Если больше никого нет, удаляем комнату
      await clearRoom(roomId, 'leader_left_empty');
      return;
    }

    // Получаем участников из БД, отсортированных по времени присоединения
    try {
      const participants = await db.getRoomParticipantsSortedByJoinTime(roomId);

      if (participants.length > 0) {
        // Новый лидер - тот, кто дольше всех в комнате (первый в отсортированном списке)
        const newLeader = participants[0];
        room.leaderId = newLeader.user_id;

        // Обновляем лидера в БД
        await db.updateRoomState(roomId, {
          currentTrack: room.currentTrack,
          isPlaying: room.isPlaying,
          position: room.position,
          lastStartedAt: room.lastStartedAt,
          leaderId: room.leaderId,
        });

        log('ROOM leader transferred', `room=${roomId} oldLeader=${userId} newLeader=${room.leaderId}`);

        // Уведомляем всех о смене лидера
        broadcastToRoom(roomId, {
          type: 'leaderChanged',
          oldLeaderId: userId,
          newLeaderId: room.leaderId,
        });
      } else {
        // Если по какой-то причине нет участников в БД, удаляем комнату
        await clearRoom(roomId, 'leader_left_no_participants');
        return;
      }
    } catch (err) {
      log('ERROR transferring leadership', `room=${roomId} error=${err.message}`);
      // В случае ошибки удаляем комнату
      await clearRoom(roomId, 'leader_left_error');
      return;
    }
  }

  if (room.users.length === 0) {
    await clearRoom(roomId, reason || 'empty');
    return;
  }

  await broadcastRoomUsers(roomId);
}

// HTTP endpoints
app.get('/rooms', security.roomsListLimiter, async (_req, res) => {
  log('HTTP /rooms');
  const rooms = await activeRooms();
  res.json({ rooms });
});

app.post('/rooms', security.createRoomLimiter, async (req, res) => {
  // Проверка лимита комнат
  const activeRoomCount = Object.keys(rooms).length;
  if (activeRoomCount >= MAX_TOTAL_ROOMS) {
    log('HTTP /rooms rejected', `limit reached: ${activeRoomCount}/${MAX_TOTAL_ROOMS}`);
    return res.status(503).json({
      error: 'Сервер перегружен. Попробуйте позже.'
    });
  }

  const ownerId = String(req.body?.ownerId || '').trim();
  const isPrivate = req.body?.isPrivate === true;
  const password = String(req.body?.password || '').trim();
  const slowModeSeconds = parseInt(req.body?.slowModeSeconds || 0, 10);

  if (ownerId) {
    const existingRoomId = await activeRoomForUser(ownerId);
    if (existingRoomId) {
      log('HTTP /rooms rejected', `owner=${ownerId} activeRoom=${existingRoomId}`);
      return res.status(409).json({
        error: 'owner_has_active_room',
        roomId: existingRoomId,
      });
    }
  }

  // Валидация пароля для приватных комнат
  let passwordHash = null;
  if (isPrivate) {
    const validation = security.validatePassword(password);
    if (!validation.valid) {
      return res.status(400).json({ error: validation.error });
    }
    try {
      passwordHash = await security.hashPassword(password);
    } catch (err) {
      log('ERROR hashing password', err.message);
      return res.status(500).json({ error: 'Ошибка создания комнаты' });
    }
  }

  const roomId = `room_${Date.now()}`;
  const requestedName = String(req.body?.name || '').trim();
  const roomName = requestedName ? requestedName.slice(0, 80) : `Комната ${roomId}`;

  try {
    await db.createRoom({
      roomId,
      name: roomName,
      ownerId,
      isPrivate,
      passwordHash,
      slowModeSeconds,
    });

    log('HTTP /rooms created', `room=${roomId} name="${roomName}" private=${isPrivate}`);
    return res.status(201).json({ roomId, name: roomName });
  } catch (err) {
    log('ERROR creating room', err.message);
    return res.status(500).json({ error: 'Ошибка создания комнаты' });
  }
});

app.post('/upload', security.uploadLimiter, upload.single('file'), (req, res) => {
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

// Инициализация сервера
async function startServer() {
  try {
    // Инициализируем БД
    await db.initDatabase();
    log('Database initialized');

    // Очистка старых комнат при запуске
    await db.cleanupOldRooms(7);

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

      ws.on('message', async (raw) => {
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

        // Обработка pong
        if (payload.type === 'pong') {
          return;
        }

        // Измерение RTT
        if (payload.type === 'ping' && payload.clientTimestamp) {
          const result = syncManager.measureRTT(state.userId, payload.clientTimestamp);
          safeSend(ws, {
            type: 'pong',
            serverTimestamp: result.serverTimestamp,
            rtt: result.rtt,
          });
          return;
        }

        // Rate limiting для WebSocket сообщений
        if (state.userId && payload.type !== 'join' && payload.type !== 'sync') {
          const rateLimitCheck = security.wsRateLimiter.checkLimit(state.userId);
          if (!rateLimitCheck.allowed) {
            safeSend(ws, { type: 'error', message: rateLimitCheck.error });
            return;
          }
        }

        // Обработка join
        if (payload.type === 'join') {
          const roomId = String(payload.roomId || '');
          const userId = String(payload.userId || '');
          const nickname = String(payload.nickname || '').trim();
          const username = String(payload.username || '').trim();
          const password = String(payload.password || '').trim();

          // Валидация входных данных
          const roomIdValidation = validation.validateRoomId(roomId);
          if (!roomIdValidation.valid) {
            safeSend(ws, { type: 'error', message: roomIdValidation.error });
            return;
          }

          const userIdValidation = validation.validateUserId(userId);
          if (!userIdValidation.valid) {
            safeSend(ws, { type: 'error', message: userIdValidation.error });
            return;
          }

          if (username) {
            const usernameValidation = validation.validateUsername(username);
            if (!usernameValidation.valid) {
              safeSend(ws, { type: 'error', message: usernameValidation.error });
              return;
            }
          }

          if (nickname) {
            const nicknameValidation = validation.validateNickname(nickname);
            if (!nicknameValidation.valid) {
              safeSend(ws, { type: 'error', message: nicknameValidation.error });
              return;
            }
          }

          const existingRoomId = await activeRoomForUser(userId);
          if (existingRoomId && existingRoomId !== roomId) {
            log('WS join rejected', `room=${roomId} user=${userId} reason=already_in_room activeRoom=${existingRoomId}`);
            safeSend(ws, {
              type: 'joinRejected',
              reason: 'already_in_room',
              activeRoomId: existingRoomId,
            });
            return;
          }

          // Проверяем комнату в БД
          const dbRoom = await db.getRoom(roomId);
          if (!dbRoom) {
            log('WS join rejected', `room=${roomId} user=${userId} reason=room_not_found`);
            safeSend(ws, { type: 'joinRejected', reason: 'room_not_found' });
            return;
          }

          // Проверка пароля для приватных комнат
          if (dbRoom.is_private === 1 && dbRoom.password_hash) {
            const passwordValid = await security.verifyPassword(password, dbRoom.password_hash);
            if (!passwordValid) {
              log('WS join rejected', `room=${roomId} user=${userId} reason=invalid_password`);
              safeSend(ws, { type: 'joinRejected', reason: 'invalid_password' });
              return;
            }
          }

          // Создаём состояние комнаты в памяти
          const room = createRoomState(roomId);
          room.name = dbRoom.name;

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

          // Сохраняем участника в БД
          try {
            await db.addParticipant(roomId, userId, username, nickname);
          } catch (err) {
            log('ERROR adding participant to DB', err.message);
          }

          log('WS join', `room=${roomId} user=${userId} username=${username || 'none'} nickname=${nickname || 'none'} users=${room.users.length}`);

          // Отправляем историю чата
          try {
            const chatHistory = await db.getChatHistory(roomId, 100);
            if (chatHistory.length > 0) {
              safeSend(ws, {
                type: 'chatHistory',
                messages: chatHistory,
              });
            }
          } catch (err) {
            log('ERROR fetching chat history', err.message);
          }

          // Отправляем sync с компенсацией задержки
          const syncPayload = syncManager.createSyncPayload(room, userId);
          safeSend(ws, syncPayload);

          await broadcastRoomUsers(roomId);
          return;
        }

        if (!state.roomId) {
          return;
        }

        const room = rooms[state.roomId];
        if (!room) {
          return;
        }

        // Обновляем last_seen в БД
        if (state.userId) {
          try {
            await db.updateParticipantLastSeen(state.roomId, state.userId);
          } catch (err) {
            // Игнорируем ошибки обновления last_seen
          }
        }

        // Обработка play
        if (payload.type === 'play') {
          room.isPlaying = true;
          const incomingTrack = String(payload.trackUrl || '').trim();
          if (incomingTrack) {
            room.currentTrack = incomingTrack;
          }
          room.currentTrack = room.currentTrack || 'SoundHelix-Song-1.mp3';
          room.lastStartedAt = Date.now();

          // Сохраняем состояние в БД
          try {
            await db.updateRoomState(state.roomId, {
              currentTrack: room.currentTrack,
              isPlaying: true,
              position: room.position,
              lastStartedAt: room.lastStartedAt,
              leaderId: room.leaderId,
            });
          } catch (err) {
            log('ERROR updating room state', err.message);
          }

          log('WS play', `room=${state.roomId} user=${state.userId} track=${room.currentTrack}`);
          broadcastToRoom(state.roomId, { type: 'play', trackUrl: room.currentTrack });
          return;
        }

        // Обработка pause
        if (payload.type === 'pause') {
          if (room.isPlaying && room.lastStartedAt) {
            room.position += Date.now() - room.lastStartedAt;
          }
          room.isPlaying = false;
          room.lastStartedAt = null;

          // Сохраняем состояние в БД
          try {
            await db.updateRoomState(state.roomId, {
              currentTrack: room.currentTrack,
              isPlaying: false,
              position: room.position,
              lastStartedAt: null,
              leaderId: room.leaderId,
            });
          } catch (err) {
            log('ERROR updating room state', err.message);
          }

          log('WS pause', `room=${state.roomId} user=${state.userId}`);
          broadcastToRoom(state.roomId, { type: 'pause' });
          return;
        }

        // Обработка chat
        if (payload.type === 'chat') {
          const text = String(payload.text || '');

          // Валидация сообщения
          if (!text || text.length === 0) {
            safeSend(ws, { type: 'error', message: 'Сообщение не может быть пустым' });
            return;
          }

          if (text.length > 1000) {
            safeSend(ws, { type: 'error', message: 'Сообщение слишком длинное (максимум 1000 символов)' });
            return;
          }

          const chatEvent = {
            type: 'chat',
            text: text,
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

          // Сохраняем сообщение в БД
          try {
            await db.saveChatMessage(
              state.roomId,
              chatEvent.userId,
              chatEvent.username,
              chatEvent.nickname,
              chatEvent.text,
              chatEvent.timestamp
            );
          } catch (err) {
            log('ERROR saving chat message', err.message);
          }

          log('WS chat', `room=${state.roomId} user=${chatEvent.userId} username=${chatEvent.username || 'none'} nickname=${chatEvent.nickname || 'none'} text="${chatEvent.text}"`);
          broadcastToRoom(state.roomId, chatEvent);
          return;
        }

        // Обработка track
        if (payload.type === 'track') {
          const trackUrl = String(payload.trackUrl || '').trim();
          if (!trackUrl) {
            return;
          }
          room.currentTrack = trackUrl;

          // Сохраняем в БД
          try {
            await db.updateRoomState(state.roomId, {
              currentTrack: trackUrl,
              isPlaying: room.isPlaying,
              position: room.position,
              lastStartedAt: room.lastStartedAt,
              leaderId: room.leaderId,
            });
          } catch (err) {
            log('ERROR updating room state', err.message);
          }

          log('WS track', `room=${state.roomId} user=${state.userId} track=${trackUrl}`);
          broadcastToRoom(state.roomId, {
            type: 'track',
            trackUrl,
            userId: state.userId,
          });
          return;
        }

        // Обработка sync
        if (payload.type === 'sync') {
          log('WS sync request', `room=${state.roomId} user=${state.userId}`);
          const syncPayload = syncManager.createSyncPayload(room, state.userId);
          safeSend(ws, syncPayload);
          return;
        }

        // Обработка playlistEnded
        if (payload.type === 'playlistEnded') {
          if (room.leaderId === state.userId) {
            await clearRoom(state.roomId, 'playlist_ended');
          }
          return;
        }

        // Обработка profileUpdate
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

      ws.on('close', async () => {
        await removeUserFromRoom(ws, 'disconnect');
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

    // Очистка старых комнат каждые 24 часа
    setInterval(async () => {
      try {
        await db.cleanupOldRooms(7);
      } catch (err) {
        log('ERROR cleaning up old rooms', err.message);
      }
    }, 86400000);

  } catch (err) {
    console.error('Failed to start server:', err);
    process.exit(1);
  }
}

startServer();
