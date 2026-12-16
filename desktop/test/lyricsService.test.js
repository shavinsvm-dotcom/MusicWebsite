import test from 'node:test';
import assert from 'node:assert/strict';

import {
  findLyrics,
  searchLyrics,
  recordSyncLevel,
  matchesTrackMetadata,
  hasAlternateVersionMismatch,
  timestampsFit,
  isAcceptable,
  recordToStoredLyrics,
  storedDocument,
  SYNC_LEVEL,
  LyricsServiceError,
  LRCLIB_USER_AGENT,
} from '../src/js/lyricsService.js';

const TRACK = {
  trackId: 'yt:test',
  title: 'Midnight City',
  artist: 'M83',
  album: 'Hurry Up, We’re Dreaming',
  duration: 240,
};

function wordFile({ start = 10000, end = 220000 } = {}) {
  const lines = [];
  for (let i = 0; i < 6; i++) {
    const lineStart = start + i * ((end - start) / 6);
    const lineEnd = lineStart + ((end - start) / 6) - 500;
    lines.push(`  - start_ms: ${Math.round(lineStart)}
    end_ms: ${Math.round(lineEnd)}
    text: "Line ${i + 1}"
    words:
      - text: "Line "
        start_ms: ${Math.round(lineStart)}
        end_ms: ${Math.round(lineStart + 400)}
      - text: "${i + 1}"
        start_ms: ${Math.round(lineStart + 400)}
        end_ms: ${Math.round(lineEnd)}`);
  }
  return `version: 1\nlines:\n${lines.join('\n')}\n`;
}

function lrclibRecord(overrides = {}) {
  return {
    id: 1,
    name: 'Midnight City',
    trackName: 'Midnight City',
    artistName: 'M83',
    albumName: 'Hurry Up, We’re Dreaming',
    duration: 240,
    instrumental: false,
    plainLyrics: 'Waiting in a car...',
    syncedLyrics: '[00:10.00] Waiting in a car\n[00:15.00] Waiting for a ride in the dark\n[01:00.00] The night city grows\n[02:00.00] Look and see her eyes',
    lyricsfile: null,
    ...overrides,
  };
}

test('recordSyncLevel ranks plain, line and word sync', () => {
  assert.equal(recordSyncLevel(lrclibRecord({ syncedLyrics: null })), SYNC_LEVEL.plain);
  assert.equal(recordSyncLevel(lrclibRecord()), SYNC_LEVEL.lineSynced);
  assert.equal(recordSyncLevel(lrclibRecord({ lyricsfile: wordFile() })), SYNC_LEVEL.wordSynced);
  assert.equal(recordSyncLevel(lrclibRecord({ instrumental: true, syncedLyrics: null, plainLyrics: null })), SYNC_LEVEL.none);
});

test('metadata and alternate-version checks reject wrong records', () => {
  assert.equal(matchesTrackMetadata(lrclibRecord(), TRACK), true);
  assert.equal(matchesTrackMetadata(lrclibRecord({ trackName: 'Completely Different' }), TRACK), false);
  assert.equal(matchesTrackMetadata(lrclibRecord({ artistName: 'Another Band' }), TRACK), false);
  assert.equal(hasAlternateVersionMismatch(lrclibRecord({ trackName: 'Midnight City (Live)' }), TRACK), true);
  assert.equal(hasAlternateVersionMismatch(lrclibRecord({ trackName: 'Midnight City (Remaster)' }), { ...TRACK, title: 'Midnight City (Remaster)' }), false);
  assert.equal(hasAlternateVersionMismatch(lrclibRecord(), TRACK), false);
});

test('timestampsFit accepts a full cover and rejects partial or wild files', () => {
  assert.equal(timestampsFit(lrclibRecord({ syncedLyrics: '[00:10.00] A\n[03:30.00] B' }), 240), true);
  // Ends far too early in the song.
  assert.equal(timestampsFit(lrclibRecord({ syncedLyrics: '[00:10.00] A\n[00:40.00] B' }), 240), false);
  // Starts after the intro tolerance.
  assert.equal(timestampsFit(lrclibRecord({ syncedLyrics: '[02:30.00] A\n[03:50.00] B' }), 240), false);
  // Word file beyond the track duration.
  assert.equal(timestampsFit(lrclibRecord({ lyricsfile: wordFile({ start: 10000, end: 300000 }) }), 240), false);
  // Word file fits.
  assert.equal(timestampsFit(lrclibRecord({ lyricsfile: wordFile() }), 240), true);
});

