'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const { createCatalog } = require('../lib/catalog.cjs');

function track(id, source = 'youtube') {
  return {
    trackId: id,
    source,
    providerTrackID: id,
    title: `Daft Punk Song ${id}`,
    artist: 'Daft Punk',
    duration: 200,
  };
}

function collection(kind, id, source = 'youtube') {
  return {
    id: `${source}_${id}`,
    browseId: source === 'soundcloud' ? `sc_${kind}:${id}` : id,
    kind,
    source,
    title: `${kind} ${id}`,
    subtitle: 'Artist',
    tracks: [],
  };
}

function makeCatalog(overrides = {}) {
  const calls = [];
  const yt = {
    search: async (query) => {
      calls.push(['yt.search', query]);
      return {
        tracks: [track('yt:1'), track('yt:2')],
        collections: [collection('album', 'MPREb_1'), collection('artist', 'UC123')],
      };
    },
    home: async (limit) => {
      calls.push(['yt.home', limit]);
      return { tracks: [track('yt:home', 'youtube')], albums: [collection('album', 'MPREb_home')], artists: [collection('artist', 'UC_home')] };
    },
    details: async (browseId, kind, col) => {
      calls.push(['yt.details', browseId, kind]);
      return { collection: { ...collection(kind, browseId), title: 'YT page', tracks: [track('yt:page')] } };
    },
    artist: async (browseId) => {
      calls.push(['yt.artist', browseId]);
      return { collection: { ...collection('artist', browseId), title: 'YT artist', tracks: [track('yt:top')] }, albums: [], singles: [] };
    },
    radio: async (id, limit) => {
      calls.push(['yt.radio', id, limit]);
      return [track('yt:radio')];
    },
    track: async (id) => {
      calls.push(['yt.track', id]);
      return track(id);
    },
    ...overrides.yt,
  };
  const sc = {
    searchHits: async (query, limit) => {
      calls.push(['sc.searchHits', query, limit]);
      return [{
        track: {
          trackId: 'sc:1',
          source: 'soundcloud',
          providerTrackID: 'sc:1',
          title: 'Daft Punk One More Time',
          artist: 'Daft Punk',
          duration: 260,
        },
        uploader: 'Daft Punk',
        publisherArtist: 'Daft Punk',
        plays: 1000,
      }];
    },
    searchArtists: async (query) => {
      calls.push(['sc.searchArtists', query]);
      return [collection('artist', '2038', 'soundcloud')];
    },
    searchPlaylists: async (query) => {
      calls.push(['sc.searchPlaylists', query]);
      return [collection('album', '2435', 'soundcloud'), collection('playlist', '99', 'soundcloud')];
    },
    details: async (col) => {
      calls.push(['sc.details', col.browseId, col.kind]);
      return { collection: { ...collection(col.kind, '2435', 'soundcloud'), title: 'SC album', tracks: [track('sc:track1', 'soundcloud')] } };
    },
    artist: async (col) => {
      calls.push(['sc.artist', col.browseId]);
      return { collection: { ...collection('artist', '2038', 'soundcloud'), title: 'SC artist', tracks: [track('sc:top', 'soundcloud')] }, albums: [], singles: [], bio: 'bio' };
    },
    radio: async (id, limit) => {
      calls.push(['sc.radio', id, limit]);
      return [track('sc:radio', 'soundcloud')];
    },
    track: async (id) => {
      calls.push(['sc.track', id]);
      return track(`sc:${id}`, 'soundcloud');
    },
    ...overrides.sc,
  };
  return { catalog: createCatalog({ youtubeCatalog: yt, soundcloud: sc }), calls };
}

test('search returns empty for a one-letter query without calling providers', async () => {
  const { catalog, calls } = makeCatalog();
  const result = await catalog.search('a');
  assert.deepEqual(result, { query: 'a', tracks: [], collections: [] });
  assert.equal(calls.length, 0);
});

test('search merges YouTube and SoundCloud and dedupes collections', async () => {
  const { catalog } = makeCatalog();
  const result = await catalog.search('Daft Punk');
  assert.equal(result.tracks.some((item) => item.source === 'youtube'), true);
  assert.equal(result.tracks.some((item) => item.source === 'soundcloud'), true);
  const ids = result.collections.map((item) => item.id);
  assert.equal(new Set(ids).size, ids.length);
  assert.ok(result.collections.some((item) => item.kind === 'album' && item.source === 'soundcloud'));
  assert.ok(result.collections.some((item) => item.kind === 'artist' && item.source === 'soundcloud'));
  assert.ok(result.collections.some((item) => item.kind === 'playlist' && item.source === 'soundcloud'));
  assert.ok(result.collections.length <= 16);
  assert.ok(result.tracks.length <= 30);
});

test('search still returns SoundCloud results when YouTube fails', async () => {
  const { catalog } = makeCatalog({
    yt: {
      search: async () => {
        throw new Error('YouTube Music returned HTTP 403.');
      },
    },
  });
  const result = await catalog.search('Daft Punk');
  assert.equal(result.tracks.length, 1);
  assert.equal(result.tracks[0].source, 'soundcloud');
  assert.ok(result.collections.length >= 3);
});

test('search throws when both sources fail with no results', async () => {
  const { catalog } = makeCatalog({
    yt: {
      search: async () => {
        throw new Error('YouTube Music is unreachable.');
      },
    },
    sc: {
      searchHits: async () => {
        throw new Error('SoundCloud is unreachable.');
      },
      searchArtists: async () => {
        throw new Error('SoundCloud is unreachable.');
      },
      searchPlaylists: async () => {
        throw new Error('SoundCloud is unreachable.');
      },
    },
  });
  await assert.rejects(() => catalog.search('Daft Punk'), /YouTube Music is unreachable\./);
});

