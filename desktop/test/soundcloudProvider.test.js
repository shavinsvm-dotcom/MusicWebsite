'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  catalogTrack,
  playlistCollection,
  artistCollection,
  catalogArtwork,
  soundCloudId,
  streamRank,
  isPlayableSearchResult,
  createSoundCloudProvider,
} = require('../lib/soundcloudProvider.cjs');

const CLIENT_ID = 'abcdefghijklmnopqrstuvwx';

function rawTrack(overrides = {}) {
  return {
    id: 123,
    kind: 'track',
    title: 'One More Time',
    streamable: true,
    policy: 'MONETIZE',
    monetization_model: 'NOT_ADS',
    duration: 323000,
    full_duration: 323000,
    track_authorization: 'tok123',
    user: {
      username: 'Daft Punk',
      verified: true,
      permalink: 'daftpunk',
      avatar_url: 'https://i1.sndcdn.com/avatars-abc-large.jpg',
    },
    publisher_metadata: {
      artist: 'Daft Punk',
      album_title: 'Discovery',
      explicit: false,
    },
    artwork_url: 'https://i1.sndcdn.com/artworks-abc-large.jpg',
    permalink_url: 'https://soundcloud.com/daftpunk/one-more-time',
    playback_count: 4111055,
    release_date: '2001-03-12T00:00:00Z',
    transcodings: [
      { url: 'https://api-v2.soundcloud.com/media/prog', format: { protocol: 'progressive', mime_type: 'audio/mpeg' }, snipped: false },
      { url: 'https://api-v2.soundcloud.com/media/hls', format: { protocol: 'hls', mime_type: 'audio/mp4' }, snipped: false },
    ],
    ...overrides,
  };
}

function makeFetch({ trackPayload = rawTrack(), tracksSearch = { collection: [] }, usersSearch = { collection: [] }, playlistsSearch = { collection: [] } } = {}) {
  const calls = [];
  const fetchImpl = async (url, options = {}) => {
    const target = new URL(String(url));
    calls.push({ url: target.toString(), headers: options.headers || {} });
    const json = (value) => new Response(JSON.stringify(value), { status: 200, headers: { 'content-type': 'application/json' } });
    if (target.hostname === 'soundcloud.com' && target.pathname === '/') {
      return new Response(`<html><script>"apiClient","data":{"id":"${CLIENT_ID}"}</script></html>`, { status: 200 });
    }
    if (target.hostname === 'api-v2.soundcloud.com') {
      if (target.pathname === '/search/tracks') return json(tracksSearch);
      if (target.pathname === '/search/users') return json(usersSearch);
      if (target.pathname === '/search/playlists') return json(playlistsSearch);
      if (target.pathname === '/tracks/123') return json(trackPayload);
      if (target.pathname === '/media/prog') return json({ url: 'https://cf-media.sndcdn.com/xyz.mp3?expire=1700000000' });
      if (target.pathname === '/media/hls') return json({ url: 'https://playback.media-streaming.soundcloud.cloud/x/pl.m3u8?expire=1700000000' });
    }
    return new Response('not found', { status: 404 });
  };
  return { fetchImpl, calls };
}

test('catalogTrack maps a SoundCloud track', () => {
  const track = catalogTrack(rawTrack());
  assert.equal(track.trackId, 'sc:123');
  assert.equal(track.providerTrackID, 'sc:123');
  assert.equal(track.source, 'soundcloud');
  assert.equal(track.title, 'One More Time');
  assert.equal(track.artist, 'Daft Punk');
  assert.equal(track.album, 'Discovery');
  assert.equal(track.duration, 323);
  assert.equal(track.artworkURL, 'https://i1.sndcdn.com/artworks-abc-t500x500.jpg');
  assert.equal(track.verified, true);
  assert.equal(track.explicit, false);
  assert.equal(track.plays, 4111055);
  assert.equal(track.year, 2001);
  assert.equal(track.pageURL, 'https://soundcloud.com/daftpunk/one-more-time');
});

