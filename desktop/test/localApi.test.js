import test from 'node:test';
import assert from 'node:assert/strict';

import { createLocal } from '../src/js/local.js';
import { LocalApi, LocalApiError } from '../src/js/localApi.js';

function memoryStorage() {
  const map = new Map();
  return {
    getItem: (key) => (map.has(key) ? map.get(key) : null),
    setItem: (key, value) => map.set(key, String(value)),
    removeItem: (key) => map.delete(key),
  };
}

const TRACK_A = {
  trackId: 'yt:a',
  source: 'youtube',
  providerTrackID: 'yt:a',
  title: 'One More Time',
  artist: 'Daft Punk',
  album: 'Discovery',
  duration: 321,
  artworkURL: 'https://img.example/a.jpg',
  verified: true,
};

const TRACK_B = {
  trackId: 'yt:b',
  source: 'youtube',
  providerTrackID: 'yt:b',
  title: 'Aerodynamic',
  artist: 'Daft Punk',
  album: 'Discovery',
  duration: 213,
  verified: true,
};

const TRACK_SC = {
  trackId: 'sc:9',
  source: 'soundcloud',
  providerTrackID: 'sc:9',
  title: 'One More Time',
  artist: 'Daft Punk',
  duration: 322.6,
  verified: true,
};

function makeApi(handler) {
  const storage = memoryStorage();
  const local = createLocal(storage);
  const calls = [];
  const request = async (action, params) => {
    calls.push([action, params]);
    return handler(action, params, calls);
  };
  const api = new LocalApi({ local, request });
  return { api, local, storage, calls };
}

test('search normalizes, remembers and splits collections by kind', async () => {
  const { api, calls } = makeApi(async () => ({
    query: 'Daft Punk',
    tracks: [TRACK_A, { ...TRACK_SC, verified: true }],
    collections: [
      { id: 'yt_album:1', browseId: '1', kind: 'album', source: 'youtube', title: 'Discovery', subtitle: 'Daft Punk' },
      { id: 'sc_user:2', browseId: 'sc_user:2', kind: 'artist', source: 'soundcloud', title: 'Daft Punk' },
      { id: 'sc_playlist:3', browseId: 'sc_playlist:3', kind: 'playlist', source: 'soundcloud', title: 'Mix' },
    ],
  }));
  const results = await api.search({ q: 'Daft Punk' });
  assert.equal(results.query, 'Daft Punk');
  assert.equal(results.tracks.length, 2);
  assert.equal(results.tracks[0].source, 'youtube');
  assert.equal(results.albums.length, 1);
  assert.equal(results.artists.length, 1);
  assert.equal(results.playlists.length, 1);
  assert.equal(results.albums[0].browseId, '1');
  assert.deepEqual(calls[0], ['search', { query: 'Daft Punk', limit: 24 }]);

  const before = calls.length;
  assert.deepEqual(await api.search({ q: 'a' }), { query: 'a', tracks: [], albums: [], artists: [], playlists: [] });
  assert.equal(calls.length, before, 'short queries do not hit the catalog');
});

test('catalog errors are cleaned and remain readable', async () => {
  const { api } = makeApi(async () => {
    throw new Error("Error invoking remote method 'lilt:catalog-request': Error: YouTube Music returned HTTP 429.");
  });
  await assert.rejects(
    () => api.search({ q: 'Daft Punk' }),
    (error) => {
      assert.ok(error instanceof LocalApiError);
      assert.equal(error.message, 'YouTube Music returned HTTP 429.');
      return true;
    },
  );
});

test('collection normalizes tracks and makes them known locally', async () => {
  const { api, calls } = makeApi(async (action) => {
    if (action === 'collection') {
      return {
        collection: {
          id: 'yt_album:1',
          browseId: '1',
          kind: 'album',
          source: 'youtube',
          title: 'Discovery',
          subtitle: 'Daft Punk',
          tracks: [TRACK_A, TRACK_B],
        },
      };
    }
    throw new Error('unexpected request');
  });
  const collection = await api.collection('album', '1');
  assert.equal(collection.title, 'Discovery');
  assert.equal(collection.kind, 'album');
  assert.equal(collection.tracks.length, 2);
  assert.equal(collection.tracks[0].trackId, 'yt:a');
  const count = calls.length;
  const known = await api.track('yt:b');
  assert.equal(known.title, 'Aerodynamic');
  assert.equal(calls.length, count, 'known tracks are served without another request');
});

