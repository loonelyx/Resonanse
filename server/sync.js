// Модуль для компенсации сетевой задержки. RTT измеряется только сервером:
// клиент возвращает opaque probeId, поэтому его wall-clock не участвует.
const { performance } = require("perf_hooks");

const MAX_RTT_MS = 5000;
const FRESH_RTT_MS = 30000;
const SESSION_RETENTION_MS = 300000;

class NetworkSyncManager {
  constructor() {
    // Отдельное состояние на каждое WebSocket-соединение. Два устройства
    // одного аккаунта не перезаписывают измерения друг друга.
    this.sessionRTT = new Map();
  }

  monotonicNow() {
    return performance.now();
  }

  beginRTTProbe(sessionId, probeId, startedAt = this.monotonicNow()) {
    if (!sessionId || !probeId || !Number.isFinite(startedAt)) return false;
    const data = this.sessionRTT.get(sessionId) || {
      rtt: null,
      lastMeasured: null,
      pending: null,
      lastActivity: startedAt,
    };
    data.pending = { probeId, startedAt };
    data.lastActivity = startedAt;
    this.sessionRTT.set(sessionId, data);
    return true;
  }

  completeRTTProbe(sessionId, probeId, completedAt = this.monotonicNow()) {
    const data = this.sessionRTT.get(sessionId);
    if (!data?.pending || data.pending.probeId !== probeId ||
        !Number.isFinite(completedAt)) {
      return null;
    }

    const rtt = completedAt - data.pending.startedAt;
    data.pending = null;
    data.lastActivity = completedAt;
    if (!Number.isFinite(rtt) || rtt < 0 || rtt >= MAX_RTT_MS) return null;

    data.rtt = Math.round(rtt);
    data.lastMeasured = completedAt;
    return data.rtt;
  }

  getSessionRTT(sessionId, now = this.monotonicNow()) {
    const data = this.sessionRTT.get(sessionId);
    if (!data || data.lastMeasured === null ||
        now - data.lastMeasured > FRESH_RTT_MS) {
      return null;
    }
    return data.rtt;
  }

  // Создать sync payload с серверным временем.
  // Сервер является источником истины: клиентам нельзя принимать локальные
  // решения о позиции без stateVersion/playbackVersion.
  //
  // `serverTime` можно передать снаружи, чтобы одна рассылка на всю комнату
  // была одним моментальным снимком: иначе позиция у последнего сокета
  // отличалась бы от первого на время итерации по списку.
  createSyncPayload(
    roomState,
    sessionId,
    reason = "periodic",
    { serverTime = Date.now() } = {},
  ) {
    const rtt = this.getSessionRTT(sessionId);

    let position = roomState.position;
    if (roomState.isPlaying && roomState.lastStartedAt) {
      position += serverTime - roomState.lastStartedAt;
    }

    return {
      type: "sync",
      reason,
      state: {
        roomId: roomState.roomId,
        isPlaying: roomState.isPlaying,
        currentTrack: roomState.currentTrack,
        trackTitle: roomState.currentTrackTitle || null,
        trackArtist: roomState.currentTrackArtist || null,
        position,
        lastStartedAt: roomState.lastStartedAt,
        leaderId: roomState.leaderId,
        stateVersion: roomState.stateVersion || 0,
        trackVersion: roomState.trackVersion || 0,
        playbackVersion: roomState.playbackVersion || 0,
      },
      serverTime,
      rtt: rtt ?? null,
    };
  }

  cleanup(now = this.monotonicNow()) {
    for (const [sessionId, data] of this.sessionRTT.entries()) {
      if (now - data.lastActivity > SESSION_RETENTION_MS) {
        this.sessionRTT.delete(sessionId);
      }
    }
  }

  removeSession(sessionId) {
    this.sessionRTT.delete(sessionId);
  }
}

// Создаём глобальный экземпляр
const syncManager = new NetworkSyncManager();

// Очистка каждые 60 секунд
const cleanupTimer = setInterval(() => {
  syncManager.cleanup();
}, 60000);
cleanupTimer.unref();

module.exports = syncManager;