test('isAcceptable rejects wrong duration and accepts a close match', () => {
  assert.equal(isAcceptable(lrclibRecord(), TRACK, 240), true);
  assert.equal(isAcceptable(lrclibRecord({ duration: 190 }), TRACK, 240), false);
  assert.equal(isAcceptable(lrclibRecord(), { ...TRACK, title: 'Other Song' }, 240), false);
});

test('findLyrics prefers a word-synced record over a plain exact match', async () => {
  const wordRecord = lrclibRecord({ id: 2, syncedLyrics: null, plainLyrics: null, lyricsfile: wordFile() });
  const plainRecord = lrclibRecord({ id: 1, syncedLyrics: null, plainLyrics: 'Waiting in a car' });
  const requests = [];
  const transport = async (request) => {
    requests.push(request);
    const url = new URL(request.url);
    assert.equal(request.headers['User-Agent'], LRCLIB_USER_AGENT);
    if (url.pathname === '/api/get') {
      return { status: 200, bodyText: JSON.stringify(plainRecord) };
    }
    if (url.pathname === '/api/search') {
      return { status: 200, bodyText: JSON.stringify([plainRecord, wordRecord]) };
    }
    return { status: 404, bodyText: '' };
  };

  const result = await findLyrics(TRACK, { audioDuration: 241, transport });
  assert.equal(result.id, 2);
  assert.equal(recordSyncLevel(result), SYNC_LEVEL.wordSynced);
  const stored = recordToStoredLyrics(result, 'automatic');
  assert.equal(stored.source, 'automatic');
  assert.equal(stored.syncLevel, SYNC_LEVEL.wordSynced);
  assert.equal(storedDocument(stored).isWordSynced, true);
  assert.ok(requests.some((request) => request.url.includes('/api/get')));
  assert.ok(requests.some((request) => request.url.includes('/api/search')));
});

test('findLyrics rejects a live version when the track is the studio song', async () => {
  const live = lrclibRecord({ id: 5, trackName: 'Midnight City (Live)', lyricsfile: null });
  const transport = async (request) => {
    const url = new URL(request.url);
    if (url.pathname === '/api/get') return { status: 404, bodyText: '' };
    return { status: 200, bodyText: JSON.stringify([live]) };
  };
  const result = await findLyrics(TRACK, { audioDuration: 240, transport });
  assert.equal(result, null);
});

test('searchLyrics falls back to the broad query when the first search is empty', async () => {
  const urls = [];
  const transport = async (request) => {
    urls.push(new URL(request.url));
    if (urls.length === 1) return { status: 200, bodyText: '[]' };
    return { status: 200, bodyText: JSON.stringify([lrclibRecord()]) };
  };
  const results = await searchLyrics('Midnight City', 'M83', transport);
  assert.equal(results.length, 1);
  assert.equal(urls.length, 2);
  assert.equal(urls[0].searchParams.get('track_name'), 'Midnight City');
  assert.equal(urls[1].searchParams.get('q'), 'Midnight City M83');
});

test('searchLyrics surfaces friendly errors for rate limits and empty titles', async () => {
  await assert.rejects(searchLyrics('', 'M83', async () => ({ status: 200, bodyText: '[]' })), (error) => {
    assert.ok(error instanceof LyricsServiceError);
    assert.equal(error.code, 'emptyQuery');
    return true;
  });
  await assert.rejects(searchLyrics('Song', 'Artist', async () => ({ status: 429, bodyText: '' })), /busy right now/);
  await assert.rejects(searchLyrics('Song', 'Artist', async () => ({ status: 500, bodyText: '' })), /temporarily unavailable/);
  await assert.rejects(searchLyrics('Song', 'Artist', async () => ({ status: 0, bodyText: '' })), /Couldn’t reach the lyrics service/);
});
