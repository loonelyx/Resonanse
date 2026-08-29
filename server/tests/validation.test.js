const validation = require('../validation');

describe('validation', () => {
  describe('validateRoomId', () => {
    test('accepts valid roomId', () => {
      const result = validation.validateRoomId('room_abc123');
      expect(result.valid).toBe(true);
    });

    test('rejects empty roomId', () => {
      const result = validation.validateRoomId('');
      expect(result.valid).toBe(false);
      expect(result.error).toContain('roomId обязателен');
    });

    test('rejects roomId with invalid characters', () => {
      const result = validation.validateRoomId('room with spaces');
      expect(result.valid).toBe(false);
    });

    test('rejects too long roomId', () => {
      const result = validation.validateRoomId('a'.repeat(51));
      expect(result.valid).toBe(false);
    });
  });

  describe('validateUserId', () => {
    test('accepts valid userId', () => {
      const result = validation.validateUserId('user_123');
      expect(result.valid).toBe(true);
    });

    test('rejects empty userId', () => {
      const result = validation.validateUserId('');
      expect(result.valid).toBe(false);
    });

    test('rejects dots, spaces and control characters', () => {
      expect(validation.validateUserId('user.name').valid).toBe(false);
      expect(validation.validateUserId('user name').valid).toBe(false);
      expect(validation.validateUserId('user\nname').valid).toBe(false);
    });
  });

  describe('validateUsername', () => {
    test('accepts valid username', () => {
      const result = validation.validateUsername('john_doe');
      expect(result.valid).toBe(true);
    });

    test('rejects username with spaces', () => {
      const result = validation.validateUsername('john doe');
      expect(result.valid).toBe(false);
    });

    test('rejects too short username', () => {
      const result = validation.validateUsername('ab');
      expect(result.valid).toBe(false);
    });
  });

  describe('validateNickname', () => {
    test('accepts valid nickname', () => {
      const result = validation.validateNickname('John');
      expect(result.valid).toBe(true);
    });

    test('rejects empty nickname', () => {
      const result = validation.validateNickname('');
      expect(result.valid).toBe(false);
    });

    test('matches the client maximum of 30 characters', () => {
      expect(validation.validateNickname('a'.repeat(30)).valid).toBe(true);
      expect(validation.validateNickname('a'.repeat(31)).valid).toBe(false);
    });

    // A nickname is rendered inside every other participant's UI, so it must not
    // be able to reorder or hide the text around it.
    test('strips bidi overrides that let a nickname impersonate another name', () => {
      const result = validation.validateNickname('admin\u202Egnp.exe');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('admingnp.exe');
      expect(result.cleaned).not.toMatch(/[\u202A-\u202E]/);
    });

    test('strips zero-width characters used to clone an existing nickname', () => {
      const result = validation.validateNickname('Jo\u200Bhn');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('John');
    });

    test('strips control characters', () => {
      const result = validation.validateNickname('Jo\u0000hn\u0007');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('John');
    });

    // Length is checked after stripping: otherwise a name made only of
    // zero-width characters passed validation and persisted as empty.
    test('rejects a nickname that is empty once stripped', () => {
      expect(validation.validateNickname('\u200B\u200B\u200B').valid).toBe(false);
    });

    test('rejects a nickname that is too long after stripping', () => {
      expect(
        validation.validateNickname(`${'a'.repeat(31)}\u200B`).valid,
      ).toBe(false);
    });
  });

  describe('stripUnsafeDisplayChars', () => {
    test('collapses whitespace exposed by removing zero-width characters', () => {
      expect(validation.stripUnsafeDisplayChars('a\u200B  b')).toBe('a b');
    });

    test('leaves ordinary text untouched', () => {
      expect(validation.stripUnsafeDisplayChars('Привет мир')).toBe('Привет мир');
    });
  });

  describe('validateChatMessage', () => {
    test('accepts valid message', () => {
      const result = validation.validateChatMessage('Hello world');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('Hello world');
    });

    test('rejects empty message', () => {
      const result = validation.validateChatMessage('');
      expect(result.valid).toBe(false);
    });

    test('rejects too long message', () => {
      const result = validation.validateChatMessage('a'.repeat(1001));
      expect(result.valid).toBe(false);
    });

    test('strips HTML tags from message', () => {
      const result = validation.validateChatMessage('<script>alert(1)</script>Hello');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('alert(1)Hello');
    });

    test('strips img onfire XSS', () => {
      const result = validation.validateChatMessage('<img src=x onerror=alert(1)>Hello');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('Hello');
    });

    test('rejects message that is only tags', () => {
      const result = validation.validateChatMessage('<script></script>');
      expect(result.valid).toBe(false);
    });
  });

  describe('validateRoomName', () => {
    test('accepts valid room name', () => {
      const result = validation.validateRoomName('My Room');
      expect(result.valid).toBe(true);
    });

    test('rejects empty room name', () => {
      const result = validation.validateRoomName('');
      expect(result.valid).toBe(false);
    });

    // Every participant sees the room name, so it gets the same treatment.
    test('strips bidi overrides and control characters', () => {
      const result = validation.validateRoomName('Room\u202E\u0000 1');
      expect(result.valid).toBe(true);
      expect(result.cleaned).toBe('Room 1');
    });

    test('rejects a name that is empty once stripped', () => {
      expect(validation.validateRoomName('\u200B\u202E').valid).toBe(false);
    });
  });

  describe('validateTrackUrl', () => {
    test('accepts valid URL', () => {
      const result = validation.validateTrackUrl('http://localhost:4444/media/token/file.mp3');
      expect(result.valid).toBe(true);
    });

    test('rejects invalid URL', () => {
      const result = validation.validateTrackUrl('not-a-url');
      expect(result.valid).toBe(false);
    });

    test('rejects empty URL', () => {
      const result = validation.validateTrackUrl('');
      expect(result.valid).toBe(false);
    });
  });

  describe('validateTrackMetadata', () => {
    test('sanitizes untrusted local metadata', () => {
      expect(validation.validateTrackMetadata('<b>Song</b>\u0000 title').cleaned)
        .toBe('Song  title');
    });

    test('rejects oversized metadata', () => {
      expect(validation.validateTrackMetadata('a'.repeat(201)).valid).toBe(false);
    });
  });
});