test('featured wraps the featured action and normalizes shelves', async () => {
  const { api, calls } = makeApi(async () => ({
    tracks: [TRACK_A],
    albums: [{ id: 'sc_album:1', browseId: 'sc_album:1', kind: 'album', source: 'soundcloud', title: 'Discovery' }],
    artists: [{ id: 'sc_user:2', browseId: 'sc_user:2', kind: 'artist', source: 'soundcloud', title: 'Daft Punk' }],
  }));
  const featured = await api.featured();
  assert.equal(featured.tracks.length, 1);
  assert.equal(featured.albums[0].title, 'Discovery');
  assert.equal(featured.artists[0].title, 'Daft Punk');
  assert.equal(calls[0][0], 'featured');
});

test('resolveStream passes the track, returns HLS info and remembers the matched track', async () => {
  const { api, calls } = makeApi(async (action, params) => {
    assert.equal(action, 'resolve');
    assert.deepEqual(params.track, {
      trackId: 'yt:a',
      source: 'youtube',
      providerTrackID: 'yt:a',
      title: 'One More Time',
      artist: 'Daft Punk',
      duration: 321,
      album: 'Discovery',
    });
    return {
      url: 'http://127.0.0.1:5555/sc/playlist?u=abc',
      isHLS: true,
      codec: 'aac',
      mimeType: 'audio/mp4',
      source: 'soundcloud',
      providerTrackID: 'sc:9',
      fallback: { from: 'youtube', to: 'soundcloud', reason: 'Sign in to confirm you’re not a bot.' },
      matchedTrack: TRACK_SC,
    };
  });
  const stream = await api.resolveStream(TRACK_A);
  assert.equal(stream.url, 'http://127.0.0.1:5555/sc/playlist?u=abc');
  assert.equal(stream.isHLS, true);
  assert.equal(stream.codec, 'aac');
  assert.equal(stream.source, 'soundcloud');
  assert.equal(stream.matchedTrack.trackId, 'sc:9');
  assert.equal(stream.fallback.from, 'youtube');
  const count = calls.length;
  const matched = await api.track('sc:9');
  assert.equal(matched.title, 'One More Time');
  assert.equal(calls.length, count);
});

test('resolveStream shows the resolver message and rejects empty stream URLs', async () => {
  const { api } = makeApi(async () => {
    throw new Error("Error invoking remote method 'lilt:catalog-request': Error: Couldn’t play “One More Time”. YouTube Music could not play it: Sign in to confirm you’re not a bot. No matching recording was found on SoundCloud.");
  });
  await assert.rejects(
    () => api.resolveStream(TRACK_A),
    /Couldn’t play “One More Time”\. YouTube Music could not play it/,
  );

  const empty = makeApi(async () => ({ url: '' }));
  await assert.rejects(() => empty.api.resolveStream(TRACK_A), /stream link could not be made/);
});

test('library saves tracks, favorites, removes and persists across instances', async () => {
  const { api, local, storage } = makeApi(async () => {
    throw new Error('catalog should not be called');
  });
  await api.saveTrack(TRACK_A.trackId, false, TRACK_A);
  await api.saveTrack(TRACK_B.trackId, true, TRACK_B);
  let page = await api.library();
  assert.equal(page.nextCursor, null);
  assert.equal(page.items.length, 2);
  assert.equal(page.items[0].track.title, 'Aerodynamic');
  assert.equal(page.items[0].favorite, true);
  assert.equal(page.items[1].track.title, 'One More Time');
  assert.ok(page.items[0].savedAt);

  await api.patchTrack('yt:b', { favorite: false });
  page = await api.library();
  assert.equal(page.items[0].favorite, false);

  await api.removeTrack('yt:a');
  page = await api.library();
  assert.deepEqual(page.items.map((item) => item.trackId), ['yt:b']);

  // A new instance over the same storage restores the library.
  const reopened = new LocalApi({ local: createLocal(storage), request: async () => { throw new Error('unexpected'); } });
  const restored = await reopened.library();
  assert.deepEqual(restored.items.map((item) => item.trackId), ['yt:b']);
  assert.equal(restored.items[0].track.title, 'Aerodynamic');
});