test('searchSource queries only the requested provider', async () => {
  const { catalog, calls } = makeCatalog();
  const scTracks = await catalog.searchSource('soundcloud', 'One More Time Daft Punk');
  assert.equal(scTracks.length, 1);
  assert.equal(scTracks[0].source, 'soundcloud');
  assert.deepEqual(calls, [['sc.searchHits', 'One More Time Daft Punk', 20]]);

  calls.length = 0;
  const ytTracks = await catalog.searchSource('youtube', 'One More Time');
  assert.equal(ytTracks.length, 2);
  assert.deepEqual(calls, [['yt.search', 'One More Time']]);

  calls.length = 0;
  const merged = await catalog.searchSource(null, 'Daft Punk');
  assert.ok(merged.length >= 2);
  assert.ok(calls.some(([name]) => name === 'yt.search'));
  assert.deepEqual(await catalog.searchSource('soundcloud', '  '), []);
});

test('featured falls back to SoundCloud when YouTube home is empty', async () => {
  const verifiedTrack = { ...track('sc:verified', 'soundcloud'), verified: true };
  const { catalog } = makeCatalog({
    yt: {
      home: async () => ({ tracks: [], albums: [], artists: [] }),
    },
    sc: {
      searchHits: async (query) => {
        if (query === 'Daft Punk') {
          return [
            { track: verifiedTrack, uploader: 'Daft Punk', publisherArtist: null, plays: 100 },
            { track: track('sc:unverified', 'soundcloud'), uploader: 'Random', publisherArtist: null, plays: 5 },
          ];
        }
        return [];
      },
      searchArtists: async (query) => {
        if (query === 'Daft Punk') {
          return [
            { ...collection('artist', '1', 'soundcloud'), title: 'Daft Punk', subtitle: '141.6K followers', verified: true },
            { ...collection('artist', '2', 'soundcloud'), title: 'Small', subtitle: '7.3K followers', verified: false },
            { ...collection('artist', '3', 'soundcloud'), title: 'Third', subtitle: '10K followers', verified: true },
          ];
        }
        return [];
      },
      searchPlaylists: async (query) => {
        if (query === 'Daft Punk') {
          return [
            { ...collection('album', '2435', 'soundcloud'), title: 'Discovery' },
            collection('playlist', '77', 'soundcloud'),
          ];
        }
        return [];
      },
    },
  });
  const result = await catalog.featured(4);
  assert.deepEqual(result.tracks.map((item) => item.trackId), ['sc:verified']);
  assert.deepEqual(result.artists.map((item) => item.title), ['Daft Punk']);
  assert.deepEqual(result.albums.map((item) => item.title), ['Discovery']);
});

test('featured falls back to a YouTube search when every shelf is empty', async () => {
  const { catalog } = makeCatalog({
    yt: {
      home: async () => ({ tracks: [], albums: [], artists: [] }),
    },
    sc: {
      searchHits: async () => [],
      searchArtists: async () => [],
      searchPlaylists: async () => [],
    },
  });
  const result = await catalog.featured(4);
  assert.ok(result.tracks.length > 0);
  assert.deepEqual(result.artists.map((item) => item.title), ['artist UC123']);
  assert.deepEqual(result.albums.map((item) => item.title), ['album MPREb_1']);
});

test('featured keeps YouTube home shelves when they are present', async () => {
  const { catalog } = makeCatalog();
  const result = await catalog.featured(4);
  assert.equal(result.tracks[0].trackId, 'yt:home');
  assert.equal(result.albums[0].title, 'album MPREb_home');
  assert.equal(result.artists[0].title, 'artist UC_home');
});

test('collection dispatches by browse id prefix and kind', async () => {
  const { catalog, calls } = makeCatalog();

  const ytAlbum = await catalog.collection('album', 'MPREb_1');
  assert.equal(ytAlbum.collection.title, 'YT page');
  assert.equal(ytAlbum.collection.tracks.length, 1);

  const ytArtist = await catalog.collection('artist', 'UC123');
  assert.equal(ytArtist.collection.title, 'YT artist');
  assert.deepEqual(ytArtist.extra.albums, []);

  const scAlbum = await catalog.collection('album', 'sc_album:2435');
  assert.equal(scAlbum.collection.title, 'SC album');

  const scArtist = await catalog.collection('artist', 'sc_user:2038');
  assert.equal(scArtist.collection.title, 'SC artist');
  assert.equal(scArtist.extra.bio, 'bio');

  assert.deepEqual(calls.filter(([name]) => name.startsWith('sc.')), [
    ['sc.details', 'sc_album:2435', 'album'],
    ['sc.artist', 'sc_user:2038'],
  ]);

  await assert.rejects(() => catalog.collection('album', ''), /could not be loaded/);
});

test('radio and track dispatch to the right source', async () => {
  const { catalog, calls } = makeCatalog();

  const scRadio = await catalog.radio('sc:123', 10);
  assert.equal(scRadio[0].trackId, 'sc:radio');
  const ytRadio = await catalog.radio('yt:abc', 10);
  assert.equal(ytRadio[0].trackId, 'yt:radio');

  const scTrack = await catalog.track('sc:55');
  assert.equal(scTrack.trackId, 'sc:55');
  const ytTrack = await catalog.track('yt:xyz');
  assert.equal(ytTrack.trackId, 'yt:xyz');

  assert.deepEqual(calls, [
    ['sc.radio', 123, 10],
    ['yt.radio', 'yt:abc', 10],
    ['sc.track', 55],
    ['yt.track', 'yt:xyz'],
  ]);
  assert.deepEqual(await catalog.radio('sc:not-a-number'), []);
});
