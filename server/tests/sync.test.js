const syncManager = require('../sync');

describe('sync', () => {
  beforeEach(() => {
    syncManager.removeUser('test_user');
  });

  describe('measureRTT', () => {
    test('measures RTT correctly', () => {
      const clientTimestamp = Date.now() - 50;
      const result = syncManager.measureRTT('test_user', clientTimestamp);
      expect(result.rtt).toBeGreaterThanOrEqual(0);
      expect(result.serverTimestamp).toBeGreaterThan(clientTimestamp);
    });

    test('ignores anomalous RTT values', () => {
      const result = syncManager.measureRTT('test_user', Date.now() - 10000);
      expect(syncManager.getUserRTT('test_user')).toBeNull();
    });
  });

  describe('recordRTT', () => {
    test('records valid RTT', () => {
      syncManager.recordRTT('test_user', 100);
      expect(syncManager.getUserRTT('test_user')).toBe(100);
    });

    test('ignores invalid RTT', () => {
      syncManager.recordRTT('test_user', -1);
      expect(syncManager.getUserRTT('test_user')).toBeNull();
    });
  });

  describe('getUserRTT', () => {
    test('returns null for unknown user', () => {
      expect(syncManager.getUserRTT('unknown_user')).toBeNull();
    });

    test('returns null for stale measurement', () => {
      syncManager.recordRTT('test_user', 50);
      // Simulate 31 seconds passing
      const originalNow = Date.now;
      Date.now = () => originalNow() + 31000;
      try {
        expect(syncManager.getUserRTT('test_user')).toBeNull();
      } finally {
        Date.now = originalNow;
      }
    });
  });

  describe('createSyncPayload', () => {
    test('creates sync payload with server time', () => {
      const roomState = {
        roomId: 'room_123',
        isPlaying: true,
        currentTrack: 'http://localhost/track.mp3',
        position: 5000,
        lastStartedAt: Date.now() - 1000,
        leaderId: 'user_1',
        stateVersion: 1,
        trackVersion: 2,
        playbackVersion: 3,
      };

      const payload = syncManager.createSyncPayload(roomState, 'test_user', 'periodic');
      expect(payload.type).toBe('sync');
      expect(payload.reason).toBe('periodic');
      expect(payload.state.roomId).toBe('room_123');
      expect(payload.state.isPlaying).toBe(true);
      expect(payload.serverTime).toBeGreaterThan(0);
      expect(payload.state.position).toBeGreaterThan(5000);
    });

    test('creates payload for paused state', () => {
      const roomState = {
        roomId: 'room_123',
        isPlaying: false,
        currentTrack: null,
        position: 0,
        lastStartedAt: null,
        leaderId: null,
        stateVersion: 0,
        trackVersion: 0,
        playbackVersion: 0,
      };

      const payload = syncManager.createSyncPayload(roomState, 'test_user');
      expect(payload.state.position).toBe(0);
    });

    test('includes measured RTT without relying on client wall clock', () => {
      syncManager.recordRTT('test_user', 120);
      const payload = syncManager.createSyncPayload({
        roomId: 'room_123',
        isPlaying: false,
        currentTrack: null,
        position: 0,
        lastStartedAt: null,
        leaderId: null,
        stateVersion: 0,
        trackVersion: 0,
        playbackVersion: 0,
      }, 'test_user');
      expect(payload.rtt).toBe(120);
    });
  });

  describe('cleanup', () => {
    test('removes stale RTT data', () => {
      syncManager.recordRTT('old_user', 50);
      const originalNow = Date.now;
      Date.now = () => originalNow() + 301000;
      try {
        syncManager.cleanup();
        expect(syncManager.getUserRTT('old_user')).toBeNull();
      } finally {
        Date.now = originalNow;
      }
    });
  });
});
