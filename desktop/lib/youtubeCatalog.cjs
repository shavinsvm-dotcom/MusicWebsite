'use strict';

// YouTube Music InnerTube catalog ported from ios/MOTIF/YouTubeCatalog.swift:
// search (mixed + songs + videos merged), home browse, albums, playlists,
// artists, track lookup and radio.

const {
  parsePlayCount,
  isPlayCountText,
  matchesQueryWell,
  isJunkVideo,
} = require('./searchText.cjs');
const { artistNames } = require('./trackMatching.cjs');
const { dedupeRepeatedRecordings } = require('./searchMerge.cjs');
const { ProviderError } = require('./youtubeProvider.cjs');

const SAFARI_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';

const WEB_REMIX = {
  name: 'WEB_REMIX',
  version: '1.20260911.08.00',
  clientID: '67',
  origin: 'https://music.youtube.com',
  userAgent: SAFARI_UA,
};

const WEB = {
  name: 'WEB',
  version: '2.20260910.00.00',
  clientID: '1',
  origin: 'https://www.youtube.com',
  userAgent: SAFARI_UA,
};

const SEARCH_FILTERS = {
  track: 'EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D',
  video: 'EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D',
  artist: 'EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D',
  album: 'EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D',
  playlist: 'EgWKAQIoAWoKEAkQBRAKEAMQBA%3D%3D',
};

