import test from 'node:test';
import assert from 'node:assert/strict';

import {
  LiltApi,
  LiltApiError,
  API_BASE,
  API_ORIGIN,
  playbackUrl,
  normalizeTrack,
  normalizePlaylist,
} from '../src/js/api.js';

function mockTransport(handler) {
  const calls = [];
  const transport = async (request) => {
    calls.push(request);
    return handler(request);
  };
  transport.calls = calls;
  return transport;
}

test('playbackUrl resolves token paths against /v1', () => {
  assert.equal(playbackUrl('/v1/play/abc', API_BASE, API_ORIGIN), `${API_ORIGIN}/v1/play/abc`);
  assert.equal(playbackUrl('play/abc', API_BASE, API_ORIGIN), `${API_BASE}/play/abc`);
  assert.equal(playbackUrl('/play/abc', API_BASE, API_ORIGIN), `${API_BASE}/play/abc`);
  assert.equal(playbackUrl('https://cdn.example/stream.m4a', API_BASE, API_ORIGIN), 'https://cdn.example/stream.m4a');
  assert.equal(playbackUrl('', API_BASE, API_ORIGIN), '');
});

test('request sends bearer key and parses JSON', async () => {
  const transport = mockTransport(() => ({
    status: 200,
    bodyText: JSON.stringify({ appId: 'app_1', keyId: 'key_1', name: 'Shavin PC', scopes: ['read'], rateLimitPerMinute: 120 }),
  }));
  const api = new LiltApi({ transport, getKey: () => 'lk_test' });
  const info = await api.app();
  assert.equal(info.name, 'Shavin PC');
  assert.equal(transport.calls.length, 1);
  assert.equal(transport.calls[0].headers.Authorization, 'Bearer lk_test');
  assert.equal(transport.calls[0].url, `${API_BASE}/app`);
});

test('request maps API errors to readable messages', async () => {
  const transport = mockTransport(() => ({
    status: 401,
    bodyText: JSON.stringify({ error: { code: 'invalid_key', message: 'That API key is not valid.', requestId: 'r1' } }),
  }));
  const api = new LiltApi({ transport, getKey: () => 'bad' });
  await assert.rejects(api.app(), (error) => {
    assert.ok(error instanceof LiltApiError);
    assert.equal(error.code, 'invalid_key');
    assert.equal(error.status, 401);
    assert.equal(error.message, 'That API key is not valid.');
    return true;
  });
});

test('request maps rate limits, server errors and network failures', async () => {
  const rateLimited = new LiltApi({ transport: mockTransport(() => ({ status: 429, bodyText: '' })), getKey: () => 'k' });
  await assert.rejects(rateLimited.app(), /busy right now/);

  const server = new LiltApi({ transport: mockTransport(() => ({ status: 503, bodyText: 'oops' })), getKey: () => 'k' });
  await assert.rejects(server.app(), /temporarily unavailable \(HTTP 503\)/);

  const offline = new LiltApi({ transport: async () => { throw new Error('offline'); }, getKey: () => 'k' });
  await assert.rejects(offline.app(), /Could not reach the Lilt API/);

  const timedOut = new LiltApi({ transport: mockTransport(() => ({ status: 0, error: 'The request timed out.', bodyText: '' })), getKey: () => 'k' });
  await assert.rejects(timedOut.app(), /did not answer in time/);
});

test('request handles 204 and unreadable bodies', async () => {
  const api = new LiltApi({ transport: mockTransport(() => ({ status: 204, bodyText: '' })), getKey: () => 'k' });
  assert.equal(await api.removeTrack('yt:1'), null);

  const broken = new LiltApi({ transport: mockTransport(() => ({ status: 200, bodyText: 'not json' })), getKey: () => 'k' });
  await assert.rejects(broken.app(), /unreadable response/);
});

test('search normalizes tracks and collections', async () => {
  const transport = mockTransport((request) => {
    assert.match(request.url, /\/search\?q=Daft\+Punk&type=all&provider=all&limit=20$/);
    return {
      status: 200,
      bodyText: JSON.stringify({
        query: 'Daft Punk',
        tracks: [{ trackId: 'yt:abc', title: 'One More Time', artist: 'Daft Punk', album: 'Discovery', duration: 320, verified: true }],
        albums: [{ browseId: 'MPRE1', kind: 'album', title: 'Discovery', subtitle: 'Daft Punk', artworkURL: 'https://img/1.jpg', tracks: [] }],
        artists: [{ browseId: 'UC1', kind: 'artist', title: 'Daft Punk', subtitle: '1M listeners' }],
        playlists: [],
      }),
    };
  });
  const api = new LiltApi({ transport, getKey: () => 'k' });
  const result = await api.search({ q: 'Daft Punk' });
  assert.equal(result.tracks.length, 1);
  assert.equal(result.tracks[0].trackId, 'yt:abc');
  assert.equal(result.tracks[0].verified, true);
  assert.equal(result.albums[0].browseId, 'MPRE1');
  assert.equal(result.artists[0].subtitle, '1M listeners');
});

test('library normalizes saved rows and playlists keep order', async () => {
  const transport = mockTransport(() => ({
    status: 200,
    bodyText: JSON.stringify({
      userId: 'u1',
      nextCursor: null,
      items: [
        { trackId: 'yt:1', track: { trackId: 'yt:1', title: 'Song', artist: 'Artist', duration: 120 }, savedAt: '2026-01-01T00:00:00Z', favorite: true },
        { trackId: 'yt:2', track: { trackId: 'yt:2', title: 'Gone', artist: 'X' }, deleted: true },
      ],
    }),
  }));
  const api = new LiltApi({ transport, getKey: () => 'k' });
  const page = await api.library({});
  assert.equal(page.items.length, 2);
  assert.equal(page.items[0].favorite, true);
  assert.equal(page.items[1].deleted, true);
  assert.equal(page.items[0].track.title, 'Song');

  const playlist = normalizePlaylist({
    id: 'p1',
    name: 'Mix',
    items: [
      { position: 1, trackId: 'yt:b', track: { trackId: 'yt:b', title: 'B' } },
      { position: 0, trackId: 'yt:a', track: { trackId: 'yt:a', title: 'A' } },
    ],
  });
  assert.equal(playlist.items.length, 2);
  assert.equal(playlist.items[0].track.title, 'B');
});

test('play mints a short-lived playback URL', async () => {
  const transport = mockTransport((request) => {
    assert.equal(request.method, 'POST');
    assert.equal(request.url, `${API_BASE}/play`);
    assert.deepEqual(JSON.parse(request.body), { trackId: 'yt:123', ttlSeconds: 900 });
    return { status: 201, bodyText: JSON.stringify({ trackId: 'yt:123', path: '/v1/play/tok123', expiresIn: 900 }) };
  });
  const api = new LiltApi({ transport, getKey: () => 'k' });
  const token = await api.play('yt:123');
  assert.equal(token.url, `${API_ORIGIN}/v1/play/tok123`);
  assert.equal(token.expiresIn, 900);
});

test('normalizeTrack tolerates missing optional fields', () => {
  const track = normalizeTrack({ trackId: 'sc:42', title: 'Cloud', artist: 'Someone' });
  assert.equal(track.source, 'soundcloud');
  assert.equal(track.album, '');
  assert.equal(track.duration, 0);
  assert.equal(track.artworkURL, null);
  assert.equal(track.playable, true);
  assert.equal(normalizeTrack(null), null);
});
