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
});