test('playlists create, add (with a catalog lookup), reorder, patch and delete', async () => {
  const { api, calls } = makeApi(async (action, params) => {
    if (action === 'track' && params.trackId === 'yt:b') return TRACK_B;
    throw new Error(`unexpected ${action}`);
  });
  await api.saveTrack(TRACK_A.trackId, false, TRACK_A);
  const created = await api.createPlaylist({ id: 'p1', name: 'Road Trip', description: 'drive' });
  assert.equal(created.id, 'p1');
  assert.equal(created.name, 'Road Trip');
  assert.deepEqual(created.items, []);

  let playlist = await api.addPlaylistTracks('p1', ['yt:a', 'yt:b']);
  assert.deepEqual(playlist.items.map((item) => item.trackId), ['yt:a', 'yt:b']);
  assert.equal(playlist.items[1].track.title, 'Aerodynamic');
  assert.ok(calls.some(([action, params]) => action === 'track' && params.trackId === 'yt:b'));

  playlist = await api.addPlaylistTracks('p1', ['yt:a']);
  assert.equal(playlist.items.length, 2, 'duplicates are skipped');

  playlist = await api.replacePlaylistTracks('p1', ['yt:b', 'yt:a']);
  assert.deepEqual(playlist.items.map((item) => item.trackId), ['yt:b', 'yt:a']);
  assert.equal(playlist.items[0].track.title, 'Aerodynamic');

  playlist = await api.patchPlaylist('p1', { name: 'Night Drive' });
  assert.equal(playlist.name, 'Night Drive');
  assert.equal(playlist.description, 'drive');

  assert.equal((await api.playlists()).length, 1);
  assert.equal((await api.playlist('p1')).name, 'Night Drive');
  await api.deletePlaylist('p1');
  assert.deepEqual(await api.playlists(), []);
  assert.equal(await api.playlist('p1'), null);
});

test('recent, progress, stats and related work from local state', async () => {
  const { api, local, calls } = makeApi(async (action) => {
    if (action === 'radio') return { tracks: [TRACK_B] };
    throw new Error(`unexpected ${action}`);
  });
  await api.saveTrack(TRACK_A.trackId, true, TRACK_A);
  await api.createPlaylist({ id: 'p1', name: 'Mix' });
  local.bumpPlay('yt:a');
  local.bumpPlay('yt:a');
  await api.recordPlay({ trackId: 'yt:a' });
  await api.putProgress('yt:a', 42, 321);

  const recent = await api.recent(5);
  assert.equal(recent.length, 1);
  assert.equal(recent[0].track.trackId, 'yt:a');
  assert.equal(recent[0].track.title, 'One More Time');

  const progress = await api.progress();
  assert.equal(progress[0].trackId, 'yt:a');
  assert.equal(progress[0].position, 42);
  assert.equal(progress[0].track.title, 'One More Time');
  assert.equal((await api.trackProgress('yt:a')).position, 42);

  const stats = await api.stats();
  assert.equal(stats.tracks, 1);
  assert.equal(stats.playlists, 1);
  assert.equal(stats.plays, 2);
  assert.equal(stats.favorites, 1);
  assert.ok(stats.lastPlayedAt);

  const related = await api.related('yt:a', 5);
  assert.equal(related.length, 1);
  assert.equal(related[0].trackId, 'yt:b');
  assert.deepEqual(calls[0], ['radio', { trackId: 'yt:a', limit: 5 }]);
  assert.deepEqual(await api.home(), { shelves: [], stats: null });
});

test('saveTrack still works from a known track id without passing the track object', async () => {
  const { api } = makeApi(async () => {
    throw new Error('unexpected');
  });
  await api.collection('album', '1').catch(() => {});
  // Seed a known track through search, then save by id only.
  const seeded = makeApi(async () => ({ query: 'x', tracks: [TRACK_A], collections: [] }));
  await seeded.api.search({ q: 'daft' });
  const result = await seeded.api.saveTrack('yt:a', true);
  assert.equal(result.favorite, true);
  assert.equal((await seeded.api.library()).items[0].track.title, 'One More Time');
  await assert.rejects(() => api.saveTrack('yt:unknown', false), /could not be saved/);
});