test('playlist and artist collections map SoundCloud pages', () => {
  const album = playlistCollection({
    id: 2435,
    title: 'Discovery',
    is_album: true,
    user: { username: 'Daft Punk', verified: true },
    artwork_url: 'https://i1.sndcdn.com/artworks-x-large.jpg',
    track_count: 14,
    release_date: '2001-03-12T00:00:00Z',
  });
  assert.equal(album.id, 'sc_album:2435');
  assert.equal(album.browseId, 'sc_album:2435');
  assert.equal(album.kind, 'album');
  assert.equal(album.subtitle, 'Daft Punk');
  assert.equal(album.trackCount, 14);
  assert.equal(album.year, 2001);
  assert.equal(album.artworkURL, 'https://i1.sndcdn.com/artworks-x-t500x500.jpg');

  const playlist = playlistCollection({ id: 99, title: 'Late Night', is_album: false, user: { username: 'Someone' }, track_count: 20 });
  assert.equal(playlist.kind, 'playlist');
  assert.equal(playlist.id, 'sc_playlist:99');

  const artist = artistCollection({ id: 2038, username: 'Daft Punk', followers_count: 141602, verified: true, avatar_url: 'https://i1.sndcdn.com/avatars-x-large.jpg' });
  assert.equal(artist.id, 'sc_user:2038');
  assert.equal(artist.browseId, 'sc_user:2038');
  assert.equal(artist.kind, 'artist');
  assert.equal(artist.subtitle, '141.6K followers');
  assert.equal(artist.verified, true);
  assert.equal(artist.artworkURL, 'https://i1.sndcdn.com/avatars-x-t500x500.jpg');

  assert.equal(catalogArtwork('https://i1.sndcdn.com/a-original.jpg'), 'https://i1.sndcdn.com/a-t500x500.jpg');
  assert.equal(soundCloudId('sc_user:2038'), 2038);
  assert.equal(soundCloudId('sc_user:abc'), null);
});

test('isPlayableSearchResult filters blocked, snipped and Go+ tracks', () => {
  assert.equal(isPlayableSearchResult(rawTrack()), true);
  assert.equal(isPlayableSearchResult(rawTrack({ policy: 'BLOCK' })), false);
  assert.equal(isPlayableSearchResult(rawTrack({ policy: 'SNIP' })), false);
  assert.equal(isPlayableSearchResult(rawTrack({ monetization_model: 'SUB_HIGH_TIER' })), false);
  assert.equal(isPlayableSearchResult(rawTrack({ streamable: false })), false);
  assert.equal(isPlayableSearchResult(rawTrack({ duration: 0, full_duration: 0 })), false);
  assert.equal(isPlayableSearchResult({ ...rawTrack(), kind: 'playlist' }), false);
});

test('streamRank prefers progressive MP3, then progressive, HLS MP3, HLS AAC', () => {
  assert.equal(streamRank('mp3', 'progressive'), 0);
  assert.equal(streamRank('aac', 'progressive'), 1);
  assert.equal(streamRank('mp3', 'hls'), 2);
  assert.equal(streamRank('aac', 'hls'), 3);
  assert.equal(streamRank('opus', 'hls'), 4);
});

test('searchHits discovers a client id, filters blocked tracks and maps hits', async () => {
  const tracksSearch = {
    collection: [
      rawTrack(),
      rawTrack({ id: 999, policy: 'BLOCK' }),
      rawTrack({ id: 1000, streamable: false }),
    ],
  };
  const { fetchImpl, calls } = makeFetch({ tracksSearch });
  const provider = createSoundCloudProvider({ fetchImpl });
  const hits = await provider.searchHits('Daft Punk One More Time', 20);
  assert.equal(hits.length, 1);
  assert.equal(hits[0].track.trackId, 'sc:123');
  assert.equal(hits[0].uploader, 'Daft Punk');
  assert.equal(hits[0].publisherArtist, 'Daft Punk');
  assert.equal(hits[0].plays, 4111055);
  assert.equal(calls[0].url, 'https://soundcloud.com/');
  const searchURL = new URL(calls[1].url);
  assert.equal(searchURL.hostname, 'api-v2.soundcloud.com');
  assert.equal(searchURL.pathname, '/search/tracks');
  assert.equal(searchURL.searchParams.get('client_id'), CLIENT_ID);
  assert.equal(searchURL.searchParams.get('q'), 'Daft Punk One More Time');
  assert.equal(searchURL.searchParams.get('limit'), '20');
  assert.equal(searchURL.searchParams.get('linked_partitioning'), '1');
});

