const path = require('path');

const { probeAudioFile, validateProbePayload } = require('../media_probe');

function wavPayload({
  duration = '1.25',
  codec = 'pcm_u8',
  extraStreams = [],
} = {}) {
  return {
    streams: [
      { index: 0, codec_type: 'audio', codec_name: codec, duration },
      ...extraStreams,
    ],
    format: { format_name: 'wav', duration },
  };
}

describe('Room audio probe', () => {
  test('accepts one supported audio stream and reports its duration', () => {
    expect(validateProbePayload(wavPayload(), '.wav', 10_000)).toEqual({
      codec: 'pcm_u8',
      durationMs: 1250,
    });
  });

  test('allows embedded artwork but rejects a real extra video stream', () => {
    const artwork = {
      index: 1,
      codec_type: 'video',
      codec_name: 'mjpeg',
      disposition: { attached_pic: 1 },
    };
    expect(
      validateProbePayload(
        wavPayload({ extraStreams: [artwork] }),
        '.wav',
        10_000,
      ),
    ).toMatchObject({ codec: 'pcm_u8' });

    const video = { ...artwork, disposition: { attached_pic: 0 } };
    expect(() => validateProbePayload(
      wavPayload({ extraStreams: [video] }),
      '.wav',
      10_000,
    )).toThrow(expect.objectContaining({ code: 'upload_audio_invalid' }));
  });

  test('rejects unsupported codecs and unbounded or empty duration', () => {
    for (const payload of [
      wavPayload({ codec: 'aac' }),
      wavPayload({ duration: '0' }),
      wavPayload({ duration: '999' }),
    ]) {
      expect(() => validateProbePayload(payload, '.wav', 10_000))
        .toThrow(expect.objectContaining({ code: 'upload_audio_invalid' }));
    }
  });

  test('runs ffprobe without a shell and with bounded analysis', async () => {
    const processRunner = jest.fn().mockResolvedValue({
      stdout: JSON.stringify(wavPayload()),
      stderr: '',
    });
    await expect(probeAudioFile('track.wav', '.wav', {
      ffprobePath: 'test-ffprobe',
      timeoutMs: 1234,
      maxDurationMs: 10_000,
      processRunner,
    })).resolves.toMatchObject({ codec: 'pcm_u8', durationMs: 1250 });

    const [executable, args, options] = processRunner.mock.calls[0];
    expect(executable).toBe('test-ffprobe');
    expect(args).toEqual(expect.arrayContaining([
      '-probesize', '5242880', '-analyzeduration', '5000000',
    ]));
    expect(args.at(-1)).toBe(path.resolve('track.wav'));
    expect(options).toMatchObject({ timeoutMs: 1234, maxCaptureBytes: 64 * 1024 });
  });

  test('fails closed when ffprobe is missing or rejects the file', async () => {
    const missing = Object.assign(new Error('missing'), { code: 'catalog_tool_missing' });
    await expect(probeAudioFile('track.wav', '.wav', {
      processRunner: jest.fn().mockRejectedValue(missing),
    })).rejects.toMatchObject({ code: 'upload_probe_unavailable', status: 503 });

    await expect(probeAudioFile('track.wav', '.wav', {
      processRunner: jest.fn().mockRejectedValue(new Error('decode failed')),
    })).rejects.toMatchObject({ code: 'upload_audio_invalid', status: 400 });
  });
});
