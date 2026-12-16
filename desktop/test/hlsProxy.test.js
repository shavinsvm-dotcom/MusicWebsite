'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  createHlsProxy,
  rewritePlaylist,
  isAllowedTarget,
} = require('../lib/hlsProxy.cjs');

const PLAYLIST_URL = 'https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/playlist.m3u8?expire=123';
const BASE = 'http://127.0.0.1:5555';

test('rewritePlaylist sends every map, key and segment through the proxy', () => {
  const source = [
    '#EXTM3U',
    '#EXT-X-VERSION:7',
    '#EXT-X-MAP:URI="init.mp4?x=1"',
    '#EXT-X-KEY:METHOD=NONE',
    '#EXTINF:10,',
    'seg-1.m4s',
    '#EXTINF:10,',
    'https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/seg-2.m4s?sig=abc',
    '',
  ].join('\n');
  const out = rewritePlaylist(source, PLAYLIST_URL, BASE);
  const lines = out.split('\n');
  assert.equal(lines[0], '#EXTM3U');
  assert.equal(lines[2], `#EXT-X-MAP:URI="${BASE}/sc/seg?u=${encodeURIComponent('https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/init.mp4?x=1')}"`);
  assert.equal(lines[3], '#EXT-X-KEY:METHOD=NONE');
  assert.equal(lines[5], `${BASE}/sc/seg?u=${encodeURIComponent('https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/seg-1.m4s')}`);
  assert.equal(lines[7], `${BASE}/sc/seg?u=${encodeURIComponent('https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/seg-2.m4s?sig=abc')}`);
  assert.equal(out.split('\n').some((line) => line === 'seg-1.m4s'), false, 'no raw segment line remains');
});

test('isAllowedTarget only allows https SoundCloud hosts', () => {
  assert.equal(isAllowedTarget('https://playback.media-streaming.soundcloud.cloud/a/b.m3u8'), true);
  assert.equal(isAllowedTarget('https://cf-media.sndcdn.com/a.mp3'), true);
  assert.equal(isAllowedTarget('https://soundcloud.com/a'), true);
  assert.equal(isAllowedTarget('http://playback.media-streaming.soundcloud.cloud/a/b.m3u8'), false);
  assert.equal(isAllowedTarget('https://example.com/a.mp3'), false);
  assert.equal(isAllowedTarget('https://soundcloud.com.evil.example/a.mp3'), false);
  assert.equal(isAllowedTarget('not a url'), false);
  assert.equal(isAllowedTarget('file:///etc/passwd'), false);
});

test('proxy serves a rewritten playlist and Range-forwarded segments with CORS', async () => {
  const upstreamCalls = [];
  const fetchImpl = async (url, options = {}) => {
    upstreamCalls.push({ url: String(url), headers: options.headers || {} });
    if (String(url).includes('playlist.m3u8')) {
      return new Response('#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:10,\nseg-1.m4s\n', {
        status: 200,
        headers: { 'content-type': 'application/vnd.apple.mpegurl' },
      });
    }
    if (String(url).includes('seg-1.m4s')) {
      return new Response(new Uint8Array(1024), {
        status: 206,
        headers: { 'content-type': 'audio/mp4', 'content-range': 'bytes 0-1023/2048' },
      });
    }
    if (String(url).includes('init.mp4')) {
      return new Response(new Uint8Array(512), { status: 200, headers: { 'content-type': 'audio/mp4' } });
    }
    return new Response('missing', { status: 404 });
  };
  const proxy = createHlsProxy({ fetchImpl });
  const base = await proxy.start();
  try {
    assert.match(base, /^http:\/\/127\.0\.0\.1:\d+$/);
    const playlistResponse = await fetch(proxy.playlistURL(PLAYLIST_URL));
    assert.equal(playlistResponse.status, 200);
    assert.equal(playlistResponse.headers.get('access-control-allow-origin'), '*');
    assert.equal(playlistResponse.headers.get('content-type'), 'application/vnd.apple.mpegurl');
    const body = await playlistResponse.text();
    const segmentLine = body.split('\n').find((line) => line && !line.startsWith('#'));
    assert.ok(segmentLine.startsWith(`${base}/sc/seg?u=`));
    assert.ok(body.includes(`#EXT-X-MAP:URI="${base}/sc/seg?u=`));

    const segmentResponse = await fetch(segmentLine, { headers: { Range: 'bytes=0-1023' } });
    assert.equal(segmentResponse.status, 206);
    assert.equal(segmentResponse.headers.get('access-control-allow-origin'), '*');
    assert.equal(segmentResponse.headers.get('content-range'), 'bytes 0-1023/2048');
    assert.equal(segmentResponse.headers.get('content-type'), 'audio/mp4');
    assert.equal((await segmentResponse.arrayBuffer()).byteLength, 1024);

    const segmentCall = upstreamCalls.find((call) => call.url.includes('seg-1.m4s'));
    assert.equal(segmentCall.headers.Range, 'bytes=0-1023');
    assert.equal(segmentCall.url, 'https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/seg-1.m4s');

    const preflight = await fetch(`${base}/sc/seg?u=${encodeURIComponent('https://playback.media-streaming.soundcloud.cloud/a.m4s')}`, { method: 'OPTIONS' });
    assert.equal(preflight.status, 204);
    assert.equal(preflight.headers.get('access-control-allow-origin'), '*');
    assert.match(preflight.headers.get('access-control-allow-headers') || '', /Range/);

    const countBefore = upstreamCalls.length;
    const blocked = await fetch(`${base}/sc/seg?u=${encodeURIComponent('https://example.com/x')}`);
    assert.equal(blocked.status, 400);
    assert.equal(upstreamCalls.length, countBefore, 'blocked host never reaches the network');

    const badMethod = await fetch(`${base}/sc/seg`, { method: 'POST' });
    assert.equal(badMethod.status, 405);

    const missingTarget = await fetch(`${base}/sc/seg`);
    assert.equal(missingTarget.status, 400);

    const unknownPath = await fetch(`${base}/other?u=${encodeURIComponent('https://soundcloud.com/a')}`);
    assert.equal(unknownPath.status, 404);
  } finally {
    await proxy.close();
  }
});

test('proxy reports upstream failures as readable errors', async () => {
  const fetchImpl = async (url) => {
    if (String(url).includes('playlist.m3u8')) return new Response('gone', { status: 404 });
    throw Object.assign(new Error('network down'), { name: 'FetchError' });
  };
  const proxy = createHlsProxy({ fetchImpl });
  const base = await proxy.start();
  try {
    const playlist = await fetch(proxy.playlistURL(PLAYLIST_URL));
    assert.equal(playlist.status, 404);
    assert.match(await playlist.text(), /HTTP 404/);

    const segment = await fetch(`${base}/sc/seg?u=${encodeURIComponent('https://cf-media.sndcdn.com/a.mp3')}`);
    assert.equal(segment.status, 502);
    assert.match(await segment.text(), /could not be reached/);
  } finally {
    await proxy.close();
  }
});
