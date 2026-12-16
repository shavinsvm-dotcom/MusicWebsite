'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  coverURL,
  durationFromText,
  trackCountFromText,
  mapTrack,
  mapCard,
  mapRowCollection,
  mapHomeCollection,
  mapQueueTrack,
  mapReleaseItem,
  parseSearchEntries,
  mergeSearch,
  hasVerifiedBadge,
  hasExplicitBadge,
  resizedArtwork,
  isOfficialVideoType,
} = require('../lib/youtubeCatalog.cjs');

function artistEndpoint(browseId = 'UC1') {
  return {
    browseId,
    browseEndpointContextSupportedConfigs: {
      browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_ARTIST' },
    },
  };
}

function albumEndpoint(browseId = 'MPREb_1') {
  return {
    browseId,
    browseEndpointContextSupportedConfigs: {
      browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_ALBUM' },
    },
  };
}

function playlistEndpoint(browseId = 'VLPL1') {
  return {
    browseId,
    browseEndpointContextSupportedConfigs: {
      browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_PLAYLIST' },
    },
  };
}

function listRow(videoId, title, options = {}) {
  const metadataRuns = [
    { text: options.artist || 'Daft Punk', navigationEndpoint: { browseEndpoint: artistEndpoint(options.artistId || 'UC1') } },
    { text: ' • ' },
    { text: options.album || 'Discovery', navigationEndpoint: { browseEndpoint: albumEndpoint(options.albumId || 'MPREb_1') } },
    { text: ' • ' },
    { text: options.year || '2001' },
  ];
  const renderer = {
    flexColumns: [
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: title, navigationEndpoint: { watchEndpoint: { videoId } } }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: metadataRuns } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: options.duration || '3:21' }] } } },
    ],
    fixedColumns: [{ musicResponsiveListItemFixedColumnRenderer: { text: { runs: [{ text: options.duration || '3:21' }] } } }],
    thumbnail: { thumbnails: [{ url: 'https://img.example/abc=w60-h60-l90-rj', width: 60, height: 60 }] },
    navigationEndpoint: { watchEndpoint: { videoId } },
    musicVideoType: options.videoType || 'MUSIC_VIDEO_TYPE_ATV',
  };
  if (options.verified) renderer.badges = [{ musicInlineBadgeRenderer: { icon: { iconType: 'MUSIC_NOTE_VERIFIED' } } }];
  if (options.explicit) renderer.badges = [{ musicInlineBadgeRenderer: { icon: { iconType: 'MUSIC_EXPLICIT_BADGE' } } }];
  return { musicResponsiveListItemRenderer: renderer };
}

const ALBUM_ROW = {
  musicResponsiveListItemRenderer: {
    flexColumns: [
      {
        musicResponsiveListItemFlexColumnRenderer: {
          text: { runs: [{ text: 'Discovery', navigationEndpoint: { browseEndpoint: albumEndpoint('MPREb_7') } }] },
        },
      },
      {
        musicResponsiveListItemFlexColumnRenderer: {
          text: { runs: [{ text: 'Daft Punk' }, { text: ' • ' }, { text: '2001' }, { text: ' • ' }, { text: '14 songs' }] },
        },
      },
    ],
    navigationEndpoint: { browseEndpoint: albumEndpoint('MPREb_7') },
    thumbnail: { thumbnails: [{ url: 'https://img.example/album=w60-h60', width: 60, height: 60 }] },
  },
};

test('coverURL picks the largest square thumbnail and resizes it', () => {
  const thumbnail = {
    thumbnails: [
      { url: 'https://img.example/a=w60-h60-l90-rj', width: 60, height: 60 },
      { url: 'https://img.example/a=w120-h120', width: 120, height: 120 },
      { url: 'https://img.example/a=w200-h100', width: 200, height: 100 },
    ],
  };
  assert.equal(coverURL(thumbnail), 'https://img.example/a=w544-h544-l90-rj');
  assert.equal(coverURL({}), null);
  assert.equal(resizedArtwork('https://img.example/a=s120-c-k'), 'https://img.example/a=w544-h544-l90-rj');
  assert.equal(resizedArtwork('https://img.example/plain'), 'https://img.example/plain');
});

