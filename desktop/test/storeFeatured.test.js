import test from 'node:test';
import assert from 'node:assert/strict';

import { Store } from '../src/js/store.js';
import { createLocal } from '../src/js/local.js';

function memoryStorage() {
  const map = new Map();
  return {
    getItem: (key) => (map.has(key) ? map.get(key) : null),
    setItem: (key, value) => map.set(key, String(value)),
    removeItem: (key) => map.delete(key),
  };
}

function fakeApi() {
  const calls = [];
  const api = {
    async featured() {
      calls.push(['featured']);
      return {
        tracks: [
          { trackId: 'yt:1', title: 'One', artist: 'A' },
          { trackId: 'yt:1', title: 'One duplicate', artist: 'A' },
          { trackId: 'sc:2', title: 'Two', artist: 'B' },
        ],
        albums: [{ kind: 'album', browseId: 'a1', title: 'Album' }],
        artists: [{ kind: 'artist', browseId: 'b1', title: 'Artist' }],
      };
    },
    async search() {
      calls.push(['search']);
      return { tracks: [], albums: [], artists: [], playlists: [] };
    },
    async saveTrack(trackId, favorite, track) {
      calls.push(['saveTrack', trackId, favorite, track?.title]);
      return { trackId, favorite, savedAt: '2026-01-01T00:00:00Z' };
    },
    async patchTrack(trackId, patch) {
      calls.push(['patchTrack', trackId, patch]);
      return { trackId, ...patch };
    },
    async removeTrack(trackId) {
      calls.push(['removeTrack', trackId]);
      return null;
    },
  };
  return { api, calls };
}

test('loadFeatured uses api.featured when available and caches the shelves', async () => {
  const { api, calls } = fakeApi();
  const local = createLocal(memoryStorage());
  const store = new Store({ api, local });

  await store.loadFeatured();
  assert.equal(store.state.featured.tracks.length, 2);
  assert.equal(store.state.featured.tracks[0].title, 'One');
  assert.equal(store.state.featured.albums[0].title, 'Album');
  assert.equal(store.state.featured.artists[0].title, 'Artist');
  assert.ok(store.state.featured.loadedAt > 0);
  assert.equal(store.state.featuredError, null);
  assert.deepEqual(calls, [['featured']]);
  assert.equal(local.getCache().featured.tracks.length, 2);

  // Still fresh: a second call does not hit the catalog again.
  await store.loadFeatured();
  assert.deepEqual(calls, [['featured']]);

  // force refreshes.
  await store.loadFeatured({ force: true });
  assert.equal(calls.filter(([name]) => name === 'featured').length, 2);
});

test('loadFeatured reports a readable error when the catalog fails', async () => {
  const api = {
    async featured() {
      throw new Error('Both sources are unreachable.');
    },
  };
  const store = new Store({ api, local: createLocal(memoryStorage()) });
  await store.loadFeatured();
  assert.equal(store.state.featuredError, 'Both sources are unreachable.');
  assert.equal(store.state.featuredLoading, false);
});

test('saveTrack and toggleFavorite pass the track object to the API', async () => {
  const { api, calls } = fakeApi();
  const store = new Store({ api, local: createLocal(memoryStorage()) });
  const one = { trackId: 'yt:1', title: 'One', artist: 'A' };
  const two = { trackId: 'yt:2', title: 'Two', artist: 'B' };

  await store.saveTrack(one);
  assert.deepEqual(calls[0], ['saveTrack', 'yt:1', false, 'One']);
  assert.equal(store.isSaved('yt:1'), true);
  assert.equal(store.isFavorite('yt:1'), false);

  await store.toggleFavorite(two);
  assert.deepEqual(calls[1], ['saveTrack', 'yt:2', true, 'Two']);
  assert.equal(store.isFavorite('yt:2'), true);

  await store.toggleFavorite(one);
  assert.deepEqual(calls[2], ['patchTrack', 'yt:1', { favorite: true }]);
  assert.equal(store.isFavorite('yt:1'), true);
});
