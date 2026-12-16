import test from 'node:test';
import assert from 'node:assert/strict';

import { Store } from '../src/js/store.js';
import { createLocal } from '../src/js/local.js';

function fakeApi(overrides = {}) {
  const calls = [];
  const api = {
    async library(options) {
      calls.push(['library', options]);
      return {
        items: [
          {
            trackId: 'yt:1',
            track: { trackId: 'yt:1', title: 'One', artist: 'Artist A', album: 'Album', duration: 120 },
            savedAt: '2026-01-01T00:00:00Z',
            favorite: false,
          },
        ],
        nextCursor: null,
      };
    },
    async playlists() {
      return [{ id: 'p1', name: 'Mix', items: [] }];
    },
    async recent() {
      return [{ trackId: 'yt:1', track: { trackId: 'yt:1', title: 'One', artist: 'Artist A' }, playedAt: '2026-01-02T00:00:00Z' }];
    },
    async progress() {
      return [{ trackId: 'yt:1', position: 12, duration: 120, updatedAt: '2026-01-02T00:00:00Z' }];
    },
    async stats() {
      return { tracks: 1, playlists: 1, plays: 3, favorites: 0, lastPlayedAt: null };
    },
    async home() {
      return {
        shelves: [
          { title: 'Jump back in', tracks: [{ trackId: 'yt:1', title: 'One', artist: 'Artist A' }] },
          { title: 'Empty', tracks: [] },
        ],
        stats: null,
      };
    },
    async saveTrack(trackId, favorite) {
      calls.push(['saveTrack', trackId, favorite]);
      return { trackId, favorite, savedAt: '2026-02-01T00:00:00Z' };
    },
    async patchTrack(trackId, patch) {
      calls.push(['patchTrack', trackId, patch]);
      return { trackId, ...patch };
    },
    async removeTrack(trackId) {
      calls.push(['removeTrack', trackId]);
      return null;
    },
    async createPlaylist(payload) {
      calls.push(['createPlaylist', payload]);
      return { ...payload, items: [] };
    },
    async deletePlaylist(id) {
      calls.push(['deletePlaylist', id]);
      return null;
    },
    async addPlaylistTracks(id, ids) {
      calls.push(['addPlaylistTracks', id, ids]);
      return {
        id,
        name: 'Mix',
        items: ids.map((trackId, index) => ({ position: index, trackId, track: { trackId, title: trackId } })),
      };
    },
    async replacePlaylistTracks(id, ids) {
      calls.push(['replacePlaylistTracks', id, ids]);
      return {
        id,
        name: 'Mix',
        items: ids.map((trackId, index) => ({ position: index, trackId, track: { trackId, title: trackId } })),
      };
    },
    async recordPlay(payload) {
      calls.push(['recordPlay', payload]);
      return null;
    },
    async putProgress(trackId, position, duration) {
      calls.push(['putProgress', trackId, position, duration]);
      return null;
    },
    async search() {
      return { tracks: [], albums: [], artists: [], playlists: [] };
    },
    ...overrides,
  };
  return { api, calls };
}

test('refreshAll loads library, playlists, recent, progress, stats and home', async () => {
  const { api } = fakeApi();
  const local = createLocal();
  const store = new Store({ api, local });
  let changes = 0;
  store.on('change', () => { changes += 1; });

  await store.refreshAll();
  assert.equal(store.state.loaded, true);
  assert.equal(store.state.loading, false);
  assert.equal(store.state.refreshing, false);
  assert.equal(store.state.library.length, 1);
  assert.equal(store.state.library[0].title, 'One');
  assert.equal(store.state.playlists.length, 1);
  assert.equal(store.state.recent.length, 1);
  assert.equal(store.state.progress[0].position, 12);
  assert.equal(store.state.stats.plays, 3);
  assert.ok(changes >= 2);

  const shelves = store.homeShelves();
  assert.equal(shelves.length, 1);
  assert.equal(shelves[0].title, 'Jump back in');
  assert.equal(shelves[0].tracks.length, 1);

  // The snapshot is cached for the next launch.
  const cached = local.getCache();
  assert.equal(cached.library.length, 1);
  assert.equal(cached.playlists.length, 1);
});

test('hydrate restores the cached snapshot', () => {
  const { api } = fakeApi();
  const local = createLocal();
  local.setCache({
    library: [{ trackId: 'yt:9', title: 'Cached', artist: 'A' }],
    playlists: [{ id: 'p9', name: 'Old', items: [] }],
    recent: [],
    progress: [],
    stats: { tracks: 1, playlists: 1, plays: 2, favorites: 0, lastPlayedAt: null },
    featured: { tracks: [], albums: [], artists: [], loadedAt: 0 },
  });
  const store = new Store({ api, local });
  assert.equal(store.hydrate(), true);
  assert.equal(store.state.loaded, true);
  assert.equal(store.state.library[0].title, 'Cached');
  assert.equal(store.state.playlists[0].name, 'Old');
});

