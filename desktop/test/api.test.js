import test from 'node:test';
import assert from 'node:assert/strict';

import {
  normalizeTrack,
  normalizeCollection,
  normalizePlaylist,
} from '../src/js/api.js';

test('normalizeTrack fills defaults and keeps catalog fields', () => {
  const track = normalizeTrack({
    trackId: 'yt:abc',
    source: 'youtube',
    providerTrackID: 'yt:abc',
    title: 'One More Time',
    artist: 'Daft Punk',
    album: 'Discovery',
    duration: 320,
    verified: true,
    year: 2001,
    plays: 1000,
  });
  assert.equal(track.trackId, 'yt:abc');
  assert.equal(track.title, 'One More Time');
  assert.equal(track.album, 'Discovery');
  assert.equal(track.duration, 320);
  assert.equal(track.verified, true);
  assert.equal(track.year, 2001);
  assert.equal(track.plays, 1000);
  assert.equal(track.unavailable, false);
  assert.equal(track.favorite, false);
});

test('normalizeTrack infers SoundCloud ids and tolerates missing fields', () => {
  const track = normalizeTrack({ trackId: 'sc:42', title: 'Cloud', artist: 'Someone' });
  assert.equal(track.source, 'soundcloud');
  assert.equal(track.providerTrackID, 'sc:42');
  assert.equal(track.album, '');
  assert.equal(track.duration, 0);
  assert.equal(track.artworkURL, null);
  assert.equal(track.playable, true);
  assert.equal(normalizeTrack(null), null);
  assert.equal(normalizeTrack({ title: 'No id' }), null);
});

test('normalizeCollection maps tracks and falls back to id for browseId', () => {
  const collection = normalizeCollection({
    browseId: 'MPRE1',
    kind: 'album',
    source: 'youtube',
    title: 'Discovery',
    subtitle: 'Daft Punk',
    artworkURL: 'https://img/1.jpg',
    trackCount: 14,
    tracks: [{ trackId: 'yt:1', title: 'One More Time', artist: 'Daft Punk' }],
  });
  assert.equal(collection.browseId, 'MPRE1');
  assert.equal(collection.kind, 'album');
  assert.equal(collection.title, 'Discovery');
  assert.equal(collection.trackCount, 14);
  assert.equal(collection.tracks.length, 1);
  assert.equal(collection.tracks[0].trackId, 'yt:1');

  const playlist = normalizeCollection({ id: 'sc_playlist:5', kind: 'playlist', title: 'Mix', coverURL: 'https://img/cover.jpg' });
  assert.equal(playlist.browseId, 'sc_playlist:5');
  assert.equal(playlist.artworkURL, 'https://img/cover.jpg');
  assert.equal(normalizeCollection(null), null);
  assert.equal(normalizeCollection({ title: 'No id' }), null);
});

test('normalizePlaylist keeps order, positions and tracks', () => {
  const playlist = normalizePlaylist({
    id: 'p1',
    name: 'Mix',
    items: [
      { position: 1, trackId: 'yt:b', track: { trackId: 'yt:b', title: 'B' } },
      { position: 0, trackId: 'yt:a', track: { trackId: 'yt:a', title: 'A' } },
      { trackId: 'yt:c' },
    ],
  });
  assert.equal(playlist.id, 'p1');
  assert.equal(playlist.name, 'Mix');
  assert.equal(playlist.items.length, 3);
  assert.equal(playlist.items[0].position, 1);
  assert.equal(playlist.items[0].track.title, 'B');
  assert.equal(playlist.items[2].trackId, 'yt:c');
  assert.equal(playlist.items[2].track.trackId, 'yt:c');
  assert.equal(normalizePlaylist(null), null);
  assert.equal(normalizePlaylist({ name: 'No id' }), null);
});
