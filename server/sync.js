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

  // Компенсировать позицию воспроизведения с учётом RTT
  compensatePosition(position, isPlaying, lastStartedAt, userId) {
    if (!isPlaying || !lastStartedAt) {
      return position;
    }

    const now = Date.now();
    const elapsed = now - lastStartedAt;
    let compensatedPosition = position + elapsed;

    // Добавляем половину RTT для компенсации задержки
    const rtt = this.getUserRTT(userId);
    if (rtt) {
      compensatedPosition += Math.floor(rtt / 2);
    }

    return compensatedPosition;
  }

  // Создать sync payload с серверным временем
  createSyncPayload(roomState, userId) {
    const serverTime = Date.now();
    const rtt = this.getUserRTT(userId);

    let position = roomState.position;
    if (roomState.isPlaying && roomState.lastStartedAt) {
      position += serverTime - roomState.lastStartedAt;
    }

    return {
      type: 'sync',
      state: {
        isPlaying: roomState.isPlaying,
        currentTrack: roomState.currentTrack,
        position,
        leaderId: roomState.leaderId,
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
setInterval(() => {
  syncManager.cleanup();
}, 60000);

module.exports = syncManager;
