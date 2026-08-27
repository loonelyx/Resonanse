const request = require('supertest');
const { app } = require('../index');
const db = require('../database');
const authAbuse = require('../auth_abuse');
const security = require('../security');

const headers = {
  'x-resonanse-client': 'Resonanse',
  'x-resonanse-protocol': '1',
};

function uniqueUsername(prefix = 'user') {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 7)}`;
}

async function signUp({
  username = uniqueUsername(),
  nickname = 'Слушатель',
  password = 'correct horse battery staple',
  ownershipKey = 's'.repeat(43),
} = {}) {
  const response = await request(app).post('/auth/signup').set(headers)
    .send({
      username,
      nickname,
      password,
      ownershipKey,
      policyAccepted: true,
      acceptedPolicyVersion: '2026-08-03',
    });
  expect(response.status).toBe(201);
  return { response, username, nickname, password, ownershipKey };
}

describe('HTTP authentication', () => {
  beforeAll(() => db.initDatabase());
  afterAll(() => db.closeDatabase());

  test('signs up and logs in with username and password', async () => {
    const account = await signUp();
    const { response: signup, username, nickname, password, ownershipKey } = account;
    expect(signup.body).toMatchObject({ username, nickname, hasPassword: true });
    expect(signup.body.token).toBeTruthy();

    const duplicate = await request(app).post('/auth/signup').set(headers)
      .send({
        username: username.toUpperCase(),
        nickname: 'Другой',
        password,
        ownershipKey,
        policyAccepted: true,
        acceptedPolicyVersion: '2026-08-03',
      });
    expect(duplicate.status).toBe(409);
    expect(duplicate.body.code).toBe('username_taken');

    const rejected = await request(app).post('/auth/login').set(headers)
      .send({ username, password: 'wrong password' });
    expect(rejected.status).toBe(401);
    expect(rejected.body.code).toBe('invalid_credentials');

    const login = await request(app).post('/auth/login').set(headers)
      .send({ username, password, ownershipKey });
    expect(login.status).toBe(200);
    expect(login.body).toMatchObject({
      userId: signup.body.userId,
      username,
      nickname,
      ownershipKeyAccepted: true,
    });
  });

  test('rejects compromised account passwords before bcrypt hashing', async () => {
    const passwordSpy = jest.spyOn(security, 'hashAccountPassword');
    try {
      const response = await request(app).post('/auth/signup').set(headers).send({
        username: uniqueUsername('weak'),
        nickname: 'Weak',
        password: 'Password1234',
        ownershipKey: 'w'.repeat(43),
        policyAccepted: true,
        acceptedPolicyVersion: '2026-08-03',
      });
      expect(response.status).toBe(400);
      expect(response.body.code).toBe('password_compromised');
      expect(passwordSpy).not.toHaveBeenCalled();
    } finally {
      passwordSpy.mockRestore();
    }
  });

  test('accepts an eight-character account password', async () => {
    const password = 'mix8pass';
    const ownershipKey = 'e'.repeat(43);
    const username = uniqueUsername('eight');
    const signup = await request(app).post('/auth/signup').set(headers).send({
      username,
      nickname: 'Eight',
      password,
      ownershipKey,
      policyAccepted: true,
      acceptedPolicyVersion: '2026-08-03',
    });
    expect(signup.status).toBe(201);

    const login = await request(app).post('/auth/login').set(headers)
      .send({ username, password });
    expect(login.status).toBe(200);
    expect(login.body.userId).toBe(signup.body.userId);
  });

  test('requires explicit acceptance of the current governance documents', async () => {
    const response = await request(app).post('/auth/signup').set(headers).send({
      username: uniqueUsername('policy'),
      nickname: 'Policy',
      password: 'correct horse battery staple',
      ownershipKey: 'p'.repeat(43),
    });

    expect(response.status).toBe(400);
    expect(response.body).toMatchObject({
      code: 'policy_acceptance_required',
      policyVersion: '2026-08-03',
    });
  });

  test('persistently throttles repeated login attempts by hashed username', async () => {
    const username = uniqueUsername('throttled');
    const bucketKey = authAbuse.identityRateLimitKeys('login', username)[0];
    for (let attempt = 0; attempt < 8; attempt += 1) {
      const response = await request(app).post('/auth/login').set(headers)
        .send({ username, password: 'incorrect password' });
      expect(response.status).toBe(401);
    }

    const blocked = await request(app).post('/auth/login').set(headers)
      .send({ username, password: 'incorrect password' });
    expect(blocked.status).toBe(429);
    expect(blocked.body).toMatchObject({
      code: 'auth_rate_limited',
      retryAfterSeconds: expect.any(Number),
    });
    expect(blocked.headers['retry-after']).toBeTruthy();

    const persisted = await new Promise((resolve, reject) => {
      db.db.get(
        'SELECT bucket_key, attempts FROM auth_rate_limits WHERE bucket_key = ?',
        [bucketKey],
        (error, row) => (error ? reject(error) : resolve(row)),
      );
    });
    expect(persisted).toEqual({ bucket_key: bucketKey, attempts: 8 });
    expect(JSON.stringify(persisted)).not.toContain(username);
  });

  test('clears the username throttle after a successful login', async () => {
    const account = await signUp();
    const bucketKey = authAbuse.identityRateLimitKeys('login', account.username)[0];
    const rejected = await request(app).post('/auth/login').set(headers)
      .send({ username: account.username, password: 'incorrect password' });
    expect(rejected.status).toBe(401);

    const accepted = await request(app).post('/auth/login').set(headers)
      .send({ username: account.username, password: account.password });
    expect(accepted.status).toBe(200);

    const row = await new Promise((resolve, reject) => {
      db.db.get(
        'SELECT bucket_key FROM auth_rate_limits WHERE bucket_key = ?',
        [bucketKey],
        (error, value) => (error ? reject(error) : resolve(value || null)),
      );
    });
    expect(row).toBeNull();
  });

  test('recovers a password account and rotates its credentials', async () => {
    const account = await signUp({ ownershipKey: 'r'.repeat(43) });
    const oldAuthorization = `Bearer ${account.response.body.token}`;
    const newPassword = 'new secure recovery password';

    const rejected = await request(app).post('/auth/recover').set(headers)
      .send({
        username: account.username,
        ownershipKey: 'x'.repeat(43),
        password: newPassword,
      });
    expect(rejected.status).toBe(401);
    expect(rejected.body.code).toBe('invalid_recovery');

    const recovered = await request(app).post('/auth/recover').set(headers)
      .send({
        username: account.username,
        ownershipKey: account.ownershipKey,
        password: newPassword,
      });
    expect(recovered.status).toBe(200);
    expect(recovered.body.userId).toBe(account.response.body.userId);
    expect(recovered.body.recoveryKey).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(recovered.body.recoveryKey).not.toBe(account.ownershipKey);

    const oldToken = await request(app).get('/profile').set(headers)
      .set('Authorization', oldAuthorization);
    expect(oldToken.status).toBe(401);

    const oldPassword = await request(app).post('/auth/login').set(headers)
      .send({ username: account.username, password: account.password });
    expect(oldPassword.status).toBe(401);

    const reusedRecoveryKey = await request(app).post('/auth/recover').set(headers)
      .send({
        username: account.username,
        ownershipKey: account.ownershipKey,
        password: 'must not be accepted',
      });
    expect(reusedRecoveryKey.status).toBe(401);
    expect(reusedRecoveryKey.body.code).toBe('invalid_recovery');

    const login = await request(app).post('/auth/login').set(headers)
      .send({ username: account.username, password: newPassword });
    expect(login.status).toBe(200);

    const recoveredAgain = await request(app).post('/auth/recover').set(headers)
      .send({
        username: account.username,
        ownershipKey: recovered.body.recoveryKey,
        password: 'second secure recovery password',
      });
    expect(recoveredAgain.status).toBe(200);
    expect(recoveredAgain.body.recoveryKey).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(recoveredAgain.body.recoveryKey).not.toBe(recovered.body.recoveryKey);

    const firstRecoveryToken = await request(app).get('/profile').set(headers)
      .set('Authorization', `Bearer ${recovered.body.token}`);
    expect(firstRecoveryToken.status).toBe(401);
  });

  test('allows only one concurrent use of a recovery key', async () => {
    const account = await signUp({ ownershipKey: 'c'.repeat(43) });

    const attempts = await Promise.all([
      request(app).post('/auth/recover').set(headers).send({
        username: account.username,
        ownershipKey: account.ownershipKey,
        password: 'concurrent recovery password A',
      }),
      request(app).post('/auth/recover').set(headers).send({
        username: account.username,
        ownershipKey: account.ownershipKey,
        password: 'concurrent recovery password B',
      }),
    ]);

    expect(attempts.map((response) => response.status).sort()).toEqual([200, 409]);
    const rejected = attempts.find((response) => response.status === 409);
    expect(rejected.body.code).toBe('recovery_already_used');
  });

  test('recovers password, key and token secret in one guarded users update', async () => {
    const account = await signUp({ ownershipKey: 'u'.repeat(43) });
    const userUpdates = [];
    const originalRun = db.db.run.bind(db.db);
    const runSpy = jest.spyOn(db.db, 'run').mockImplementation(
      (sql, params, callback) => {
        if (/^\s*UPDATE\s+users\b/i.test(sql)) userUpdates.push(sql);
        return originalRun(sql, params, callback);
      },
    );

    try {
      const recovered = await request(app).post('/auth/recover').set(headers).send({
        username: account.username,
        ownershipKey: account.ownershipKey,
        password: 'atomically recovered password',
      });
      expect(recovered.status).toBe(200);
      expect(userUpdates).toHaveLength(1);
      expect(userUpdates[0]).toMatch(/password_hash\s*=\s*\?/i);
      expect(userUpdates[0]).toMatch(/ownership_hash\s*=\s*\?/i);
      expect(userUpdates[0]).toMatch(/token_secret\s*=\s*\?/i);
      expect(userUpdates[0]).toMatch(/last_login_at\s*=\s*\?/i);
      expect(userUpdates[0]).toMatch(/WHERE[\s\S]*ownership_hash\s+IS\s+\?/i);
    } finally {
      runSpy.mockRestore();
    }
  });

  test('rotates a recovery key only after password confirmation', async () => {
    const account = await signUp({ ownershipKey: 'k'.repeat(43) });
    const authorization = `Bearer ${account.response.body.token}`;

    const rejected = await request(app).put('/auth/recovery-key').set(headers)
      .set('Authorization', authorization)
      .send({ currentPassword: 'incorrect password' });
    expect(rejected.status).toBe(401);

    const rotated = await request(app).put('/auth/recovery-key').set(headers)
      .set('Authorization', authorization)
      .send({ currentPassword: account.password });
    expect(rotated.status).toBe(200);
    expect(rotated.body.recoveryKey).toMatch(/^[A-Za-z0-9_-]{43}$/);

    const oldKey = await request(app).post('/auth/recover').set(headers).send({
      username: account.username,
      ownershipKey: account.ownershipKey,
      password: 'password after rejected old key',
    });
    expect(oldKey.status).toBe(401);
    expect(oldKey.body.code).toBe('invalid_recovery');

    const newKey = await request(app).post('/auth/recover').set(headers).send({
      username: account.username,
      ownershipKey: rotated.body.recoveryKey,
      password: 'password after accepted new key',
    });
    expect(newKey.status).toBe(200);
  });

  test('changes password and token secret in one guarded users update', async () => {
    const account = await signUp();
    const authorization = `Bearer ${account.response.body.token}`;
    const userUpdates = [];
    const originalRun = db.db.run.bind(db.db);
    const runSpy = jest.spyOn(db.db, 'run').mockImplementation(
      (sql, params, callback) => {
        if (/^\s*UPDATE\s+users\b/i.test(sql)) userUpdates.push(sql);
        return originalRun(sql, params, callback);
      },
    );

    try {
      const changed = await request(app).put('/auth/password').set(headers)
        .set('Authorization', authorization)
        .send({
          currentPassword: account.password,
          password: 'new atomically stored password',
        });
      expect(changed.status).toBe(200);
      expect(userUpdates).toHaveLength(1);
      expect(userUpdates[0]).toMatch(/password_hash\s*=\s*\?/i);
      expect(userUpdates[0]).toMatch(/token_secret\s*=\s*\?/i);
      expect(userUpdates[0]).toMatch(/last_login_at\s*=\s*\?/i);

      const oldToken = await request(app).get('/profile').set(headers)
        .set('Authorization', authorization);
      expect(oldToken.status).toBe(401);

      const newToken = await request(app).get('/profile').set(headers)
        .set('Authorization', `Bearer ${changed.body.token}`);
      expect(newToken.status).toBe(200);
    } finally {
      runSpy.mockRestore();
    }
  });

  test('has no passwordless legacy registration endpoint', async () => {
    const response = await request(app).post('/auth/register').set(headers)
      .send({ userId: 'user_1785168000000', ownershipKey: 'a'.repeat(43) });
    expect(response.status).toBe(404);
  });

  test('rejects a forged refresh token', async () => {
    const response = await request(app).post('/auth/refresh').set(headers)
      .set('Authorization', 'Bearer forged-token').send({});
    expect(response.status).toBe(401);
  });

  test('stores unique authenticated profiles', async () => {
    const first = await signUp({ username: uniqueUsername('profilea'), nickname: 'Первый' });
    const second = await signUp({ username: uniqueUsername('profileb'), nickname: 'Второй' });
    const firstAuthorization = `Bearer ${first.response.body.token}`;
    const secondAuthorization = `Bearer ${second.response.body.token}`;

    const ownUpdate = await request(app).put('/profile').set(headers)
      .set('Authorization', firstAuthorization)
      .send({ username: first.username, nickname: 'Обновлённый' });
    expect(ownUpdate.status).toBe(200);

    const collision = await request(app).put('/profile').set(headers)
      .set('Authorization', secondAuthorization)
      .send({ username: first.username.toUpperCase(), nickname: 'Второй' });
    expect(collision.status).toBe(409);

    const loaded = await request(app).get('/profile').set(headers)
      .set('Authorization', firstAuthorization);
    expect(loaded.body).toMatchObject({
      username: first.username,
      nickname: 'Обновлённый',
      hasPassword: true,
    });
  });

  test('requires authentication for profile access', async () => {
    const loaded = await request(app).get('/profile').set(headers);
    expect(loaded.status).toBe(401);

    const saved = await request(app).put('/profile').set(headers)
      .send({ username: 'valid_user', nickname: 'Гость' });
    expect(saved.status).toBe(401);
  });

  test('logout revokes the token but password login remains available', async () => {
    const account = await signUp();
    const authorization = `Bearer ${account.response.body.token}`;

    const loggedOut = await request(app).post('/auth/logout').set(headers)
      .set('Authorization', authorization).send({});
    expect(loggedOut.status).toBe(204);

    const rejected = await request(app).get('/profile').set(headers)
      .set('Authorization', authorization);
    expect(rejected.status).toBe(401);

    const restored = await request(app).post('/auth/login').set(headers)
      .send({ username: account.username, password: account.password });
    expect(restored.status).toBe(200);
    expect(restored.body.token).not.toBe(account.response.body.token);
  });

  test('does not let an owner create multiple rooms before joining', async () => {
    const account = await signUp();
    const token = account.response.body.token;

    const first = await request(app).post('/rooms').set(headers)
      .set('Authorization', `Bearer ${token}`)
      .send({ name: 'First room', isPrivate: false });
    expect(first.status).toBe(201);

    const second = await request(app).post('/rooms').set(headers)
      .set('Authorization', `Bearer ${token}`)
      .send({ name: 'Second room', isPrivate: false });
    expect(second.status).toBe(409);
    expect(second.body.roomId).toBe(first.body.roomId);
  });

  test('atomically rejects concurrent room creation by one owner', async () => {
    const account = await signUp();
    const authorization = `Bearer ${account.response.body.token}`;

    const responses = await Promise.all([
      request(app).post('/rooms').set(headers).set('Authorization', authorization)
        .send({ name: 'Concurrent A', isPrivate: false }),
      request(app).post('/rooms').set(headers).set('Authorization', authorization)
        .send({ name: 'Concurrent B', isPrivate: false }),
    ]);

    expect(responses.map((response) => response.status).sort()).toEqual([201, 409]);
    const created = responses.find((response) => response.status === 201);
    const rejected = responses.find((response) => response.status === 409);
    expect(rejected.body).toMatchObject({
      error: 'owner_has_active_room',
      roomId: created.body.roomId,
    });
  });

  test('fails room creation closed when active-room lookup fails', async () => {
    const account = await signUp();
    const lookupSpy = jest.spyOn(db, 'getUserActiveRoom')
      .mockRejectedValueOnce(new Error('forced active-room lookup failure'));
    const createSpy = jest.spyOn(db, 'createRoom');

    try {
      const response = await request(app).post('/rooms').set(headers)
        .set('Authorization', `Bearer ${account.response.body.token}`)
        .send({ name: 'Must not be created', isPrivate: false });

      expect(response.status).toBe(500);
      expect(createSpy).not.toHaveBeenCalled();
    } finally {
      createSpy.mockRestore();
      lookupSpy.mockRestore();
    }
  });

  test('accepts only the correct recovery key for account deletion', async () => {
    const account = await signUp({ ownershipKey: 'd'.repeat(43) });
    const authorization = `Bearer ${account.response.body.token}`;

    const rejected = await request(app).delete('/account').set(headers)
      .set('Authorization', authorization)
      .send({ ownershipKey: 'x'.repeat(43) });
    expect(rejected.status).toBe(401);

    const deleted = await request(app).delete('/account').set(headers)
      .set('Authorization', authorization)
      .send({ ownershipKey: account.ownershipKey });
    expect(deleted.status).toBe(204);

    const recreated = await signUp({ username: account.username });
    expect(recreated.response.body.userId).not.toBe(account.response.body.userId);
  });

  test('deletes a password account only with the correct password', async () => {
    const account = await signUp();
    const authorization = `Bearer ${account.response.body.token}`;

    const rejected = await request(app).delete('/account').set(headers)
      .set('Authorization', authorization)
      .send({ password: 'incorrect password' });
    expect(rejected.status).toBe(401);

    const stillExists = await request(app).get('/profile').set(headers)
      .set('Authorization', authorization);
    expect(stillExists.status).toBe(200);

    const deleted = await request(app).delete('/account').set(headers)
      .set('Authorization', authorization)
      .send({ password: account.password });
    expect(deleted.status).toBe(204);

    const loginAfterDeletion = await request(app).post('/auth/login').set(headers)
      .send({ username: account.username, password: account.password });
    expect(loginAfterDeletion.status).toBe(401);
    expect(loginAfterDeletion.body.code).toBe('invalid_credentials');
  });

  test('returns a stable public catalog error contract', async () => {
    const account = await signUp();
    const response = await request(app).get('/catalog/search?q=x').set(headers)
      .set('Authorization', `Bearer ${account.response.body.token}`);

    expect(response.status).toBe(400);
    expect(response.body).toEqual({
      code: 'soundcloud_invalid_query',
      error: 'Поисковый запрос должен содержать от 2 до 120 символов',
    });
  });

  test('rejects invalid authenticated profile fields', async () => {
    const account = await signUp();
    const authorization = `Bearer ${account.response.body.token}`;

    const invalidUsername = await request(app).put('/profile').set(headers)
      .set('Authorization', authorization)
      .send({ username: 'bad name', nickname: 'Пользователь' });
    expect(invalidUsername.status).toBe(400);

    const invalidNickname = await request(app).put('/profile').set(headers)
      .set('Authorization', authorization)
      .send({ username: uniqueUsername(), nickname: 'x'.repeat(31) });
    expect(invalidNickname.status).toBe(400);
  });
});
