const syncManager = require('../sync');

describe('sync', () => {
  beforeEach(() => {
    syncManager.removeSession('socket_a');
    syncManager.removeSession('socket_b');
    syncManager.removeSession('old_socket');
  });

  describe('server initiated RTT probes', () => {
    test('measures a correlated probe with monotonic timestamps', () => {
      expect(syncManager.beginRTTProbe('socket_a', 'probe_1', 1000)).toBe(true);
      expect(syncManager.completeRTTProbe('socket_a', 'probe_1', 1120)).toBe(120);
      expect(syncManager.getSessionRTT('socket_a', 1120)).toBe(120);
    });

    test('ignores an uncorrelated pong without consuming the pending probe', () => {
      syncManager.beginRTTProbe('socket_a', 'expected', 1000);
      expect(syncManager.completeRTTProbe('socket_a', 'wrong', 1050)).toBeNull();
      expect(syncManager.completeRTTProbe('socket_a', 'expected', 1100)).toBe(100);
    });

    test('rejects negative and anomalously large round trips', () => {
      syncManager.beginRTTProbe('socket_a', 'negative', 1000);
      expect(syncManager.completeRTTProbe('socket_a', 'negative', 999)).toBeNull();
      syncManager.beginRTTProbe('socket_a', 'large', 1000);
      expect(syncManager.completeRTTProbe('socket_a', 'large', 6000)).toBeNull();
      expect(syncManager.getSessionRTT('socket_a', 6000)).toBeNull();
    });

    test('keeps two sockets of the same account isolated', () => {
      syncManager.beginRTTProbe('socket_a', 'a', 1000);
      syncManager.beginRTTProbe('socket_b', 'b', 1000);
      syncManager.completeRTTProbe('socket_a', 'a', 1050);
      syncManager.completeRTTProbe('socket_b', 'b', 1250);
      expect(syncManager.getSessionRTT('socket_a', 1250)).toBe(50);
      expect(syncManager.getSessionRTT('socket_b', 1250)).toBe(250);
    });

    test('returns null for stale measurement', () => {
      syncManager.beginRTTProbe('socket_a', 'probe', 1000);
      syncManager.completeRTTProbe('socket_a', 'probe', 1050);
      expect(syncManager.getSessionRTT('socket_a', 32051)).toBeNull();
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

      const payload = syncManager.createSyncPayload(roomState, 'socket_a', 'periodic');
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

      const payload = syncManager.createSyncPayload(roomState, 'socket_a');
      expect(payload.state.position).toBe(0);
    });

    test('includes measured RTT without relying on client wall clock', () => {
      const now = syncManager.monotonicNow();
      syncManager.beginRTTProbe('socket_a', 'probe', now - 120);
      syncManager.completeRTTProbe('socket_a', 'probe', now);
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
      }, 'socket_a');
      expect(payload.rtt).toBe(120);
    });

    // A room broadcast serializes one payload per distinct rtt and shares a
    // single serverTime, so the caller must be able to pin the timestamp.
    // Without it the position reported to the last socket in a room would drift
    // from the first by the duration of the loop.
    test('honours an injected serverTime so one broadcast is one snapshot', () => {
      const roomState = {
        roomId: 'room_123',
        isPlaying: true,
        currentTrack: 'http://localhost/track.mp3',
        position: 5000,
        lastStartedAt: 10_000,
        leaderId: 'user_1',
        stateVersion: 1,
        trackVersion: 1,
        playbackVersion: 1,
      };

      const first = syncManager.createSyncPayload(roomState, 'socket_a', 'play', {
        serverTime: 12_000,
      });
      const second = syncManager.createSyncPayload(roomState, 'socket_b', 'play', {
        serverTime: 12_000,
      });

      expect(first.serverTime).toBe(12_000);
      expect(first.state.position).toBe(7000);
      expect(second.state.position).toBe(first.state.position);
    });
  });

  describe('cleanup', () => {
    test('removes stale RTT data', () => {
      syncManager.beginRTTProbe('old_socket', 'probe', 1000);
      syncManager.completeRTTProbe('old_socket', 'probe', 1050);
      syncManager.cleanup(301051);
      expect(syncManager.getSessionRTT('old_socket', 301051)).toBeNull();
    });
  });
});