test('streamForTrack picks the progressive MP3 stream and forwards auth params', async () => {
  const { fetchImpl, calls } = makeFetch();
  const provider = createSoundCloudProvider({ fetchImpl });
  const stream = await provider.streamForTrack({ trackId: 'sc:123', providerTrackID: 'sc:123' });
  assert.equal(stream.source, 'soundcloud');
  assert.equal(stream.providerTrackID, 'sc:123');
  assert.equal(stream.codec, 'mp3');
  assert.equal(stream.mimeType, 'audio/mpeg');
  assert.equal(stream.isHLS, false);
  assert.equal(stream.hlsPlaylistUrl, null);
  assert.equal(stream.url, 'https://cf-media.sndcdn.com/xyz.mp3?expire=1700000000');
  assert.equal(stream.expiresAt, '2023-11-14T22:13:20.000Z');
  const mediaCall = calls.find((call) => call.url.includes('/media/prog'));
  const mediaURL = new URL(mediaCall.url);
  assert.equal(mediaURL.searchParams.get('client_id'), CLIENT_ID);
  assert.equal(mediaURL.searchParams.get('track_authorization'), 'tok123');
  assert.equal(calls.some((call) => call.url.includes('/media/hls')), false, 'progressive wins over HLS');
});

test('streamForTrack returns an HLS playlist when only HLS is offered', async () => {
  const payload = rawTrack({
    transcodings: [
      { url: 'https://api-v2.soundcloud.com/media/hls', format: { protocol: 'hls', mime_type: 'audio/mp4' }, snipped: false },
      { url: 'https://api-v2.soundcloud.com/media/mpegurl', format: { protocol: 'hls', mime_type: 'application/x-mpegurl' }, snipped: false },
    ],
  });
  const { fetchImpl, calls } = makeFetch({ trackPayload: payload });
  const provider = createSoundCloudProvider({ fetchImpl });
  const stream = await provider.streamForTrack({ trackId: 'sc:123', providerTrackID: 'sc:123' });
  assert.equal(stream.isHLS, true);
  assert.equal(stream.codec, 'aac');
  assert.equal(stream.mimeType, 'audio/mp4');
  assert.equal(stream.url, 'https://playback.media-streaming.soundcloud.cloud/x/pl.m3u8?expire=1700000000');
  assert.equal(stream.hlsPlaylistUrl, stream.url);
  assert.equal(stream.expiresAt, '2023-11-14T22:13:20.000Z');
  assert.equal(calls.some((call) => call.url.includes('mpegurl')), false, 'the mpegurl HLS preset is skipped');
});

test('streamForTrack rejects blocked, Go+, preview and unknown tracks with plain messages', async () => {
  const cases = [
    [{ policy: 'BLOCK' }, /blocked/],
    [{ monetization_model: 'SUB_HIGH_TIER' }, /Go\+/],
    [{ duration: 30000, full_duration: 300000 }, /preview/],
    [{ streamable: false }, /not streamable/],
    [{ transcodings: [{ url: 'https://api-v2.soundcloud.com/media/prog', format: { protocol: 'progressive', mime_type: 'audio/mpeg' }, snipped: true }] }, /preview/],
    [{ transcodings: [] }, /no playable stream/],
  ];
  for (const [overrides, pattern] of cases) {
    const { fetchImpl } = makeFetch({ trackPayload: rawTrack(overrides) });
    const provider = createSoundCloudProvider({ fetchImpl });
    await assert.rejects(
      () => provider.streamForTrack({ trackId: 'sc:123', providerTrackID: 'sc:123' }),
      pattern,
    );
  }
  const { fetchImpl } = makeFetch();
  const provider = createSoundCloudProvider({ fetchImpl });
  await assert.rejects(() => provider.streamForTrack({ trackId: 'yt:abc', providerTrackID: 'yt:abc' }), /could not be found/);
});