test('duration, track count and badge helpers', () => {
  assert.equal(durationFromText('3:21'), 201);
  assert.equal(durationFromText('1:02:03'), 3723);
  assert.equal(durationFromText('bad'), null);
  assert.equal(durationFromText('1:75'), null);
  assert.equal(trackCountFromText('14 songs'), 14);
  assert.equal(trackCountFromText('1,234 tracks'), 1234);
  assert.equal(trackCountFromText('Daft Punk • 2001'), null);
  assert.equal(hasVerifiedBadge({ badges: [{ musicInlineBadgeRenderer: { icon: { iconType: 'MUSIC_NOTE_VERIFIED' } } }] }), true);
  assert.equal(hasVerifiedBadge({ badges: [] }), false);
  assert.equal(hasExplicitBadge({ badges: [{ musicInlineBadgeRenderer: { icon: { iconType: 'MUSIC_EXPLICIT_BADGE' } } }] }), true);
  assert.equal(isOfficialVideoType('MUSIC_VIDEO_TYPE_ATV'), true);
  assert.equal(isOfficialVideoType('MUSIC_VIDEO_TYPE_UGC'), false);
});

test('mapTrack parses a YouTube Music song row', () => {
  const track = mapTrack(listRow('vid123', 'One More Time'));
  assert.equal(track.trackId, 'yt:vid123');
  assert.equal(track.providerTrackID, 'yt:vid123');
  assert.equal(track.source, 'youtube');
  assert.equal(track.title, 'One More Time');
  assert.equal(track.artist, 'Daft Punk');
  assert.equal(track.album, 'Discovery');
  assert.equal(track.duration, 201);
  assert.equal(track.year, 2001);
  assert.equal(track.verified, true);
  assert.equal(track.unavailable, false);
  assert.equal(track.artworkURL, 'https://img.example/abc=w544-h544-l90-rj');
  assert.equal(track.pageURL, 'https://www.youtube.com/watch?v=vid123');
});

test('mapTrack supports fallback artists and skips greyed-out unplayable rows', () => {
  const row = {
    musicResponsiveListItemRenderer: {
      playlistItemData: { videoId: 'h1' },
      flexColumns: [
        { musicResponsiveListItemFlexColumnRenderer: { text: { simpleText: 'Hidden Song' } } },
        {
          musicResponsiveListItemFlexColumnRenderer: {
            text: { runs: [{ text: 'Uploader Name' }, { text: ' • ' }, { text: '45 plays' }, { text: ' • ' }, { text: '2:30' }] },
          },
        },
      ],
      musicItemRendererDisplayPolicy: 'MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT',
    },
  };
  assert.equal(mapTrack(row), null);
  delete row.musicResponsiveListItemRenderer.musicItemRendererDisplayPolicy;
  const track = mapTrack(row, ['Fallback Artist']);
  assert.equal(track.title, 'Hidden Song');
  assert.equal(track.artist, 'Fallback Artist');
  assert.equal(track.duration, 150);
  assert.equal(track.plays, 45);
  assert.equal(track.verified, false);
});

test('mapRowCollection parses albums, artists and playlists', () => {
  const album = mapRowCollection(ALBUM_ROW);
  assert.equal(album.kind, 'album');
  assert.equal(album.browseId, 'MPREb_7');
  assert.equal(album.id, 'yt_album:MPREb_7');
  assert.equal(album.title, 'Discovery');
  assert.equal(album.subtitle, 'Daft Punk');
  assert.equal(album.trackCount, 14);
  assert.equal(album.year, 2001);
  assert.equal(album.source, 'youtube');

  const artistRow = {
    musicResponsiveListItemRenderer: {
      flexColumns: [
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Daft Punk', navigationEndpoint: { browseEndpoint: artistEndpoint('UC9') } }] } } },
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Artist' }, { text: ' • ' }, { text: '74.8M monthly audience' }] } } },
      ],
      navigationEndpoint: { browseEndpoint: artistEndpoint('UC9') },
      badges: [{ musicInlineBadgeRenderer: { icon: { iconType: 'MUSIC_NOTE_VERIFIED' } } }],
    },
  };
  const artist = mapRowCollection(artistRow);
  assert.equal(artist.kind, 'artist');
  assert.equal(artist.subtitle, 'Artist');
  assert.equal(artist.verified, true);

  const playlistRow = {
    musicResponsiveListItemRenderer: {
      flexColumns: [
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Daft Punk Mix', navigationEndpoint: { browseEndpoint: playlistEndpoint('VLPL9') } }] } } },
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Revive Music' }, { text: ' • ' }, { text: 'Playlist' }, { text: ' • ' }, { text: '50 songs' }] } } },
      ],
      navigationEndpoint: { browseEndpoint: playlistEndpoint('VLPL9') },
    },
  };
  const playlist = mapRowCollection(playlistRow);
  assert.equal(playlist.kind, 'playlist');
  assert.equal(playlist.subtitle, 'Revive Music');
  assert.equal(playlist.trackCount, 50);
  assert.equal(playlist.verified, null);
});

