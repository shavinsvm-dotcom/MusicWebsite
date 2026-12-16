'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  RecordingProfile,
  rank,
  isSameRecording,
  evaluate,
  findCatalogMatch,
  artistNames,
} = require('../lib/trackMatching.cjs');

const SC_GOOD = {
  trackId: 'sc:1',
  source: 'soundcloud',
  providerTrackID: 'sc:1',
  title: 'One More Time',
  artist: 'Daft Punk',
  duration: 322.6,
};
const SC_MEDLEY = {
  trackId: 'sc:2',
  source: 'soundcloud',
  providerTrackID: 'sc:2',
  title: 'Human After All / Together / One More Time / Music Sounds Better with You',
  artist: 'Daft Punk',
  duration: 599,
};
const SC_EDIT = {
  trackId: 'sc:3',
  source: 'soundcloud',
  providerTrackID: 'sc:3',
  title: 'Daft Punk - One More Time (Valmer Edit) [HZRX]',
  artist: 'HOUZ',
  duration: 313.8,
};

test('artistNames splits featured credits but not "Daft"', () => {
  assert.deepEqual(artistNames('Daft Punk'), ['Daft Punk']);
  assert.deepEqual(artistNames('Daft Punk feat. Pharrell Williams'), ['Daft Punk', 'Pharrell Williams']);
  assert.deepEqual(artistNames('A & B, C'), ['A', 'B', 'C']);
});

test('RecordingProfile keeps the full cleaned title', () => {
  const profile = new RecordingProfile('Daft Punk One More Time', ['Daft Punk'], 321);
  assert.equal(profile.baseTitle, 'daft punk one more time');
  assert.equal(profile.primaryArtist, 'Daft Punk');
  assert.deepEqual([...profile.versionTags], []);
});

test('rank and evaluate accept a confident SoundCloud match', () => {
  const profile = new RecordingProfile('Daft Punk One More Time', ['Daft Punk'], 321);
  const ranked = rank(profile, SC_GOOD);
  assert.equal(ranked.artistExact, true);
  assert.equal(ranked.versionMatches, true);
  assert.ok(ranked.bestTitleRatio >= 70);
  assert.ok(ranked.delta < 3);
  const decision = evaluate(profile, [SC_MEDLEY, SC_GOOD]);
  assert.equal(decision.status, 'match');
  assert.equal(decision.track.trackId, 'sc:1');
  assert.ok(decision.score >= 85);
});

test('evaluate rejects duration mismatch', () => {
  const profile = new RecordingProfile('Daft Punk One More Time', ['Daft Punk'], 321);
  const longVersion = { ...SC_GOOD, duration: 480 };
  const decision = evaluate(profile, [longVersion]);
  assert.equal(decision.status, 'rejected');
  assert.equal(decision.reason, 'duration_mismatch');
});

test('evaluate rejects an unasked version tag', () => {
  const profile = new RecordingProfile('Daft Punk One More Time', ['Daft Punk'], 321);
  const remix = { ...SC_GOOD, title: 'One More Time (Remix)', duration: 322 };
  const decision = evaluate(profile, [remix]);
  assert.equal(decision.status, 'rejected');
  assert.notEqual(decision.reason, 'no_catalog_candidates');
});

test('isSameRecording recognises the same recording and ignores edits', () => {
  const profile = new RecordingProfile('One More Time', ['Daft Punk'], 321);
  assert.equal(isSameRecording(profile, SC_GOOD), true);
  assert.equal(isSameRecording(profile, SC_MEDLEY), false);
  assert.equal(isSameRecording(profile, SC_EDIT), false);
});

test('findCatalogMatch searches and returns the confirmed match', async () => {
  const queries = [];
  const match = await findCatalogMatch({
    title: 'One More Time',
    artist: 'Daft Punk',
    duration: 321,
    search: async (query) => {
      queries.push(query);
      return [SC_MEDLEY, SC_GOOD];
    },
  });
  assert.equal(match?.trackId, 'sc:1');
  assert.ok(queries.length >= 1);
  assert.match(queries[0], /Daft Punk/);
});

test('findCatalogMatch returns null when nothing matches', async () => {
  const match = await findCatalogMatch({
    title: 'Zxqv Plorb Quux',
    artist: 'Nobody Known',
    duration: 123,
    search: async () => [SC_MEDLEY, SC_EDIT],
  });
  assert.equal(match, null);
});
