const { MediaEgressLimiter, parseRequestedBytes } = require('../media_egress');

describe('Media egress limiter', () => {
  test('counts full and single-range requests conservatively', () => {
    expect(parseRequestedBytes(null, 100)).toBe(100);
    expect(parseRequestedBytes('bytes=10-19', 100)).toBe(10);
    expect(parseRequestedBytes('bytes=90-', 100)).toBe(10);
    expect(parseRequestedBytes('bytes=-25', 100)).toBe(25);
    expect(() => parseRequestedBytes('bytes=0-1,5-6', 100))
      .toThrow(expect.objectContaining({ code: 'media_range_invalid', status: 416 }));
    expect(() => parseRequestedBytes('bytes=100-101', 100))
      .toThrow(expect.objectContaining({ code: 'media_range_invalid', status: 416 }));
  });

  test('enforces per-client concurrency and releases idempotently', () => {
    const limiter = new MediaEgressLimiter({
      maxConcurrent: 3,
      maxConcurrentPerClient: 1,
      maxBytesPerClientWindow: 1000,
      maxBytesPerTokenWindow: 1000,
      maxBytesGlobalWindow: 1000,
    });
    const first = limiter.admit({
      clientKey: 'client-a', tokenKey: 'token-a', sizeBytes: 10,
    });
    expect(() => limiter.admit({
      clientKey: 'client-a', tokenKey: 'token-b', sizeBytes: 10,
    })).toThrow(expect.objectContaining({ code: 'media_concurrency_limit' }));
    first.release();
    first.release();
    expect(limiter.admit({
      clientKey: 'client-a', tokenKey: 'token-b', sizeBytes: 10,
    })).toBeDefined();
  });

  test('enforces byte budgets per client, token and global window', () => {
    let now = 10_000;
    const limiter = new MediaEgressLimiter({
      maxConcurrent: 10,
      maxConcurrentPerClient: 10,
      maxBytesPerClientWindow: 15,
      maxBytesPerTokenWindow: 20,
      maxBytesGlobalWindow: 25,
      windowMs: 1000,
      now: () => now,
    });
    limiter.admit({
      clientKey: 'a', tokenKey: 'one', sizeBytes: 100, rangeHeader: 'bytes=0-9',
    }).release();
    expect(() => limiter.admit({
      clientKey: 'a', tokenKey: 'two', sizeBytes: 100, rangeHeader: 'bytes=0-9',
    })).toThrow(expect.objectContaining({ code: 'media_egress_limit' }));
    limiter.admit({
      clientKey: 'b', tokenKey: 'one', sizeBytes: 100, rangeHeader: 'bytes=0-9',
    }).release();
    expect(() => limiter.admit({
      clientKey: 'c', tokenKey: 'three', sizeBytes: 100, rangeHeader: 'bytes=0-9',
    })).toThrow(expect.objectContaining({ code: 'media_egress_limit' }));

    now += 1000;
    expect(limiter.admit({
      clientKey: 'a', tokenKey: 'one', sizeBytes: 10,
    })).toBeDefined();
  });

  test('drops bucket entries once their rate-limit window elapses', () => {
    let now = 10_000;
    const limiter = new MediaEgressLimiter({
      maxConcurrent: 10,
      maxConcurrentPerClient: 10,
      windowMs: 1000,
      now: () => now,
    });

    for (let index = 0; index < 50; index += 1) {
      limiter.admit({
        clientKey: `client-${index}`,
        tokenKey: `token-${index}`,
        sizeBytes: 10,
      }).release();
    }
    expect(limiter.trackedBucketCount).toBe(100);

    now += 1000;
    limiter.admit({ clientKey: 'fresh', tokenKey: 'fresh', sizeBytes: 10 }).release();
    // Client keys are remote addresses and token keys are attacker-chosen media
    // capabilities: without pruning both maps would grow for the process life.
    expect(limiter.trackedBucketCount).toBe(2);
  });
});
