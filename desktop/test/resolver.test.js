'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const { createResolver, sourceOf, trackKey } = require('../lib/resolver.cjs');
const { ProviderError } = require('../lib/youtubeProvider.cjs');

const YT_TRACK = {
  trackId: 'yt:fa5IWHDbftI',
  source: 'youtube',
  providerTrackID: 'yt:fa5IWHDbftI',
  title: 'One More Time',
  artist: 'Daft Punk',
  duration: 321,
};

const SC_MATCH = {
  trackId: 'sc:100',
  source: 'soundcloud',
  providerTrackID: 'sc:100',
  title: 'One More Time',
  artist: 'Daft Punk',
  duration: 322.6,
};

const HLS_STREAM = {
  url: 'https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/playlist.m3u8',
  hlsPlaylistUrl: 'https://playback.media-streaming.soundcloud.cloud/abc/aac_160k/playlist.m3u8',
  source: 'soundcloud',
  providerTrackID: 'sc:100',
  codec: 'aac',
  mimeType: 'audio/mp4',
  isHLS: true,
};

function makeResolver({ ytStream, scStream, scSearch, ytSearch, sharedCatalog = [], hlsProxy } = {}) {
  const calls = [];
  const catalog = {
    search: async (query) => {
      calls.push(['catalog.search', query]);
      return { tracks: sharedCatalog };
    },
    searchSource: async (source, query) => {
      calls.push(['catalog.searchSource', source, query]);
      if (source === 'soundcloud') return scSearch ? scSearch(query) : [];
      if (source === 'youtube') return ytSearch ? ytSearch(query) : [];
      return [];
    },
  };
  const youtube = {
    streamForTrack: async (track) => {
      calls.push(['youtube.streamForTrack', track.trackId]);
      if (ytStream) return ytStream(track);
      return {
        url: 'https://yt.example/stream',
        source: 'youtube',
        providerTrackID: track.providerTrackID,
        codec: 'aac',
        mimeType: 'audio/mp4',
        isHLS: false,
      };
    },
  };
  const soundcloud = {
    streamForTrack: async (track) => {
      calls.push(['soundcloud.streamForTrack', track.trackId]);
      if (scStream) return scStream(track);
      return {
        url: 'https://sc.example/stream',
        source: 'soundcloud',
        providerTrackID: track.providerTrackID,
        codec: 'mp3',
        mimeType: 'audio/mpeg',
        isHLS: false,
      };
    },
  };
  return {
    resolver: createResolver({ catalog, youtube, soundcloud, hlsProxy }),
    calls,
  };
}

test('sourceOf and trackKey helpers', () => {
  assert.equal(sourceOf({ source: 'youtube' }), 'youtube');
  assert.equal(sourceOf({ trackId: 'sc:5' }), 'soundcloud');
  assert.equal(sourceOf({ trackId: 'yt:abc' }), 'youtube');
  assert.equal(sourceOf({ trackId: 'local:1' }), '');
  assert.equal(trackKey({ providerTrackID: 'sc:9', trackId: 'x' }), 'sc:9');
});

test('resolves the track from its own source first', async () => {
  const { resolver, calls } = makeResolver();
  const stream = await resolver.resolveStream(YT_TRACK);
  assert.equal(stream.source, 'youtube');
  assert.deepEqual(calls, [['youtube.streamForTrack', 'yt:fa5IWHDbftI']]);

  const scCalls = [];
  const scResolver = makeResolver().resolver;
  const scStream = await scResolver.resolveStream({ ...SC_MATCH, trackId: 'sc:100' });
  assert.equal(scStream.source, 'soundcloud');
  assert.ok(scCalls.length === 0);
});

test('YouTube failure falls back to a matched SoundCloud recording and proxies HLS', async () => {
  const proxyURLs = [];
  const hlsProxy = {
    playlistURL(url) {
      proxyURLs.push(url);
      return `http://127.0.0.1:5555/sc/playlist?u=${encodeURIComponent(url)}`;
    },
  };
  const { resolver, calls } = makeResolver({
    ytStream: async () => {
      throw new ProviderError('Sign in to confirm you’re not a bot.', 'loginRequired');
    },
    scSearch: async () => [SC_MATCH],
    scStream: async () => HLS_STREAM,
    hlsProxy,
  });

  const stream = await resolver.resolveStream(YT_TRACK);
  assert.equal(stream.source, 'soundcloud');
  assert.equal(stream.isHLS, true);
  assert.equal(stream.url, `http://127.0.0.1:5555/sc/playlist?u=${encodeURIComponent(HLS_STREAM.url)}`);
  assert.equal(stream.hlsPlaylistUrl, HLS_STREAM.url);
  assert.equal(stream.matchedTrack.trackId, 'sc:100');
  assert.equal(stream.requestedTrackId, 'yt:fa5IWHDbftI');
  assert.equal(stream.fallback.from, 'youtube');
  assert.equal(stream.fallback.to, 'soundcloud');
  assert.match(stream.fallback.reason, /not a bot/);
  assert.deepEqual(proxyURLs, [HLS_STREAM.url]);
  assert.ok(calls.some(([name, source]) => name === 'catalog.searchSource' && source === 'soundcloud'));
  assert.deepEqual(
    calls.filter(([name]) => name.startsWith('youtube.') || name.startsWith('soundcloud.')),
    [['youtube.streamForTrack', 'yt:fa5IWHDbftI'], ['soundcloud.streamForTrack', 'sc:100']],
  );
});

