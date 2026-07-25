const request = require('supertest');
const { app } = require('../index');
const db = require('../database');

const headers = {
  'x-resonanse-client': 'Resonanse',
  'x-resonanse-protocol': '1',
};

describe('HTTP authentication', () => {
  beforeAll(() => db.initDatabase());
  afterAll(() => db.closeDatabase());

  test('registers once and rejects a different ownership key', async () => {
    const userId = `http-user-${Date.now()}`;
    const ownershipKey = 'a'.repeat(43);

    const created = await request(app)
      .post('/auth/register')
      .set(headers)
      .send({ userId, ownershipKey });
    expect(created.status).toBe(200);
    expect(created.body.token).toBeTruthy();

    const repeated = await request(app)
      .post('/auth/register')
      .set(headers)
      .send({ userId, ownershipKey });
    expect(repeated.status).toBe(200);

    const rejected = await request(app)
      .post('/auth/register')
      .set(headers)
      .send({ userId, ownershipKey: 'b'.repeat(43) });
    expect(rejected.status).toBe(401);
  });

  test('rejects a forged refresh token', async () => {
    const response = await request(app)
      .post('/auth/refresh')
      .set(headers)
      .set('Authorization', 'Bearer forged-token')
      .send({});
    expect(response.status).toBe(401);
  });

  test('stores unique authenticated profiles', async () => {
    const suffix = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
    const firstId = `profile-a-${suffix}`;
    const secondId = `profile-b-${suffix}`;
    const ownershipKey = 'p'.repeat(43);

    const first = await request(app).post('/auth/register').set(headers)
      .send({ userId: firstId, ownershipKey });
    const second = await request(app).post('/auth/register').set(headers)
      .send({ userId: secondId, ownershipKey });
    const username = `user_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;

    const saved = await request(app).put('/profile').set(headers)
      .set('Authorization', `Bearer ${first.body.token}`)
      .send({ username, nickname: 'Первый' });
    expect(saved.status).toBe(200);

    const ownUpdate = await request(app).put('/profile').set(headers)
      .set('Authorization', `Bearer ${first.body.token}`)
      .send({ username, nickname: 'Обновлённый' });
    expect(ownUpdate.status).toBe(200);

    const collision = await request(app).put('/profile').set(headers)
      .set('Authorization', `Bearer ${second.body.token}`)
      .send({ username: username.toUpperCase(), nickname: 'Второй' });
    expect(collision.status).toBe(409);

    const loaded = await request(app).get('/profile').set(headers)
      .set('Authorization', `Bearer ${first.body.token}`);
    expect(loaded.body).toMatchObject({ username, nickname: 'Обновлённый' });
  });

  test('requires authentication for profile access', async () => {
    const loaded = await request(app).get('/profile').set(headers);
    expect(loaded.status).toBe(401);

    const saved = await request(app).put('/profile').set(headers)
      .send({ username: 'valid_user', nickname: 'Гость' });
    expect(saved.status).toBe(401);
  });

  test('rejects invalid authenticated profile fields', async () => {
    const suffix = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
    const registered = await request(app).post('/auth/register').set(headers)
      .send({ userId: `invalid-profile-${suffix}`, ownershipKey: 'v'.repeat(43) });
    expect(registered.status).toBe(200);

    const invalidUsername = await request(app).put('/profile').set(headers)
      .set('Authorization', `Bearer ${registered.body.token}`)
      .send({ username: 'bad name', nickname: 'Пользователь' });
    expect(invalidUsername.status).toBe(400);

    const invalidNickname = await request(app).put('/profile').set(headers)
      .set('Authorization', `Bearer ${registered.body.token}`)
      .send({ username: `valid_${Date.now()}`, nickname: 'x'.repeat(31) });
    expect(invalidNickname.status).toBe(400);
  });
});
