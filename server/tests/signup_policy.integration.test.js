const request = require('supertest');

const inviteA = 'signup-invite-a-12345678901234567890';
const inviteB = 'signup-invite-b-12345678901234567890';
const inviteC = 'signup-invite-c-12345678901234567890';
const previousEnv = {
  HOST: process.env.HOST,
  HTTP_PORT: process.env.HTTP_PORT,
  WS_PORT: process.env.WS_PORT,
  RESONANSE_SIGNUP_MODE: process.env.RESONANSE_SIGNUP_MODE,
  RESONANSE_AUTH_ABUSE_SECRET: process.env.RESONANSE_AUTH_ABUSE_SECRET,
  RESONANSE_SIGNUP_INVITES: process.env.RESONANSE_SIGNUP_INVITES,
};
process.env.HOST = '127.0.0.1';
process.env.HTTP_PORT = '0';
process.env.WS_PORT = '0';
process.env.RESONANSE_SIGNUP_MODE = 'invite';
process.env.RESONANSE_AUTH_ABUSE_SECRET = 'invite-test-secret-12345678901234567890';
process.env.RESONANSE_SIGNUP_INVITES = [inviteA, inviteB, inviteC].join(',');

const { app, startServer } = require('../index');
const db = require('../database');
const security = require('../security');

const headers = {
  'x-resonanse-client': 'Resonanse',
  'x-resonanse-protocol': '1',
};

function signupBody(username, inviteCode) {
  return {
    username,
    nickname: username,
    password: 'correct horse battery staple',
    ownershipKey: 'r'.repeat(43),
    policyAccepted: true,
    acceptedPolicyVersion: '2026-08-03',
    ...(inviteCode ? { inviteCode } : {}),
  };
}

describe('invite-only signup policy', () => {
  jest.setTimeout(30_000);
  let runtime;

  beforeAll(async () => {
    runtime = await startServer({ installSignalHandlers: false });
  });

  afterAll(async () => {
    if (runtime) await runtime.close('TEST');
    for (const [key, value] of Object.entries(previousEnv)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });

  test('rejects missing and unknown invites before bcrypt work', async () => {
    const passwordSpy = jest.spyOn(security, 'hashAccountPassword');
    const recoverySpy = jest.spyOn(security, 'hashPassword');
    try {
      const missing = await request(app).post('/auth/signup').set(headers)
        .send(signupBody('missing_invite'));
      expect(missing.status).toBe(403);
      expect(missing.body.code).toBe('signup_invite_required');

      const unknown = await request(app).post('/auth/signup').set(headers)
        .send(signupBody(
          'unknown_invite',
          'unknown-invite-code-12345678901234567890',
        ));
      expect(unknown.status).toBe(403);
      expect(unknown.body.code).toBe('signup_invite_required');
      expect(passwordSpy).not.toHaveBeenCalled();
      expect(recoverySpy).not.toHaveBeenCalled();
    } finally {
      recoverySpy.mockRestore();
      passwordSpy.mockRestore();
    }
  });

  test('consumes an invite once', async () => {
    const accepted = await request(app).post('/auth/signup').set(headers)
      .send(signupBody('invited_account_a', inviteA));
    expect(accepted.status).toBe(201);

    const reused = await request(app).post('/auth/signup').set(headers)
      .send(signupBody('invite_reuse', inviteA));
    expect(reused.status).toBe(403);
    expect(reused.body.code).toBe('signup_invite_required');
  });

  test('does not consume an invite when username insertion conflicts', async () => {
    const conflict = await request(app).post('/auth/signup').set(headers)
      .send(signupBody('invited_account_a', inviteB));
    expect(conflict.status).toBe(409);
    expect(conflict.body.code).toBe('username_taken');

    const accepted = await request(app).post('/auth/signup').set(headers)
      .send(signupBody('invited_account_b', inviteB));
    expect(accepted.status).toBe(201);
  });

  test('atomically allows only one concurrent redemption', async () => {
    const responses = await Promise.all([
      request(app).post('/auth/signup').set(headers)
        .send(signupBody('invite_race_a', inviteC)),
      request(app).post('/auth/signup').set(headers)
        .send(signupBody('invite_race_b', inviteC)),
    ]);
    expect(responses.map((response) => response.status).sort()).toEqual([201, 403]);
    const rejected = responses.find((response) => response.status === 403);
    expect(rejected.body.code).toBe('signup_invite_required');

    const users = await Promise.all([
      db.getUserAuthByUsername('invite_race_a'),
      db.getUserAuthByUsername('invite_race_b'),
    ]);
    expect(users.filter(Boolean)).toHaveLength(1);
  });
});