test('favorites save, patch and remove tracks', async () => {
  const { api, calls } = fakeApi();
  const store = new Store({ api, local: createLocal() });
  await store.refreshAll();
  const track = store.state.library[0];

  await store.toggleFavorite(track);
  assert.equal(store.isFavorite('yt:1'), true);
  assert.deepEqual(calls.find((call) => call[0] === 'patchTrack'), ['patchTrack', 'yt:1', { favorite: true }]);

  await store.toggleFavorite(store.state.library[0]);
  assert.equal(store.isFavorite('yt:1'), false);

  await store.removeTrack('yt:1');
  assert.equal(store.isSaved('yt:1'), false);

  const fresh = { trackId: 'yt:2', title: 'Two', artist: 'Artist B' };
  await store.toggleFavorite(fresh);
  assert.equal(store.isFavorite('yt:2'), true);
  assert.ok(calls.some((call) => call[0] === 'saveTrack' && call[1] === 'yt:2' && call[2] === true));
});

test('playlists create, add, reorder and remove tracks', async () => {
  const { api, calls } = fakeApi();
  const store = new Store({ api, local: createLocal() });
  await store.refreshAll();

  const created = await store.createPlaylist({ name: '  Night drive  ' });
  assert.equal(created.name, 'Night drive');
  assert.ok(store.playlistById(created.id));

  await store.addToPlaylist(created.id, ['yt:1', 'yt:2']);
  assert.deepEqual(store.playlistById(created.id).items.map((item) => item.trackId), ['yt:1', 'yt:2']);

  await store.movePlaylistItem(created.id, 0, 1);
  assert.deepEqual(store.playlistById(created.id).items.map((item) => item.trackId), ['yt:2', 'yt:1']);

  await store.removeFromPlaylist(created.id, 'yt:2');
  assert.deepEqual(store.playlistById(created.id).items.map((item) => item.trackId), ['yt:1']);
  assert.ok(calls.some((call) => call[0] === 'replacePlaylistTracks'));

  await store.deletePlaylist(created.id);
  assert.equal(store.playlistById(created.id), null);

  await assert.rejects(store.createPlaylist({ name: '   ' }), /Enter a playlist name/);
});

test('plays and progress update local state and call the API', async () => {
  const { api, calls } = fakeApi();
  const local = createLocal();
  const store = new Store({ api, local });
  await store.refreshAll();

  store.recordPlay('yt:1');
  assert.equal(store.state.plays['yt:1'], 1);
  assert.equal(store.state.stats.plays, 4);
  assert.ok(calls.some((call) => call[0] === 'recordPlay' && call[1].trackId === 'yt:1'));

  store.saveProgress({ trackId: 'yt:1', position: 30, duration: 120 });
  assert.equal(store.progressFor('yt:1').position, 30);
  assert.ok(calls.some((call) => call[0] === 'putProgress' && call[1] === 'yt:1' && call[2] === 30));

  store.saveProgress({ trackId: 'yt:1', position: 120, duration: 120, completed: true });
  assert.ok(calls.some((call) => call[0] === 'recordPlay' && call[1].completed === true));
});

test('an invalid key emits authError instead of a generic error', async () => {
  const { api } = fakeApi({
    async library() {
      const error = new Error('That API key is not valid.');
      error.code = 'invalid_key';
      throw error;
    },
  });
  const store = new Store({ api, local: createLocal() });
  const authErrors = [];
  store.on('authError', (error) => authErrors.push(error));
  await store.refreshAll();
  assert.equal(authErrors.length, 1);
  assert.equal(authErrors[0].code, 'invalid_key');
  assert.equal(store.state.error, null);
});

test('loadFeatured merges search results and caches them', async () => {
  const { api } = fakeApi({
    async search({ q }) {
      return {
        tracks: [{ trackId: `t:${q}`, title: q, artist: 'Seed' }],
        albums: [{ browseId: `al:${q}`, kind: 'album', title: q, subtitle: 'Seed' }],
        artists: [{ browseId: `ar:${q}`, kind: 'artist', title: q, subtitle: '' }],
        playlists: [],
      };
    },
  });
  const store = new Store({ api, local: createLocal() });
  await store.loadFeatured();
  assert.equal(store.state.featured.tracks.length, 4);
  assert.equal(store.state.featured.albums.length, 4);
  assert.equal(store.state.featured.artists.length, 4);
  assert.equal(store.state.featuredLoading, false);
  assert.ok(store.state.featured.loadedAt > 0);
});