test('mapCard handles songs, artist cards and album cards', () => {
  const songCard = {
    title: { runs: [{ text: 'One More Time' }] },
    subtitle: { runs: [{ text: 'Daft Punk' }, { text: ' • ' }, { text: 'Discovery' }, { text: ' • ' }, { text: '2001' }] },
    thumbnail: { thumbnails: [{ url: 'https://img.example/card=w60-h60', width: 60, height: 60 }] },
    onTap: { watchEndpoint: { videoId: 'cardVid' } },
    musicVideoType: 'MUSIC_VIDEO_TYPE_OMV',
  };
  const song = mapCard(songCard);
  assert.equal(song.track.trackId, 'yt:cardVid');
  assert.equal(song.track.title, 'One More Time');
  assert.equal(song.track.artist, 'Daft Punk');
  assert.equal(song.track.year, 2001);
  assert.equal(song.track.verified, true);
  assert.equal(song.track.audioVariant, null);

  const artistCard = {
    title: { runs: [{ text: 'Daft Punk', navigationEndpoint: { browseEndpoint: artistEndpoint('UCcard') } }] },
    subtitle: { runs: [{ text: 'Artist' }] },
    thumbnail: { thumbnails: [{ url: 'https://img.example/artist=w60-h60', width: 60, height: 60 }] },
    onTap: { browseEndpoint: artistEndpoint('UCcard') },
    badges: [{ musicInlineBadgeRenderer: { icon: { iconType: 'MUSIC_NOTE_VERIFIED' } } }],
  };
  const artist = mapCard(artistCard);
  assert.equal(artist.collection.kind, 'artist');
  assert.equal(artist.collection.browseId, 'UCcard');
  assert.equal(artist.collection.verified, true);

  const albumCard = {
    title: { runs: [{ text: 'Discovery' }] },
    subtitle: { runs: [{ text: 'Daft Punk', navigationEndpoint: { browseEndpoint: artistEndpoint('UC1') } }, { text: ' • ' }, { text: '2001' }] },
    thumbnail: { thumbnails: [{ url: 'https://img.example/album=w60-h60', width: 60, height: 60 }] },
    onTap: { browseEndpoint: albumEndpoint('MPREb_card') },
  };
  const album = mapCard(albumCard);
  assert.equal(album.collection.kind, 'album');
  assert.equal(album.collection.subtitle, 'Daft Punk');
  assert.equal(album.collection.year, 2001);

  assert.equal(mapCard({ title: { simpleText: 'No endpoint' } }), null);
});

test('mapHomeCollection and mapReleaseItem map two-row items', () => {
  const item = {
    musicTwoRowItemRenderer: {
      title: { runs: [{ text: 'Discovery', navigationEndpoint: { browseEndpoint: albumEndpoint('MPREb_home') } }] },
      subtitle: { simpleText: 'Album • Daft Punk' },
      thumbnailRenderer: { musicThumbnailRenderer: { thumbnail: { thumbnails: [{ url: 'https://img.example/h=w60-h60', width: 60, height: 60 }] } } },
    },
  };
  const collection = mapHomeCollection(item);
  assert.equal(collection.kind, 'album');
  assert.equal(collection.browseId, 'MPREb_home');
  assert.equal(collection.subtitle, 'Album • Daft Punk');
  assert.equal(mapReleaseItem(item, true).subtitle, 'Single');
  assert.equal(mapReleaseItem(item, false).subtitle, 'Album');
});

