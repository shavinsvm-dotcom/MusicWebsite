'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  relevance,
  isRelevant,
  dedupeRepeatedRecordings,
  isOriginalUpload,
  soundCloudHitScore,
  merge,
} = require('../lib/searchMerge.cjs');

const QUERY = 'Daft Punk One More Time';

function ytTrack(id, title, duration = 321) {
  return {
    trackId: `yt:${id}`,
    source: 'youtube',
    providerTrackID: `yt:${id}`,
    title,
    artist: 'Daft Punk',
    duration,
    verified: true,
  };
}

function hit(track, extra = {}) {
  return {
    track: {
      trackId: `sc:${track.id}`,
      source: 'soundcloud',
      providerTrackID: `sc:${track.id}`,
      ...track,
    },
    uploader: track.uploader || 'Daft Punk',
    publisherArtist: track.publisherArtist ?? null,
    plays: track.plays || 0,
    ...extra,
  };
}

const HIT_ORIGINAL = hit({
  id: 1,
  title: 'One More Time',
  artist: 'Daft Punk',
  duration: 322.6,
  uploader: 'Daft Punk',
  publisherArtist: 'Daft Punk',
  plays: 4111055,
});
const HIT_EDIT = hit({
  id: 2,
  title: 'One More Time (Valmer Edit)',
  artist: 'Daft Punk',
  duration: 313,
  uploader: 'HOUZ',
  publisherArtist: null,
  plays: 311317,
});
const HIT_MEDLEY = hit({
  id: 3,
  title: 'Human After All / Together / One More Time / Music Sounds Better with You',
  artist: 'Daft Punk',
  duration: 599,
  uploader: 'Daft Punk',
  publisherArtist: 'Daft Punk',
  plays: 800000,
});

test('relevance prefers the exact title and penalises unasked edits', () => {
  const exact = ytTrack('official', 'One More Time');
  const radioEdit = ytTrack('edit', 'One More Time (Radio Edit)', 236);
  assert.ok(relevance(QUERY, exact, 0) > relevance(QUERY, radioEdit, 0));
  assert.ok(relevance(QUERY, exact, 0) > relevance(QUERY, HIT_EDIT.track, 0));
});

test('isRelevant and isOriginalUpload', () => {
  assert.equal(isRelevant(QUERY, HIT_ORIGINAL.track), true);
  assert.equal(isRelevant('Daft Punk One More Time', ytTrack('x', 'Around the World')), false);
  assert.equal(isOriginalUpload(HIT_ORIGINAL), true);
  assert.equal(isOriginalUpload(HIT_EDIT), false);
  assert.ok(soundCloudHitScore(QUERY, HIT_ORIGINAL, 0) > soundCloudHitScore(QUERY, HIT_EDIT, 0));
});

test('merge folds the SoundCloud twin into YouTube and ranks the exact YouTube row first', () => {
  const radioEdit = ytTrack('edit', 'One More Time (Radio Edit)', 236);
  const official = ytTrack('official', 'One More Time');
  const merged = merge(QUERY, [radioEdit, official], [HIT_EDIT, HIT_ORIGINAL]);
  const ids = merged.map((track) => track.trackId);
  assert.equal(ids[0], 'yt:official', 'official YouTube row ranks first');
  assert.equal(ids.includes('sc:1'), false, 'the SoundCloud original is folded into its YouTube twin');
  assert.equal(new Set(ids).size, ids.length);
  // The SoundCloud edit is a distinct version and stays in the list.
  assert.deepEqual(ids, ['yt:official', 'sc:2', 'yt:edit']);
});

test('merge keeps distinct SoundCloud recordings when YouTube has no such row', () => {
  const merged = merge(QUERY, [], [HIT_EDIT, HIT_ORIGINAL]);
  assert.equal(merged.length, 2);
  assert.equal(merged[0].trackId, 'sc:1');
  assert.equal(merged[1].trackId, 'sc:2');
});

test('merge returns the YouTube list unchanged when there are no SoundCloud hits', () => {
  const youtube = [ytTrack('a', 'One More Time')];
  assert.deepEqual(merge(QUERY, youtube, []), youtube);
});

test('dedupeRepeatedRecordings drops a second copy of the same recording', () => {
  const a = ytTrack('a', 'One More Time', 321);
  const b = { ...ytTrack('b', 'One More Time', 322), trackId: 'yt:b', providerTrackID: 'yt:b' };
  const c = ytTrack('c', 'One More Time (Live)', 400);
  const kept = dedupeRepeatedRecordings([a, b, c]);
  assert.deepEqual(kept.map((track) => track.trackId), ['yt:a', 'yt:c']);
});
