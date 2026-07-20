// Модуль для компенсации сетевой задержки

class NetworkSyncManager {
  constructor() {
    // Хранилище RTT для каждого пользователя
    this.userRTT = new Map(); // userId -> { rtt: number, lastMeasured: timestamp }
  }

  // Измерить RTT для пользователя
  measureRTT(userId, clientTimestamp) {
    const serverTimestamp = Date.now();
    const rtt = serverTimestamp - clientTimestamp;

    // Сохраняем RTT (игнорируем аномально большие значения > 5 секунд)
    if (rtt > 0 && rtt < 5000) {
      this.userRTT.set(userId, {
        rtt,
        lastMeasured: serverTimestamp,
      });
    }

    return {
      serverTimestamp,
      rtt: rtt > 0 ? rtt : null,
    };
  }

  // Записать RTT, измеренный серверным heartbeat.
  recordRTT(userId, rtt) {
    const serverTimestamp = Date.now();
    if (!userId || !Number.isFinite(rtt)) {
      return;
    }
    if (rtt > 0 && rtt < 5000) {
      this.userRTT.set(userId, {
        rtt,
        lastMeasured: serverTimestamp,
      });
    }
  }

  // Получить RTT пользователя
  getUserRTT(userId) {
    const data = this.userRTT.get(userId);
    if (!data) {
      return null;
    }

    // Если измерение старше 30 секунд, считаем его устаревшим
    if (Date.now() - data.lastMeasured > 30000) {
      return null;
    }

    return data.rtt;
  }

  // Создать sync payload с серверным временем.
  // Сервер является источником истины: клиентам нельзя принимать локальные
  // решения о позиции без stateVersion/playbackVersion.
  createSyncPayload(roomState, userId, reason = "periodic") {
    const serverTime = Date.now();
    const rtt = this.getUserRTT(userId);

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
        position,
        lastStartedAt: roomState.lastStartedAt,
        leaderId: roomState.leaderId,
        stateVersion: roomState.stateVersion || 0,
        trackVersion: roomState.trackVersion || 0,
        playbackVersion: roomState.playbackVersion || 0,
      },
      serverTime,
      rtt: rtt || null,
    };
  }

  // Очистить устаревшие RTT данные
  cleanup() {
    const now = Date.now();
    for (const [userId, data] of this.userRTT.entries()) {
      // Удаляем данные старше 5 минут
      if (now - data.lastMeasured > 300000) {
        this.userRTT.delete(userId);
      }
    }
  }

  // Удалить данные пользователя
  removeUser(userId) {
    this.userRTT.delete(userId);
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
