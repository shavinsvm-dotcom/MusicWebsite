'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  normalizeWords,
  normalizeTrackString,
  normalizeSearchText,
  stripJunk,
  cleanSearchTitle,
  cleanBaseTitle,
  versionTags,
  compareVersionTags,
  parseArtistAndTitle,
  cleanSoundCloudMetadata,
  artistsMatch,
  tokenSortRatio,
  tokenSetRatio,
  parsePlayCount,
  abbreviatedCount,
  parseMonthlyListenersCount,
  isVerifiedArtist,
  queryTokens,
  isJunkVideo,
  matchesQueryWell,
  titleParts,
  overlap,
} = require('../lib/searchText.cjs');

test('normalisation and junk stripping', () => {
  assert.equal(normalizeWords('  Daft-Punk!! 2001 '), 'daft punk 2001');
  assert.equal(normalizeTrackString('Song.MP3'), 'song');
  assert.equal(normalizeSearchText('Don’t Stop!'), 'don t stopi');
  assert.equal(stripJunk('Song (Official Video) [HD]'), 'Song');
  assert.equal(stripJunk('Artist - Song @somebody'), 'Artist - Song');
  assert.equal(cleanSearchTitle('Song (Official Audio) [4K]'), 'Song');
});

test('cleanBaseTitle removes feat credits without eating "Daft"', () => {
  assert.equal(cleanBaseTitle('Daft Punk One More Time'), 'daft punk one more time');
  assert.equal(cleanBaseTitle('One More Time (Radio Edit)'), 'one more time');
  assert.equal(cleanBaseTitle('Song (feat. Artist)'), 'song');
  assert.equal(cleanBaseTitle('Song feat. Artist'), 'song');
  assert.equal(cleanBaseTitle('Daft Punk - Get Lucky (feat. Pharrell Williams)'), 'daft punk get lucky');
});

test('version tags', () => {
  assert.deepEqual([...versionTags('One More Time (Radio Edit)')], ['edit']);
  assert.deepEqual([...versionTags('One More Time (Remix)')], ['remix']);
  assert.deepEqual([...versionTags('One More Time - sped up')], ['sped_up']);
  assert.deepEqual([...versionTags('One More Time')], []);
  assert.deepEqual([...versionTags('Песня (ремикс)')], ['remix']);
  assert.deepEqual(compareVersionTags(new Set(), new Set()), { matches: true, penalty: 0, bonus: 5 });
  assert.equal(compareVersionTags(new Set(['remix']), new Set(['edit'])).matches, false);
  assert.equal(compareVersionTags(new Set(['remix']), new Set(['remix'])).matches, true);
});

test('artist and title parsing', () => {
  assert.deepEqual(parseArtistAndTitle('Daft Punk - One More Time'), { artist: 'Daft Punk', title: 'One More Time' });
  assert.deepEqual(parseArtistAndTitle('One More Time'), { artist: null, title: 'One More Time' });
  assert.deepEqual(titleParts('A - B: C'), ['A', 'B', 'C']);
  const meta = cleanSoundCloudMetadata('One More Time', 'Daft Punk');
  assert.equal(meta.artist, 'Daft Punk');
  assert.equal(meta.title, 'One More Time');
  assert.equal(meta.cleanTitle, 'one more time');
  assert.equal(meta.searchQuery, 'Daft Punk One More Time');
});

test('artist matching handles aliases, cyrillic and substrings', () => {
  assert.equal(artistsMatch('Daft Punk', 'daft punk'), true);
  assert.equal(artistsMatch('Daft Punk', 'Daft Punk, Pharrell Williams'), true);
  assert.equal(artistsMatch('Виктор Цой', 'Кино'), true);
  assert.equal(artistsMatch('Кино', 'kino'), true);
  assert.equal(artistsMatch('Кино', 'Daft Punk'), false);
  assert.equal(artistsMatch('Daft Punk', 'The Weeknd'), false);
});

test('similarity ratios and overlap', () => {
  assert.equal(tokenSortRatio('One More Time', 'Time More One'), 100);
  assert.equal(tokenSortRatio('One More Time', 'One More Time (Live)') < 100, true);
  assert.equal(tokenSetRatio('One More Time', 'One More Time Live'), 85);
  assert.equal(overlap('One More Time', 'One More Time'), 1);
  assert.equal(overlap('Discovery', 'Homework'), 0);
});

test('counts', () => {
  assert.equal(parsePlayCount('4,111,055 plays'), 4111055);
  assert.equal(parsePlayCount('12.5K plays'), 12500);
  assert.equal(parsePlayCount('9M views'), 9000000);
  assert.equal(parsePlayCount('not a count'), null);
  assert.equal(abbreviatedCount(141602), '141.6K');
  assert.equal(abbreviatedCount(1100000), '1.1M');
  assert.equal(parseMonthlyListenersCount('74.8M monthly audience'), 74800000);
  assert.equal(parseMonthlyListenersCount('141.6K followers'), 141600);
  assert.equal(isVerifiedArtist('141.6K followers'), true);
  assert.equal(isVerifiedArtist('7.3K followers'), false);
});

test('query ranking helpers', () => {
  assert.deepEqual(queryTokens('Daft Punk - One More Time'), ['daft', 'punk', 'one', 'more', 'time']);
  assert.equal(isJunkVideo('Daft Punk - One More Time (Reaction)', 'Daft Punk One More Time'), true);
  assert.equal(isJunkVideo('Daft Punk - One More Time', 'Daft Punk One More Time'), false);
  assert.equal(isJunkVideo('Daft Punk - One More Time (slowed)', 'Daft Punk One More Time'), true);
  assert.equal(isJunkVideo('Daft Punk - One More Time (slowed)', 'One More Time slowed'), false);
  assert.equal(matchesQueryWell('One More Time Daft Punk', 'One More Time', ['Daft Punk']), true);
  assert.equal(matchesQueryWell('One More Time Daft Punk', 'Around the World', ['Daft Punk']), false);
});