test('parseSearchEntries reads the card shelf, shelf rows and dedupes', () => {
  const topCard = {
    musicCardShelfRenderer: {
      title: { runs: [{ text: 'One More Time' }] },
      subtitle: { runs: [{ text: 'Daft Punk' }, { text: ' • ' }, { text: 'Discovery' }] },
      thumbnail: { thumbnails: [{ url: 'https://img.example/card=w60-h60', width: 60, height: 60 }] },
      onTap: { watchEndpoint: { videoId: 'cardVid' } },
      contents: [
        listRow('childVid', 'One More Time (Radio Edit)', { duration: '3:56' }),
        listRow('childVid', 'One More Time (Radio Edit)', { duration: '3:56' }),
      ],
    },
  };
  const response = {
    contents: {
      tabbedSearchResultsRenderer: {
        tabs: [{
          tabRenderer: {
            content: {
              sectionListRenderer: {
                contents: [
                  topCard,
                  {
                    musicShelfRenderer: {
                      contents: [
                        listRow('rowVid', 'One More Time', { verified: true }),
                        ALBUM_ROW,
                      ],
                    },
                  },
                ],
              },
            },
          },
        }],
      },
    },
  };
  const entries = parseSearchEntries(response);
  const tracks = entries.filter((entry) => entry.track).map((entry) => entry.track);
  const collections = entries.filter((entry) => entry.collection).map((entry) => entry.collection);
  assert.deepEqual(tracks.map((track) => track.providerTrackID), ['yt:cardVid', 'yt:childVid', 'yt:rowVid']);
  assert.equal(collections.length, 1);
  assert.equal(collections[0].browseId, 'MPREb_7');

  const fallback = parseSearchEntries({ arbitrary: { nested: [listRow('deepVid', 'Deep Song')] } });
  assert.equal(fallback.length, 1);
  assert.equal(fallback[0].track.providerTrackID, 'yt:deepVid');
});

function ytTrack(id, title, duration = 321, artist = 'Daft Punk') {
  return {
    trackId: `yt:${id}`,
    source: 'youtube',
    providerTrackID: `yt:${id}`,
    title,
    artist,
    duration,
    verified: true,
  };
}

test('mergeSearch keeps the exact YouTube track, drops junk and repeated recordings', () => {
  const exact = ytTrack('exact', 'One More Time');
  const edit = ytTrack('edit', 'One More Time (Radio Edit)', 236);
  const mixed = [
    { collection: { id: 'yt_artist:UC1', browseId: 'UC1', kind: 'artist', source: 'youtube', title: 'Daft Punk' } },
    { track: ytTrack('top', 'One More Time') },
  ];
  const tracks = [{ track: exact }, { track: edit }];
  const videos = [
    { track: ytTrack('react', 'Daft Punk - One More Time (Reaction)', 60, 'Some Channel') },
    { track: ytTrack('video', 'One More Time (Official Video)') },
  ];
  const result = mergeSearch('Daft Punk One More Time', mixed, tracks, videos);
  assert.equal(result.collections.length, 1);
  assert.equal(result.collections[0].browseId, 'UC1');
  assert.deepEqual(result.tracks.map((track) => track.providerTrackID), ['yt:exact', 'yt:edit']);
});

test('mergeSearch returns empty lists for empty input', () => {
  assert.deepEqual(mergeSearch('anything', [], [], []), { tracks: [], collections: [] });
});

test('mapQueueTrack parses a watch-next queue row', () => {
  const raw = {
    playlistPanelVideoRenderer: {
      videoId: 'q1',
      title: { runs: [{ text: 'Around the World' }] },
      longBylineText: {
        runs: [{
          text: 'Daft Punk',
          navigationEndpoint: { browseEndpoint: artistEndpoint('UC1') },
        }],
      },
      lengthText: { simpleText: '7:09' },
      thumbnail: { thumbnails: [{ url: 'https://img.example/q=w60-h60', width: 60, height: 60 }] },
    },
  };
  const track = mapQueueTrack(raw);
  assert.equal(track.trackId, 'yt:q1');
  assert.equal(track.title, 'Around the World');
  assert.equal(track.artist, 'Daft Punk');
  assert.equal(track.duration, 429);
  assert.equal(track.verified, true);
  assert.equal(mapQueueTrack({ playlistPanelVideoRenderer: {} }), null);
});
