import test from 'node:test';
import assert from 'node:assert/strict';

import {
  searchTokens,
  matchesQuery,
  rankTitle,
  sortTracks,
  albumGroups,
  artistGroups,
  artistMatches,
  coverGradient,
} from '../src/js/library.js';

test('library search tokenizes and requires every token', () => {
  const tokens = searchTokens('Bad Habits');
  assert.deepEqual(tokens, ['bad', 'habits']);
  assert.equal(matchesQuery(tokens, ['Bad Habits', 'Ed Sheeran', '=']), true);
  assert.equal(matchesQuery(searchTokens('ed bad'), ['Bad Habits', 'Ed Sheeran']), true);
  assert.equal(matchesQuery(searchTokens('ed nope'), ['Bad Habits', 'Ed Sheeran']), false);
  assert.equal(matchesQuery([], ['anything']), false);
  assert.equal(rankTitle('Bad Habits', 'bad'), 1);
  assert.equal(rankTitle('Bad Habits', 'habits'), 2);
  assert.equal(rankTitle('Bad Habits', 'habits deluxe'), 3);
});

test('sortTracks supports title, recently added and most played', () => {
  const tracks = [
    { trackId: 'a', title: 'Zebra', artist: 'Beta', album: 'Two', duration: 100, savedAt: '2026-01-01T00:00:00Z' },
    { trackId: 'b', title: 'Apple', artist: 'Alpha', album: 'One', duration: 100, savedAt: '2026-03-01T00:00:00Z' },
    { trackId: 'c', title: 'Mango', artist: 'Gamma', album: 'One', duration: 100, savedAt: '2026-02-01T00:00:00Z' },
  ];
  assert.deepEqual(sortTracks(tracks, 'title').map((t) => t.trackId), ['b', 'c', 'a']);
  assert.deepEqual(sortTracks(tracks, 'recentlyAdded').map((t) => t.trackId), ['b', 'c', 'a']);
  assert.deepEqual(sortTracks(tracks, 'mostPlayed', { a: 5, b: 1, c: 3 }).map((t) => t.trackId), ['a', 'c', 'b']);
  assert.deepEqual(sortTracks(tracks, 'album').map((t) => t.trackId), ['b', 'c', 'a']);
});

test('albumGroups uses Singles for empty album names', () => {
  const groups = albumGroups([
    { title: 'A', artist: 'Art', album: 'Discovery', artworkURL: 'x' },
    { title: 'B', artist: 'Art', album: 'Discovery' },
    { title: 'C', artist: 'Art', album: '' },
  ]);
  assert.equal(groups.length, 2);
  const discovery = groups.find((group) => group.title === 'Discovery');
  assert.equal(discovery.tracks.length, 2);
  assert.equal(discovery.artworkURL, 'x');
  assert.ok(groups.some((group) => group.title === 'Singles'));
});

test('artistGroups folds featured credits but keeps normal collaborations', () => {
  const groups = artistGroups([
    { title: '1', artist: 'Daft Punk', artworkURL: null },
    { title: '2', artist: 'Daft Punk feat. Pharrell Williams' },
    { title: '3', artist: 'Tyler, The Creator' },
    { title: '4', artist: 'Unknown artist' },
    { title: '5', artist: 'Pharrell Williams' },
  ]);
  const names = groups.map((group) => group.name);
  assert.ok(names.includes('Daft Punk'));
  assert.ok(names.includes('Tyler, The Creator'));
  assert.ok(!names.includes('Unknown artist'));
  assert.equal(groups.find((group) => group.name === 'Daft Punk').count, 2);
  assert.equal(artistMatches('Daft Punk feat. Pharrell Williams', 'Daft Punk'), true);
  assert.equal(artistMatches('Tyler, The Creator', 'Tyler'), true);
  assert.equal(artistMatches('Tyler, The Creator', 'Someone Else'), false);
});

test('coverGradient is deterministic for a seed', () => {
  const a = coverGradient('HelloArtist');
  const b = coverGradient('HelloArtist');
  assert.deepEqual(a, b);
  assert.equal(a.letter, 'H');
  const other = coverGradient('SomethingElse');
  assert.notEqual(a.from, other.from);
});