test('SoundCloud failure falls back to a matched YouTube recording', async () => {
  const ytMatch = { ...YT_TRACK, trackId: 'yt:other', providerTrackID: 'yt:other' };
  const { resolver, calls } = makeResolver({
    scStream: async () => {
      throw new ProviderError('SoundCloud only offers a preview of this track.', 'unavailable');
    },
    ytSearch: async () => [ytMatch],
  });
  const stream = await resolver.resolveStream(SC_MATCH);
  assert.equal(stream.source, 'youtube');
  assert.equal(stream.matchedTrack.trackId, 'yt:other');
  assert.equal(stream.fallback.from, 'soundcloud');
  assert.equal(stream.fallback.to, 'youtube');
  assert.ok(calls.some(([name, source]) => name === 'catalog.searchSource' && source === 'youtube'));
});

test('no match keeps the original error readable', async () => {
  const { resolver } = makeResolver({
    ytStream: async () => {
      throw new ProviderError('Sign in to confirm you’re not a bot.', 'loginRequired');
    },
    scSearch: async () => [],
  });
  await assert.rejects(
    () => resolver.resolveStream(YT_TRACK),
    (error) => {
      assert.match(error.message, /^Couldn’t play “One More Time”\./);
      assert.match(error.message, /YouTube Music could not play it: Sign in to confirm you’re not a bot\./);
      assert.match(error.message, /No matching recording was found on SoundCloud\./);
      assert.equal(error.attempts.length, 1);
      return true;
    },
  );
});

test('a same-source match is never used as fallback', async () => {
  const { resolver } = makeResolver({
    ytStream: async () => {
      throw new ProviderError('Video unavailable', 'unavailable');
    },
    scSearch: async () => [{ ...YT_TRACK, source: 'soundcloud' }],
  });
  await assert.rejects(
    () => resolver.resolveStream(YT_TRACK),
    /No matching recording was found on SoundCloud\./,
  );
});

test('when the matched track also fails, the error names both reasons', async () => {
  const { resolver, calls } = makeResolver({
    ytStream: async () => {
      throw new ProviderError('Sign in to confirm you’re not a bot.', 'loginRequired');
    },
    scSearch: async () => [SC_MATCH],
    scStream: async () => {
      throw new ProviderError('SoundCloud only offers a preview of this track.', 'unavailable');
    },
  });
  await assert.rejects(
    () => resolver.resolveStream(YT_TRACK),
    (error) => {
      assert.match(error.message, /YouTube Music could not play it: Sign in to confirm you’re not a bot\./);
      assert.match(error.message, /SoundCloud could not play the matched track either: SoundCloud only offers a preview of this track\./);
      assert.equal(error.attempts.length, 2);
      assert.equal(error.attempts[1].source, 'soundcloud');
      return true;
    },
  );
  // One hop only: YouTube is not retried after the SoundCloud match fails.
  assert.equal(calls.filter(([name]) => name === 'youtube.streamForTrack').length, 1);
  assert.equal(calls.filter(([name]) => name === 'soundcloud.streamForTrack').length, 1);
});

test('a missing track or missing title is rejected', async () => {
  const { resolver } = makeResolver();
  await assert.rejects(() => resolver.resolveStream(null), /No track was selected\./);
  await assert.rejects(() => resolver.resolveStream({ trackId: 'yt:1', title: '' }), /No track was selected\./);
});

test('a track with no known source matches through the merged catalog', async () => {
  const legacy = { trackId: 'local:old', title: 'One More Time', artist: 'Daft Punk', duration: 321 };
  const { resolver, calls } = makeResolver({ sharedCatalog: [SC_MATCH] });
  const stream = await resolver.resolveStream(legacy);
  assert.equal(stream.source, 'soundcloud');
  assert.equal(stream.matchedTrack.trackId, 'sc:100');
  assert.ok(calls.some(([name]) => name === 'catalog.search'));
});