function isObj(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function rec(value) {
  return isObj(value) ? value : null;
}

function arr(value) {
  return Array.isArray(value) ? value : [];
}

function walk(value, visit, depth = 0) {
  if (depth >= 64) return;
  if (isObj(value)) {
    if (visit(value)) return;
    for (const child of Object.values(value)) walk(child, visit, depth + 1);
  } else if (Array.isArray(value)) {
    for (const child of value) walk(child, visit, depth + 1);
  }
}

function findFirst(value, key) {
  let found = null;
  walk(value, (node) => {
    if (found) return true;
    if (isObj(node[key])) {
      found = node[key];
      return true;
    }
    return false;
  });
  return found;
}

function text(value) {
  if (typeof value === 'string') return value;
  const node = rec(value);
  if (!node) return null;
  if (typeof node.simpleText === 'string') {
    const trimmed = node.simpleText.trim();
    return trimmed || null;
  }
  if (typeof node.content === 'string') {
    const trimmed = node.content.trim();
    if (trimmed) return trimmed;
  }
  const joined = runs(value)
    .map((run) => (typeof run.text === 'string' ? run.text : ''))
    .join('')
    .trim();
  return joined || null;
}

function runs(value) {
  const node = rec(value);
  return Array.isArray(node?.runs) ? node.runs.filter(isObj) : [];
}

function browseEndpoint(value) {
  const node = rec(value);
  if (!node) return null;
  return rec(rec(node.navigationEndpoint)?.browseEndpoint);
}

function pageType(endpoint) {
  const config = rec(endpoint?.browseEndpointContextSupportedConfigs);
  const musicConfig = rec(config?.browseEndpointContextMusicConfig);
  return typeof musicConfig?.pageType === 'string' ? musicConfig.pageType : null;
}

function resizedArtwork(value) {
  let result = String(value);
  if (/=w\d+-h\d+/.test(result)) {
    return result.replace(/=w\d+-h\d+(?:-[a-zA-Z0-9_-]+)*/, '=w544-h544-l90-rj');
  }
  if (/=s\d+/.test(result)) {
    return result.replace(/=s\d+(?:-[a-zA-Z0-9_-]+)*/, '=w544-h544-l90-rj');
  }
  return result;
}

function coverURL(thumbnail) {
  const entries = [];
  walk(thumbnail ?? {}, (node) => {
    const thumbnails = node.thumbnails;
    if (Array.isArray(thumbnails)) {
      for (const entry of thumbnails) {
        if (!isObj(entry) || typeof entry.url !== 'string') continue;
        entries.push({ url: entry.url, width: Number(entry.width) || 0, height: Number(entry.height) || 0 });
      }
    }
    return false;
  });
  if (entries.length === 0) return null;
  const bySize = (a, b) => Math.max(b.width, b.height) - Math.max(a.width, a.height);
  const square = entries.filter((entry) => entry.width > 0 && entry.height > 0 && entry.width === entry.height).sort(bySize)[0];
  const chosen = square || [...entries].sort(bySize)[0];
  return chosen ? resizedArtwork(chosen.url) : null;
}

function durationFromText(value) {
  const parts = String(value ?? '').trim().split(':');
  if (parts.length !== 2 && parts.length !== 3) return null;
  if (!parts.every((part) => /^\d+$/.test(part))) return null;
  const numbers = parts.map(Number);
  const seconds = numbers[numbers.length - 1];
  const minutes = numbers[numbers.length - 2];
  const hours = numbers.length === 3 ? numbers[0] : 0;
  if (seconds >= 60) return null;
  if (numbers.length === 3 && minutes >= 60) return null;
  const total = hours * 3600 + minutes * 60 + seconds;
  return total > 0 ? total : null;
}

function trackCountFromText(value) {
  const match = /([\d,]+)\s+(?:songs?|tracks?)\b/i.exec(String(value ?? ''));
  if (!match) return null;
  const count = Number(match[1].replace(/,/g, ''));
  return Number.isFinite(count) ? count : null;
}

function runSegments(runList) {
  let segments = [''];
  for (const run of runList) {
    if (typeof run.text !== 'string') continue;
    if (run.text.trim() === '•') segments.push('');
    else segments[segments.length - 1] += run.text;
  }
  return segments.map((segment) => segment.trim()).filter(Boolean);
}

function metadataSegments(metadata) {
  return metadata
    .flatMap((value) => String(value).split('•'))
    .map((segment) => segment.trim())
    .filter(Boolean);
}

function yearFromRuns(runList) {
  for (const run of runList) {
    if (typeof run.text === 'string' && /^\d{4}$/.test(run.text.trim())) return Number(run.text.trim());
  }
  return null;
}

function playsFromRuns(runList) {
  for (const run of runList) {
    if (typeof run.text !== 'string') continue;
    const plays = parsePlayCount(run.text);
    if (plays !== null) return plays;
  }
  return null;
}

function durationFromRuns(runList) {
  for (const run of runList) {
    if (typeof run.text !== 'string') continue;
    const value = durationFromText(run.text);
    if (value !== null) return value;
  }
  return 0;
}

const NON_ARTIST_SEGMENTS = new Set(['song', 'video', 'episode', 'single', 'album', 'ep', 'playlist', 'artist']);

function isMeaningfulArtistSegment(segment) {
  const lower = segment.toLowerCase();
  if (NON_ARTIST_SEGMENTS.has(lower)) return false;
  if (durationFromText(segment) !== null) return false;
  if (isPlayCountText(segment)) return false;
  if (/^\d{4}$/.test(segment)) return false;
  if (lower.includes('monthly') || lower.includes('subscriber')) return false;
  return true;
}

function plainArtistNames(runList) {
  for (const segment of runSegments(runList)) {
    if (!isMeaningfulArtistSegment(segment)) continue;
    const names = segment
      .split(',')
      .flatMap((part) => part.split(' & '))
      .map((name) => name.trim())
      .filter(Boolean);
    if (names.length > 0) return names;
  }
  return [];
}

function plainSubtitleArtists(runList) {
  return plainArtistNames(runList).map((name) => ({ id: '', name }));
}

function albumHeuristic(runList) {
  const meaningful = runSegments(runList).filter(isMeaningfulArtistSegment);
  return meaningful.length >= 2 ? meaningful[1] : '';
}

function runsToArtists(runList, acceptUserChannel = true) {
  const artists = [];
  for (const run of runList) {
    const endpoint = browseEndpoint(run);
    const type = pageType(endpoint);
    const accepted = type === 'MUSIC_PAGE_TYPE_ARTIST'
      || (acceptUserChannel && type === 'MUSIC_PAGE_TYPE_USER_CHANNEL');
    if (!accepted) continue;
    const browseID = endpoint?.browseId;
    const name = String(run.text ?? '').trim();
    if (typeof browseID !== 'string' || !name) continue;
    if (!artists.some((item) => item.name.toLowerCase() === name.toLowerCase())) {
      artists.push({ id: browseID, name });
    }
  }
  return artists;
}

function albumFromRuns(runList) {
  for (const run of runList) {
    if (pageType(browseEndpoint(run)) !== 'MUSIC_PAGE_TYPE_ALBUM') continue;
    const title = String(run.text ?? '').trim();
    if (title) return title;
  }
  return null;
}

function isOfficialVideoType(type) {
  return type === 'MUSIC_VIDEO_TYPE_ATV' || type === 'MUSIC_VIDEO_TYPE_OMV';
}

function videoType(value) {
  let found = null;
  walk(value, (node) => {
    if (found) return true;
    if (typeof node.musicVideoType === 'string') {
      found = node.musicVideoType;
      return true;
    }
    return false;
  });
  return found;
}

function hasVerifiedBadge(value, depth = 0) {
  if (depth >= 24) return false;
  if (Array.isArray(value)) return value.some((item) => hasVerifiedBadge(item, depth + 1));
  const node = rec(value);
  if (!node) return false;
  const badge = rec(node.musicInlineBadgeRenderer);
  const icon = rec(badge?.icon);
  const iconType = typeof icon?.iconType === 'string' ? icon.iconType : '';
  if (iconType.includes('VERIFIED') || iconType === 'CHECK_CIRCLE_THICK') return true;
  const metadata = rec(node.metadataBadgeRenderer);
  if (typeof metadata?.style === 'string' && metadata.style.includes('VERIFIED')) return true;
  return Object.values(node).some((child) => hasVerifiedBadge(child, depth + 1));
}

function hasExplicitBadge(value, depth = 0) {
  if (depth >= 24) return false;
  if (Array.isArray(value)) return value.some((item) => hasExplicitBadge(item, depth + 1));
  const node = rec(value);
  if (!node) return false;
  const badge = rec(node.musicInlineBadgeRenderer);
  if (rec(badge?.icon)?.iconType === 'MUSIC_EXPLICIT_BADGE') return true;
  return Object.values(node).some((child) => hasExplicitBadge(child, depth + 1));
}

function isUnplayableRow(renderer) {
  if (renderer?.musicItemRendererDisplayPolicy !== 'MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT') return false;
  if (renderer.menu !== undefined && renderer.menu !== null) return false;
  return !JSON.stringify(renderer).includes('"watchEndpoint"');
}

function watchID(value) {
  const node = rec(value);
  if (!node) return null;
  const playlistItem = rec(node.playlistItemData);
  if (typeof playlistItem?.videoId === 'string') return playlistItem.videoId;
  const endpoint = rec(node.navigationEndpoint);
  const watch = rec(endpoint?.watchEndpoint);
  if (typeof watch?.videoId === 'string') return watch.videoId;
  const overlay = rec(node.overlay);
  const renderer = rec(overlay?.musicItemThumbnailOverlayRenderer);
  const content = rec(renderer?.content);
  const play = rec(content?.musicPlayButtonRenderer);
  const playEndpoint = rec(play?.playNavigationEndpoint);
  const playWatch = rec(playEndpoint?.watchEndpoint);
  if (typeof playWatch?.videoId === 'string') return playWatch.videoId;
  return null;
}

function endpointFrom(card, titleRun, kind, idKey) {
  const candidates = [];
  if (card.onTap !== undefined && card.onTap !== null) candidates.push(card.onTap);
  if (titleRun?.navigationEndpoint) candidates.push(titleRun.navigationEndpoint);
  if (card.navigationEndpoint) candidates.push(card.navigationEndpoint);
  const overlay = rec(rec(card.thumbnailOverlay)?.musicItemThumbnailOverlayRenderer);
  const play = rec(rec(overlay?.content)?.musicPlayButtonRenderer);
  if (play?.playNavigationEndpoint) candidates.push(play.playNavigationEndpoint);
  for (const button of arr(card.buttons)) {
    const renderer = rec(rec(button)?.buttonRenderer);
    if (renderer?.command) candidates.push(renderer.command);
    if (renderer?.navigationEndpoint) candidates.push(renderer.navigationEndpoint);
  }
  for (const candidate of candidates) {
    const endpoint = rec(rec(candidate)?.[kind]);
    if (endpoint && typeof endpoint[idKey] === 'string') return endpoint;
  }
  return null;
}

function watchPageURL(videoID) {
  return `https://www.youtube.com/watch?v=${videoID}`;
}

function makeTrack(videoID, fields) {
  return {
    trackId: `yt:${videoID}`,
    id: `yt:${videoID}`,
    source: 'youtube',
    providerTrackID: `yt:${videoID}`,
    title: fields.title,
    artist: fields.artist,
    album: fields.album || '',
    duration: Number(fields.duration) || 0,
    artworkURL: fields.artworkURL || `https://i.ytimg.com/vi/${videoID}/hqdefault.jpg`,
    pageURL: watchPageURL(videoID),
    year: fields.year ?? null,
    plays: fields.plays ?? null,
    explicit: fields.explicit === true,
    audioVariant: fields.audioVariant || null,
    verified: fields.verified === true,
    unavailable: false,
    playable: true,
  };
}

function makeCollection(browseID, fields) {
  const kind = fields.kind;
  return {
    id: `yt_${kind}:${browseID}`,
    browseId: browseID,
    kind,
    source: 'youtube',
    title: fields.title,
    subtitle: fields.subtitle || (kind === 'album' ? 'Album' : kind === 'playlist' ? 'Playlist' : 'Artist'),
    artworkURL: fields.artworkURL || null,
    trackCount: fields.trackCount ?? null,
    year: fields.year ?? null,
    verified: fields.verified ?? null,
    tracks: [],
  };
}

// ---- Search parsing ---------------------------------------------------------

function cardFallbackArtists(card) {
  const titleRun = runs(card.title)[0];
  const browse = browseEndpoint(titleRun) || browseEndpoint(card);
  if (pageType(browse) === 'MUSIC_PAGE_TYPE_ARTIST') {
    const name = text(card.title);
    if (name) return [name];
  }
  return runsToArtists(runs(card.subtitle)).map((item) => item.name);
}

function mapCard(card) {
  const title = text(card.title);
  if (!title) return null;
  const titleRun = runs(card.title)[0];
  const browse = endpointFrom(card, titleRun, 'browseEndpoint', 'browseId');
  const watch = endpointFrom(card, titleRun, 'watchEndpoint', 'videoId');
  const subtitleRuns = runs(card.subtitle);
  const cover = coverURL(card.thumbnail);
  const type = pageType(browse);

  if (type === 'MUSIC_PAGE_TYPE_ARTIST' && typeof browse?.browseId === 'string') {
    return {
      collection: makeCollection(browse.browseId, {
        kind: 'artist',
        title,
        subtitle: 'Artist',
        artworkURL: cover,
        verified: hasVerifiedBadge(card),
      }),
    };
  }
  if (type === 'MUSIC_PAGE_TYPE_ALBUM' && typeof browse?.browseId === 'string') {
    const artists = runsToArtists(subtitleRuns, false).map((item) => item.name);
    return {
      collection: makeCollection(browse.browseId, {
        kind: 'album',
        title,
        subtitle: artists.length ? artists.join(', ') : 'Album',
        artworkURL: cover,
        year: yearFromRuns(subtitleRuns),
      }),
    };
  }
  if (type === 'MUSIC_PAGE_TYPE_PLAYLIST' && typeof browse?.browseId === 'string') {
    const author = subtitleRuns
      .map((run) => String(run.text ?? '').trim())
      .find((value) => value && value !== '•');
    return {
      collection: makeCollection(browse.browseId, {
        kind: 'playlist',
        title,
        subtitle: author || 'Playlist',
        artworkURL: cover,
      }),
    };
  }
  if (typeof watch?.videoId === 'string') {
    const linked = runsToArtists(subtitleRuns);
    const artists = linked.length ? linked : plainSubtitleArtists(subtitleRuns);
    const album = albumFromRuns(subtitleRuns);
    return {
      track: makeTrack(watch.videoId, {
        title,
        artist: artists.length ? artists.map((item) => item.name).join(', ') : 'Unknown artist',
        album: album || '',
        duration: durationFromRuns(subtitleRuns),
        artworkURL: cover,
        year: yearFromRuns(subtitleRuns),
        plays: playsFromRuns(subtitleRuns),
        explicit: hasExplicitBadge(card),
        verified: hasVerifiedBadge(card) || isOfficialVideoType(videoType(card)),
      }),
    };
  }
  return null;
}

function mapTrack(raw, fallbackArtists = [], verifiedByDefault = false) {
  const outer = rec(raw) || {};
  const renderer = rec(outer.musicResponsiveListItemRenderer) || outer;
  const columns = arr(renderer.flexColumns).map(rec).filter(Boolean);
  if (columns.length === 0) return null;
  const titleText = rec(columns[0].musicResponsiveListItemFlexColumnRenderer)?.text;
  const title = text(titleText);
  if (!title) return null;
  const titleRun = runs(titleText)[0] || null;
  const videoID = watchID(renderer) || watchID(titleRun);
  if (!videoID) return null;
  if (isUnplayableRow(renderer)) return null;

  const metadataRuns = columns.slice(1).flatMap((column) =>
    runs(rec(column.musicResponsiveListItemFlexColumnRenderer)?.text));
  const fixedRuns = arr(renderer.fixedColumns)
    .map(rec)
    .filter(Boolean)
    .flatMap((column) => runs(rec(column.musicResponsiveListItemFixedColumnRenderer)?.text));
  const linked = runsToArtists(metadataRuns).map((item) => item.name);
  const artists = linked.length > 0
    ? linked
    : (fallbackArtists.length > 0 ? fallbackArtists : plainArtistNames(metadataRuns));
  const album = albumFromRuns(metadataRuns) || albumHeuristic(metadataRuns);
  const officialVideoType = videoType(renderer);
  const duration = durationFromRuns(metadataRuns) > 0
    ? durationFromRuns(metadataRuns)
    : durationFromRuns(fixedRuns);

  return makeTrack(videoID, {
    title,
    artist: artists.length ? artists.join(', ') : 'Unknown artist',
    album,
    duration,
    artworkURL: coverURL(renderer.thumbnail),
    year: yearFromRuns(metadataRuns),
    plays: playsFromRuns(metadataRuns),
    explicit: hasExplicitBadge(renderer),
    audioVariant: officialVideoType === 'MUSIC_VIDEO_TYPE_OMV' ? 'music-video' : null,
    verified: verifiedByDefault || isOfficialVideoType(officialVideoType) || hasVerifiedBadge(renderer),
  });
}

function mapRowCollection(raw) {
  const outer = rec(raw) || {};
  const renderer = rec(outer.musicResponsiveListItemRenderer) || outer;
  const columns = arr(renderer.flexColumns).map(rec).filter(Boolean);
  if (columns.length === 0) return null;
  const titleText = rec(columns[0].musicResponsiveListItemFlexColumnRenderer)?.text;
  const title = text(titleText);
  if (!title) return null;
  const titleRun = runs(titleText)[0] || null;
  const browse = browseEndpoint(renderer) || browseEndpoint(titleRun);
  const browseID = browse?.browseId;
  const type = pageType(browse);
  if (typeof browseID !== 'string' || !browseID) return null;

  const kind = type === 'MUSIC_PAGE_TYPE_ARTIST' ? 'artist'
    : type === 'MUSIC_PAGE_TYPE_ALBUM' ? 'album'
      : type === 'MUSIC_PAGE_TYPE_PLAYLIST' ? 'playlist'
        : null;
  if (!kind) return null;

  const metadata = columns.slice(1)
    .map((column) => text(rec(column.musicResponsiveListItemFlexColumnRenderer)?.text))
    .filter(Boolean);
  const metadataRuns = columns.slice(1).flatMap((column) =>
    runs(rec(column.musicResponsiveListItemFlexColumnRenderer)?.text));
  const artists = runsToArtists(metadataRuns).map((item) => item.name);
  const segments = metadataSegments(metadata);
  let subtitle = artists.join(', ');
  if (!subtitle) {
    subtitle = (kind === 'album' || kind === 'playlist')
      ? (segments[0] || (kind === 'album' ? 'Album' : 'Playlist'))
      : (segments[0] || 'Artist');
  }
  const countText = metadata.join(' • ');
  return makeCollection(browseID, {
    kind,
    title,
    subtitle,
    artworkURL: coverURL(renderer.thumbnail),
    trackCount: trackCountFromText(countText),
    year: kind === 'album' ? yearFromRuns(metadataRuns) : null,
    verified: kind === 'artist' ? hasVerifiedBadge(renderer) : null,
  });
}

function mapSearchItem(raw, fallbackArtists) {
  const outer = rec(raw);
  if (outer && rec(outer.musicCardShelfRenderer)) return mapCard(outer.musicCardShelfRenderer);
  const track = mapTrack(raw, fallbackArtists);
  if (track) return { track };
  const collection = mapRowCollection(raw);
  if (collection) return { collection };
  if (outer && text(outer.title) && (outer.onTap != null || outer.buttons != null)) {
    return mapCard(outer);
  }
  return null;
}

function parseSearchEntries(response) {
  const entries = [];
  const seen = new Set();
  function add(item) {
    if (!item) return;
    const key = item.track
      ? `track:${item.track.trackId}`
      : item.collection
        ? `collection:${item.collection.kind}:${item.collection.browseId}`
        : null;
    if (!key || seen.has(key)) return;
    seen.add(key);
    entries.push(item);
  }

  const top = rec(response?.contents);
  const tabs = arr(rec(top?.tabbedSearchResultsRenderer)?.tabs);
  const firstTab = tabs.map(rec).find(Boolean);
  const tabContent = rec(rec(firstTab?.tabRenderer)?.content);
  const sections = arr(rec(tabContent?.sectionListRenderer)?.contents).map(rec).filter(Boolean);

  for (const section of sections) {
    if (rec(section.musicCardShelfRenderer)) {
      const card = section.musicCardShelfRenderer;
      add(mapCard(card));
      const fallback = cardFallbackArtists(card);
      for (const child of arr(card.contents)) add(mapSearchItem(child, fallback));
      continue;
    }
    if (rec(section.musicShelfRenderer)) {
      for (const child of arr(section.musicShelfRenderer.contents)) add(mapSearchItem(child, []));
    }
    if (rec(section.itemSectionRenderer)) {
      for (const child of arr(section.itemSectionRenderer.contents)) add(mapSearchItem(child, []));
    }
  }

  if (entries.length === 0) {
    walk(response, (node) => {
      if (node.musicCardShelfRenderer !== undefined) {
        add(mapSearchItem(node, []));
      } else if (node.musicResponsiveListItemRenderer !== undefined) {
        add(mapSearchItem(node, []));
      }
      return false;
    });
  }
  return entries;
}

function mergeSearch(query, mixed, tracks, videos) {
  const entries = [];
  const seen = new Set();
  function add(entry) {
    if (!entry) return;
    const key = entry.track
      ? `track:${entry.track.trackId}`
      : entry.collection
        ? `collection:${entry.collection.kind}:${entry.collection.browseId}`
        : null;
    if (!key || seen.has(key)) return;
    seen.add(key);
    entries.push(entry);
  }
  function qualified(entry) {
    if (!entry?.track) return false;
    return matchesQueryWell(query, entry.track.title, artistNames(entry.track.artist))
      && !isJunkVideo(entry.track.title, query);
  }

  const topResult = mixed[0];
  if (topResult && !topResult.track) add(topResult);
  tracks.filter(qualified).forEach(add);
  mixed.forEach(add);
  if (topResult?.track && qualified(topResult)) add(topResult);
  videos.filter(qualified).forEach(add);
  tracks.forEach(add);

  const foundTracks = [];
  const foundCollections = [];
  for (const entry of entries) {
    if (entry.track) {
      if (!entry.track.unavailable) foundTracks.push(entry.track);
    }
    if (entry.collection) foundCollections.push(entry.collection);
  }
  return {
    tracks: dedupeRepeatedRecordings(foundTracks).slice(0, 30),
    collections: foundCollections.slice(0, 16),
  };
}

function mapHomeCollection(raw) {
  const outer = rec(raw) || {};
  const item = rec(outer.musicTwoRowItemRenderer) || outer;
  const title = text(item.title);
  if (!title) return null;
  const titleRun = runs(item.title)[0];
  const endpoint = browseEndpoint(titleRun) || browseEndpoint(item);
  const browseID = endpoint?.browseId;
  const type = pageType(endpoint);
  if (typeof browseID !== 'string' || !browseID) return null;
  const subtitle = text(item.subtitle) || '';
  const artwork = coverURL(item.thumbnailRenderer) || coverURL(item.thumbnail);
  if (type === 'MUSIC_PAGE_TYPE_ARTIST') {
    return makeCollection(browseID, {
      kind: 'artist',
      title,
      subtitle: subtitle || 'Artist',
      artworkURL: artwork,
      verified: hasVerifiedBadge(item),
    });
  }
  if (type === 'MUSIC_PAGE_TYPE_ALBUM') {
    return makeCollection(browseID, { kind: 'album', title, subtitle: subtitle || 'Album', artworkURL: artwork });
  }
  if (type === 'MUSIC_PAGE_TYPE_PLAYLIST') {
    return makeCollection(browseID, { kind: 'playlist', title, subtitle: subtitle || 'Playlist', artworkURL: artwork });
  }
  return null;
}

function parseCollectionTracks(response, { fallbackArtist = null, fallbackAlbum = null, artwork = null } = {}) {
  const tracks = [];
  const seen = new Set();
  walk(response, (node) => {
    if (node.musicResponsiveListItemRenderer === undefined) return false;
    const track = mapTrack(node, fallbackArtist ? [fallbackArtist] : [], true);
    if (!track || seen.has(track.trackId)) return false;
    seen.add(track.trackId);
    let value = track;
    if (!value.album && fallbackAlbum) value = { ...value, album: fallbackAlbum };
    if (!value.artworkURL && artwork) value = { ...value, artworkURL: artwork };
    tracks.push(value);
    return false;
  });
  return tracks;
}

function continuationToken(body) {
  const item = findFirst(body, 'continuationItemRenderer');
  if (item) {
    const inline = rec(rec(item.continuationEndpoint)?.continuationCommand)?.token;
    if (typeof inline === 'string' && inline) return inline;
  }
  const command = findFirst(body, 'continuationCommand');
  if (typeof command?.token === 'string' && command.token) return command.token;
  const endpoint = rec(findFirst(body, 'continuationEndpoint'));
  const token = rec(endpoint?.continuationCommand)?.token;
  if (typeof token === 'string' && token) return token;
  const next = findFirst(body, 'nextContinuationData');
  if (typeof next?.continuation === 'string' && next.continuation) return next.continuation;
  const reload = findFirst(body, 'reloadContinuationData');
  return typeof reload?.continuation === 'string' ? reload.continuation : null;
}

// ---- Artist helpers ---------------------------------------------------------

function monthlyListenersText(header) {
  if (!header) return null;
  const direct = text(rec(header.monthlyListenerCount));
  if (direct) return direct;
  const access = rec(rec(rec(header.monthlyListenerCount)?.accessibility)?.accessibilityData);
  const label = text(access);
  if (label) return label;
  const pattern = /[\d.,]+[KMBkmb]?\s*(?:monthly (?:audience|listeners)|слушателей за месяц|слухачів за місяць)/i;
  for (const key of ['subtitle', 'secondSubtitle']) {
    const value = text(rec(header[key]));
    const match = value ? pattern.exec(value) : null;
    if (match) return match[0];
  }
  return null;
}

function artistTopSongsBrowse(body) {
  let found = null;
  walk(body, (node) => {
    if (found) return true;
    const shelf = rec(node.musicShelfRenderer);
    if (!shelf) return false;
    const titleRun = runs(shelf.title)[0];
    const endpoint = browseEndpoint(titleRun) || rec(rec(shelf.bottomEndpoint)?.browseEndpoint);
    if (typeof endpoint?.browseId !== 'string') return false;
    found = { browseId: endpoint.browseId, params: typeof endpoint.params === 'string' ? endpoint.params : null };
    return true;
  });
  return found;
}

function releaseCarousels(body) {
  const found = [];
  walk(body, (node) => {
    const carousel = rec(node.musicCarouselShelfRenderer);
    if (!carousel) return false;
    const header = rec(rec(carousel.header)?.musicCarouselShelfBasicHeaderRenderer);
    const title = (text(header?.title) || '').toLowerCase();
    if (title === 'albums') found.push({ kind: 'albums', carousel });
    else if (title === 'singles & eps') found.push({ kind: 'singles', carousel });
    return true;
  });
  return found;
}

function discographyBrowses(body) {
  const found = [];
  for (const entry of releaseCarousels(body)) {
    const header = rec(rec(entry.carousel.header)?.musicCarouselShelfBasicHeaderRenderer);
    const titleEndpoint = browseEndpoint(runs(header?.title)[0]);
    const more = rec(rec(rec(header?.moreContentButton)?.buttonRenderer)?.navigationEndpoint);
    const endpoint = titleEndpoint || rec(more?.browseEndpoint);
    if (pageType(endpoint) !== 'MUSIC_PAGE_TYPE_ARTIST_DISCOGRAPHY' || typeof endpoint?.browseId !== 'string') continue;
    found.push({ kind: entry.kind, browseId: endpoint.browseId, params: typeof endpoint.params === 'string' ? endpoint.params : null });
  }
  return found;
}

function discographyItems(body) {
  const items = [];
  walk(body, (node) => {
    const grid = rec(node.gridRenderer);
    if (!grid) return false;
    items.push(...arr(grid.items));
    return true;
  });
  return items;
}

function mapReleaseItem(raw, isSingle) {
  const item = rec(rec(raw)?.musicTwoRowItemRenderer) || rec(raw);
  if (!item) return null;
  const title = text(item.title);
  if (!title) return null;
  const titleRun = runs(item.title)[0];
  const endpoint = browseEndpoint(titleRun) || browseEndpoint(item);
  if (pageType(endpoint) !== 'MUSIC_PAGE_TYPE_ALBUM' || typeof endpoint?.browseId !== 'string') return null;
  return makeCollection(endpoint.browseId, {
    kind: 'album',
    title,
    subtitle: isSingle ? 'Single' : 'Album',
    artworkURL: coverURL(item.thumbnailRenderer) || coverURL(item.thumbnail),
    year: yearFromRuns(runs(item.subtitle)),
  });
}

function queueItems(response) {
  const contents = rec(response?.contents);
  const singleColumn = rec(contents?.singleColumnMusicWatchNextResultsRenderer);
  const watchNext = rec(rec(rec(singleColumn?.tabbedRenderer)?.watchNextTabbedResultsRenderer));
  for (const tab of arr(watchNext?.tabs).map(rec).filter(Boolean)) {
    const queue = rec(rec(rec(tab.tabRenderer)?.content)?.musicQueueRenderer);
    const panel = arr(rec(rec(queue?.content)?.playlistPanelRenderer)?.contents);
    if (panel.length > 0) return panel;
  }
  const direct = arr(rec(rec(singleColumn?.playlistPanelRenderer))?.contents);
  if (direct.length > 0) return direct;
  const twoColumn = rec(contents?.twoColumnWatchNextResults);
  return arr(rec(rec(twoColumn?.playlist)?.playlist)?.contents);
}

function mapQueueTrack(raw) {
  const renderer = rec(rec(raw)?.playlistPanelVideoRenderer) || rec(raw);
  if (!renderer) return null;
  const videoID = renderer.videoId;
  const title = text(renderer.title);
  if (typeof videoID !== 'string' || !title) return null;
  const byline = rec(renderer.longBylineText) || rec(renderer.shortBylineText) || rec(renderer.bylineText);
  const bylineRuns = runs(byline);
  let artists = runsToArtists(bylineRuns).map((item) => item.name);
  if (artists.length === 0) {
    const plain = text(byline);
    artists = plain ? [plain.split('•')[0].trim() || plain] : ['Unknown artist'];
  }
  const durationText = text(renderer.lengthText) || text(renderer.duration) || '';
  return makeTrack(videoID, {
    title,
    artist: artists.join(', '),
    album: albumFromRuns(bylineRuns) || '',
    duration: durationFromText(durationText) || 0,
    artworkURL: coverURL(renderer.thumbnail),
    year: yearFromRuns(bylineRuns),
    plays: playsFromRuns(bylineRuns),
    explicit: hasExplicitBadge(renderer),
    verified: true,
  });
}

// ---- Catalog instance -------------------------------------------------------

function createYouTubeCatalog({ fetchImpl = globalThis.fetch, timeoutMs = 12000 } = {}) {
  let visitor = null;
  let visitorFetchedAt = 0;
  let visitorFailedAt = 0;

  async function fetchWithTimeout(url, options = {}, ms = timeoutMs) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), ms);
    try {
      return await fetchImpl(url, { ...options, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  async function fetchVisitor() {
    async function get(url, ms) {
      try {
        const response = await fetchWithTimeout(url, { headers: { 'User-Agent': SAFARI_UA } }, ms);
        if (!response.ok) return '';
        return await response.text();
      } catch {
        return '';
      }
    }
    const [script, home] = await Promise.all([
      get('https://www.youtube.com/sw.js_data', 3000),
      get('https://www.youtube.com/', 4000),
    ]);
    const source = script || home;
    const match = source.match(/Cg[s-v][A-Za-z0-9_-]{20,}/) || source.match(/"VISITOR_DATA":"([^"]+)"/);
    return match ? (match[1] || match[0]) : '';
  }

  async function visitorData() {
    if (visitor && Date.now() - visitorFetchedAt < 5.5 * 3600 * 1000) return visitor;
    if (visitorFailedAt && Date.now() - visitorFailedAt < 300 * 1000) return visitor || '';
    const value = await fetchVisitor();
    if (value) {
      visitor = value;
      visitorFetchedAt = Date.now();
      visitorFailedAt = 0;
      return value;
    }
    visitorFailedAt = Date.now();
    return visitor || '';
  }

  function resetVisitor() {
    visitor = null;
    visitorFetchedAt = 0;
    visitorFailedAt = 0;
  }

  async function request(endpoint, body, profile = WEB_REMIX) {
    const url = `${profile.origin}/youtubei/v1/${endpoint}?prettyPrint=false`;

    async function send() {
      const token = await visitorData();
      const client = {
        clientName: profile.name,
        clientVersion: profile.version,
        hl: 'en',
        gl: 'US',
      };
      if (token) client.visitorData = token;
      const payload = {
        ...body,
        context: { client, user: { lockedSafetyMode: false } },
      };
      const headers = {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        'X-YouTube-Client-Name': profile.clientID,
        'X-YouTube-Client-Version': profile.version,
        'X-Origin': profile.origin,
        'User-Agent': profile.userAgent,
      };
      if (token) headers['X-Goog-Visitor-Id'] = token;
      let response;
      try {
        response = await fetchWithTimeout(url, { method: 'POST', headers, body: JSON.stringify(payload) });
      } catch (error) {
        if (error?.name === 'AbortError') throw new ProviderError('YouTube Music did not answer in time.', 'requestFailed');
        throw new ProviderError('YouTube Music is unreachable.', 'requestFailed');
      }
      const textBody = await response.text();
      let parsed = null;
      try {
        parsed = textBody ? JSON.parse(textBody) : null;
      } catch {
        parsed = null;
      }
      return { status: response.status, parsed };
    }

    let { status, parsed } = await send();
    if (status === 401 || status === 403) {
      resetVisitor();
      ({ status, parsed } = await send());
    }
    if (status < 200 || status >= 300) {
      throw new ProviderError(`YouTube Music returned HTTP ${status}.`, 'unavailable');
    }
    if (!isObj(parsed)) throw new ProviderError('The catalog returned an unreadable response.', 'badResponse');
    return parsed;
  }

  async function rawSearch(query, filter) {
    const body = { query };
    if (filter) body.params = SEARCH_FILTERS[filter];
    const response = await request('search', body);
    return parseSearchEntries(response);
  }

  async function search(rawQuery) {
    const query = String(rawQuery ?? '').trim();
    if (!query) return { tracks: [], collections: [] };
    const settled = await Promise.allSettled([
      rawSearch(query, null),
      rawSearch(query, 'track'),
      rawSearch(query, 'video'),
    ]);
    const mixed = settled[0].status === 'fulfilled' ? settled[0].value : [];
    const tracks = settled[1].status === 'fulfilled' ? settled[1].value : [];
    const videos = settled[2].status === 'fulfilled' ? settled[2].value : [];
    const firstError = settled.find((result) => result.status === 'rejected')?.reason;
    if (mixed.length === 0 && tracks.length === 0 && videos.length === 0 && firstError) throw firstError;
    return mergeSearch(query, mixed, tracks, videos);
  }

  async function home(limit = 12) {
    const response = await request('browse', { browseId: 'FEmusic_home' });
    const highlights = { tracks: [], albums: [], artists: [] };
    const seenTracks = new Set();
    const seenCollections = new Set();
    walk(response, (node) => {
      const carousel = rec(node.musicCarouselShelfRenderer);
      if (!carousel) return false;
      for (const raw of arr(carousel.contents)) {
        const track = mapTrack(raw, []);
        if (track) {
          if (seenTracks.has(track.trackId)) continue;
          seenTracks.add(track.trackId);
          highlights.tracks.push(track);
          continue;
        }
        const collection = mapHomeCollection(raw);
        if (!collection || seenCollections.has(collection.id)) continue;
        seenCollections.add(collection.id);
        if (collection.kind === 'artist') highlights.artists.push(collection);
        else if (collection.kind === 'album') highlights.albums.push(collection);
      }
      return true;
    });
    return {
      tracks: highlights.tracks.slice(0, limit * 2),
      artists: highlights.artists.slice(0, limit),
      albums: highlights.albums.slice(0, limit),
    };
  }

  async function resolveBrowseID(browseId) {
    if (!String(browseId).startsWith('OLAK5uy_')) return browseId;
    const body = await request('browse', { browseId: `VL${browseId}` });
    const raw = JSON.stringify(body);
    const match = raw.match(/MPREb_[\w-]+/);
    if (!match) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    return match[0];
  }

  async function details(browseId, kind = 'album', collection = null) {
    if (kind === 'artist') return artist(browseId, collection || { kind: 'artist', browseId, title: '', subtitle: '' });
    const resolved = await resolveBrowseID(browseId);
    const response = await request('browse', { browseId: resolved });
    const header = findFirst(response, 'musicResponsiveHeaderRenderer');
    const headerTitle = text(rec(header?.title));
    const headerArtists = runsToArtists(runs(rec(header?.straplineTextOne))).map((item) => item.name);
    const headerArtist = headerArtists.join(', ');
    const year = yearFromRuns(runs(rec(header?.subtitle)));
    const cover = coverURL(rec(header?.thumbnail)) || collection?.artworkURL || null;
    const count = trackCountFromText(text(rec(header?.secondSubtitle)) || '');
    const description = text(rec(header?.description));
    const album = kind === 'album' ? (headerTitle || collection?.title || '') : '';

    let tracks = parseCollectionTracks(response, {
      fallbackArtist: collection?.kind === 'artist' ? collection.title : headerArtist,
      fallbackAlbum: album || null,
      artwork: cover,
    });

    let token = continuationToken(response);
    let pages = 0;
    while (token && pages < 3) {
      let page;
      try {
        page = await request('browse', { continuation: token });
      } catch {
        break;
      }
      tracks.push(...parseCollectionTracks(page, {
        fallbackArtist: collection?.kind === 'artist' ? collection.title : headerArtist,
        fallbackAlbum: album || null,
        artwork: cover,
      }));
      token = continuationToken(page);
      pages += 1;
    }

    const seen = new Set();
    tracks = tracks.filter((track) => {
      if (seen.has(track.trackId)) return false;
      seen.add(track.trackId);
      return true;
    });
    if (tracks.length === 0 && collection?.kind !== 'artist' && kind !== 'artist') {
      throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    }

    const enriched = makeCollection(collection?.browseId || browseId, {
      kind,
      title: headerTitle || collection?.title || 'Untitled',
      subtitle: headerArtist || collection?.subtitle || '',
      artworkURL: cover,
      trackCount: count ?? tracks.length,
      year: year ?? collection?.year ?? null,
      verified: collection?.verified ?? null,
    });
    enriched.tracks = tracks;
    return {
      collection: enriched,
      tracks,
      year,
      coverURL: cover,
      artist: headerArtist || null,
      description,
      trackCount: count ?? tracks.length,
    };
  }

  function artistHeader(body) {
    return findFirst(body, 'musicImmersiveHeaderRenderer')
      || findFirst(body, 'musicVisualHeaderRenderer')
      || findFirst(body, 'musicHeaderRenderer')
      || findFirst(body, 'musicResponsiveHeaderRenderer');
  }

  async function channelUploads(channelID, artistName) {
    const uploadsID = `VLUU${channelID.slice(2)}`;
    const body = await request('browse', { browseId: uploadsID }, WEB);
    const tracks = [];
    walk(body, (node) => {
      const lockup = rec(node.lockupViewModel);
      if (!lockup) return false;
      const videoID = lockup.contentId;
      const metadata = rec(rec(lockup.metadata)?.lockupMetadataViewModel);
      const title = text(rec(metadata?.title)?.content);
      if (lockup.contentType !== 'LOCKUP_CONTENT_TYPE_VIDEO' || typeof videoID !== 'string' || !title) return false;
      let durationValue = 0;
      walk(lockup.contentImage ?? {}, (record) => {
        const badge = rec(record.thumbnailBadgeViewModel);
        const value = typeof badge?.text === 'string' ? durationFromText(badge.text) : null;
        if (value !== null) {
          durationValue = value;
          return true;
        }
        return false;
      });
      tracks.push(makeTrack(videoID, {
        title,
        artist: artistName,
        album: '',
        duration: durationValue,
        artworkURL: `https://i.ytimg.com/vi/${videoID}/hqdefault.jpg`,
        verified: true,
      }));
      return true;
    });
    return tracks;
  }

  async function artist(browseId, collection = null) {
    const response = await request('browse', { browseId });
    const header = artistHeader(response);
    const name = text(rec(header?.title));
    if (!name) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    const monthlyListeners = monthlyListenersText(header);
    const bio = text(rec(header?.description));
    const cover = coverURL(rec(header?.thumbnail)) || collection?.artworkURL || null;

    let tracks = [];
    const topSongs = artistTopSongsBrowse(response);
    if (topSongs) {
      try {
        const body = { browseId: topSongs.browseId };
        if (topSongs.params) body.params = topSongs.params;
        const answer = await request('browse', body);
        tracks = parseCollectionTracks(answer, { fallbackArtist: name });
      } catch {
        tracks = [];
      }
    }
    if (tracks.length === 0) tracks = parseCollectionTracks(response, { fallbackArtist: name });
    if (tracks.length === 0) {
      const subscribe = findFirst(response, 'subscribeButtonRenderer');
      let channelID = typeof subscribe?.channelId === 'string' && /^UC[\w-]{22}$/.test(subscribe.channelId)
        ? subscribe.channelId
        : null;
      if (!channelID && /^UC[\w-]{22}$/.test(browseId)) channelID = browseId;
      if (channelID) {
        try {
          tracks = await channelUploads(channelID, name);
        } catch {
          tracks = [];
        }
      }
    }

    const albums = [];
    const singles = [];
    for (const entry of releaseCarousels(response)) {
      for (const raw of arr(entry.carousel.contents)) {
        const item = mapReleaseItem(raw, entry.kind === 'singles');
        if (item) (entry.kind === 'albums' ? albums : singles).push(item);
      }
    }
    for (const browse of discographyBrowses(response)) {
      try {
        const body = { browseId: browse.browseId };
        if (browse.params) body.params = browse.params;
        const answer = await request('browse', body);
        for (const raw of discographyItems(answer)) {
          const item = mapReleaseItem(raw, browse.kind === 'singles');
          if (item) (browse.kind === 'albums' ? albums : singles).push(item);
        }
      } catch {
        // Keep the carousel releases.
      }
    }
    const dedupe = (list) => {
      const seen = new Set();
      return list.filter((item) => {
        if (seen.has(item.browseId)) return false;
        seen.add(item.browseId);
        return true;
      });
    };

    const page = makeCollection(browseId, {
      kind: 'artist',
      title: name,
      subtitle: monthlyListeners || collection?.subtitle || 'Artist',
      artworkURL: cover,
      trackCount: tracks.length,
      verified: hasVerifiedBadge(header || {}),
    });
    page.tracks = tracks;
    return {
      collection: page,
      tracks,
      albums: dedupe(albums),
      singles: dedupe(singles),
      bio,
      monthlyListeners,
    };
  }

  async function track(id) {
    const videoID = String(id ?? '').startsWith('yt:') ? String(id).slice(3) : String(id ?? '');
    if (!videoID) throw new ProviderError('The track could not be found.', 'notFound');
    try {
      const body = await request('next', { videoId: videoID });
      const items = queueItems(body);
      const chosen = items.find((item) => rec(rec(item)?.playlistPanelVideoRenderer)?.selected === true)
        || items.find((item) => rec(rec(item)?.playlistPanelVideoRenderer)?.videoId === videoID)
        || items[0];
      const mapped = chosen ? mapQueueTrack(chosen) : null;
      if (mapped) return mapped;
    } catch {
      // Fall back to search.
    }
    try {
      const results = await search(videoID);
      const match = results.tracks.find((item) => item.providerTrackID === `yt:${videoID}`);
      if (match) return match;
    } catch {
      // Fall through.
    }
    throw new ProviderError('The track could not be found.', 'notFound');
  }

  async function radio(id, limit = 25) {
    const videoID = String(id ?? '').startsWith('yt:') ? String(id).slice(3) : String(id ?? '');
    if (!videoID) return [];
    let items = queueItems(await request('next', { videoId: videoID, playlistId: `RDAMVM${videoID}` }));
    if (items.length === 0) items = queueItems(await request('next', { videoId: videoID }));
    const tracks = [];
    for (const raw of items) {
      const mapped = mapQueueTrack(raw);
      if (mapped) tracks.push(mapped);
      if (tracks.length >= limit) break;
    }
    return tracks;
  }

  return { search, home, details, artist, track, radio, resetVisitor };
}

module.exports = {
  WEB_REMIX,
  WEB,
  SEARCH_FILTERS,
  parseSearchEntries,
  mergeSearch,
  mapTrack,
  mapCard,
  mapRowCollection,
  mapHomeCollection,
  mapQueueTrack,
  mapReleaseItem,
  parseCollectionTracks,
  coverURL,
  durationFromText,
  trackCountFromText,
  isOfficialVideoType,
  hasVerifiedBadge,
  hasExplicitBadge,
  resizedArtwork,
  createYouTubeCatalog,
};
