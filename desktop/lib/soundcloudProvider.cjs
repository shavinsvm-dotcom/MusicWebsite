'use strict';

// SoundCloud public web-player API ported from ios/MOTIF/SoundCloudProvider.swift:
// client-id discovery with refresh, search, resolve, playlists, artists, tracks,
// radio and stream transcodings.

const {
  abbreviatedCount,
  parseArtistAndTitle,
} = require('./searchText.cjs');
const { ProviderError } = require('./youtubeProvider.cjs');

const SAFARI_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';

function number(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value);
  if (typeof value === 'string' && /^-?\d+$/.test(value.trim())) return Number(value);
  return null;
}

function trimString(value) {
  if (value === null || value === undefined) return '';
  return String(value).trim();
}

function nilIfEmpty(value) {
  const trimmed = trimString(value);
  return trimmed || null;
}

function expireAt(url) {
  try {
    const value = new URL(url).searchParams.get('expire');
    const seconds = Number(value);
    if (Number.isFinite(seconds) && seconds > 0) return new Date(seconds * 1000).toISOString();
  } catch {
    // Ignore.
  }
  return null;
}

function catalogArtwork(value) {
  if (!value) return null;
  const text = String(value);
  if (!text) return null;
  return text.replace(/-(large|t\d+x\d+|crop|original|mini|tiny|small|badge|footer)(?=\.[a-z]+$)/i, '-t500x500');
}

function yearFrom(raw) {
  for (const key of ['release_date', 'display_date', 'created_at']) {
    const value = raw?.[key];
    if (typeof value === 'string') {
      const year = Number(value.split('-')[0]);
      if (Number.isInteger(year) && year >= 1900) return year;
    }
  }
  return null;
}

function isPlayableSearchResult(raw) {
  if (!raw || raw.kind !== 'track') return false;
  if (raw.streamable === false) return false;
  const policy = String(raw.policy || '').toUpperCase();
  if (policy === 'BLOCK' || policy === 'SNIP') return false;
  if (String(raw.monetization_model || '').toUpperCase() === 'SUB_HIGH_TIER') return false;
  const duration = number(raw.full_duration) ?? number(raw.duration) ?? 0;
  return duration > 0;
}

function catalogTrack(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const id = number(raw.id);
  const title = trimString(raw.title);
  if (id === null || !title) return null;

  const user = raw.user && typeof raw.user === 'object' ? raw.user : {};
  const publisher = raw.publisher_metadata && typeof raw.publisher_metadata === 'object' ? raw.publisher_metadata : {};
  const uploader = trimString(user.username);
  const publisherArtist = trimString(publisher.artist);
  const parsed = parseArtistAndTitle(title);
  const artist = publisherArtist
    || uploader
    || parsed.artist
    || 'SoundCloud';
  const album = trimString(publisher.album_title);
  const artwork = catalogArtwork(raw.artwork_url) || catalogArtwork(user.avatar_url) || null;
  const durationMs = number(raw.full_duration) ?? number(raw.duration) ?? 0;
  const pageURL = typeof raw.permalink_url === 'string' && raw.permalink_url
    ? raw.permalink_url
    : `https://soundcloud.com/${user.permalink || ''}/${raw.permalink || id}`;

  return {
    trackId: `sc:${id}`,
    id: `sc:${id}`,
    source: 'soundcloud',
    providerTrackID: `sc:${id}`,
    title,
    artist,
    album,
    duration: Math.max(0, durationMs / 1000),
    artworkURL: artwork,
    pageURL,
    year: yearFrom(raw),
    plays: number(raw.playback_count),
    explicit: publisher.explicit === true,
    verified: user.verified === true,
    unavailable: false,
    playable: true,
  };
}

function playlistCollection(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const id = number(raw.id);
  const title = trimString(raw.title);
  if (id === null || !title) return null;
  const user = raw.user && typeof raw.user === 'object' ? raw.user : {};
  const isAlbum = raw.is_album === true;
  return {
    id: `sc_${isAlbum ? 'album' : 'playlist'}:${id}`,
    browseId: `sc_${isAlbum ? 'album' : 'playlist'}:${id}`,
    kind: isAlbum ? 'album' : 'playlist',
    source: 'soundcloud',
    title,
    subtitle: trimString(user.username) || (isAlbum ? 'Album' : 'SoundCloud playlist'),
    artworkURL: catalogArtwork(raw.artwork_url) || null,
    trackCount: number(raw.track_count),
    year: yearFrom(raw),
    verified: user.verified === true,
    tracks: [],
  };
}

function artistCollection(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const id = number(raw.id);
  const name = trimString(raw.username);
  if (id === null || !name) return null;
  const followers = number(raw.followers_count);
  return {
    id: `sc_user:${id}`,
    browseId: `sc_user:${id}`,
    kind: 'artist',
    source: 'soundcloud',
    title: name,
    subtitle: followers !== null ? `${abbreviatedCount(followers)} followers` : 'SoundCloud artist',
    artworkURL: catalogArtwork(raw.avatar_url) || null,
    trackCount: null,
    year: null,
    verified: raw.verified === true,
    tracks: [],
  };
}

function soundCloudId(browseId) {
  const match = String(browseId ?? '').match(/(\d+)$/);
  return match ? Number(match[1]) : null;
}

function streamRank(codec, protocolName) {
  if (protocolName === 'progressive' && codec === 'mp3') return 0;
  if (protocolName === 'progressive') return 1;
  if (protocolName === 'hls' && codec === 'mp3') return 2;
  if (protocolName === 'hls' && codec === 'aac') return 3;
  return 4;
}

function createSoundCloudProvider({ fetchImpl = globalThis.fetch, timeoutMs = 25000 } = {}) {
  let clientID = null;

  async function fetchWithTimeout(url, options = {}, ms = timeoutMs) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), ms);
    try {
      return await fetchImpl(url, { ...options, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  async function getString(url) {
    let response;
    try {
      response = await fetchWithTimeout(url, {
        headers: { 'User-Agent': SAFARI_UA, 'Accept-Language': 'en-US,en;q=0.9' },
      });
    } catch {
      throw new ProviderError('SoundCloud could not be reached. Check your connection.', 'requestFailed');
    }
    if (!response.ok) {
      throw new ProviderError(`SoundCloud returned HTTP ${response.status}.`, 'unavailable');
    }
    return await response.text();
  }

  function firstMatch(pattern, text) {
    const match = pattern.exec(text);
    return match && match[1] ? match[1] : null;
  }

  async function clientIDValue() {
    if (clientID) return clientID;
    const html = await getString('https://soundcloud.com/');
    const embedded = firstMatch(/"apiClient"\s*,\s*"data"\s*:\s*\{\s*"id"\s*:\s*"([A-Za-z0-9]{20,})"/, html);
    if (embedded) {
      clientID = embedded;
      return embedded;
    }
    const scripts = [...html.matchAll(/https:\/\/a-v2\.sndcdn\.com\/assets\/[^"']+\.js/g)].slice(0, 6).map((match) => match[0]);
    for (const script of scripts) {
      try {
        const javascript = await getString(script);
        const id = firstMatch(/client_id\s*[:=]\s*["']([A-Za-z0-9]{20,})["']/, javascript);
        if (id) {
          clientID = id;
          return id;
        }
      } catch {
        // Try the next bundle.
      }
    }
    const inline = firstMatch(/client_id\s*[:=]\s*["']([A-Za-z0-9]{20,})["']/, html);
    if (inline) {
      clientID = inline;
      return inline;
    }
    throw new ProviderError('SoundCloud did not expose a client ID. Try again later.', 'unavailable');
  }

  async function withClientID(urlString, extraQuery = []) {
    const url = new URL(urlString);
    const id = await clientIDValue();
    const params = new URLSearchParams();
    for (const [name, value] of url.searchParams.entries()) {
      if (name === 'client_id') continue;
      params.append(name, value);
    }
    for (const [name, value] of extraQuery) {
      if (name === 'client_id') continue;
      params.delete(name);
      params.append(name, value);
    }
    params.set('client_id', id);
    url.search = params.toString();
    return url.toString();
  }

  async function requestJSONAbsolute(absoluteUrl) {
    let url = absoluteUrl;
    let refreshed = false;
    while (true) {
      let response;
      try {
        response = await fetchWithTimeout(url, {
          headers: { 'User-Agent': SAFARI_UA, Accept: 'application/json, text/plain, */*', 'Accept-Language': 'en-US,en;q=0.9' },
        });
      } catch {
        throw new ProviderError('SoundCloud could not be reached. Check your connection.', 'requestFailed');
      }
      if ((response.status === 401 || response.status === 403) && !refreshed) {
        try {
          const host = new URL(url).hostname;
          if (host === 'api-v2.soundcloud.com') {
            refreshed = true;
            clientID = null;
            url = await withClientID(url);
            continue;
          }
        } catch {
          // Fall through to the HTTP error.
        }
      }
      if (!response.ok) {
        throw new ProviderError(`SoundCloud returned HTTP ${response.status}.`, 'unavailable');
      }
      let parsed;
      try {
        parsed = await response.json();
      } catch {
        throw new ProviderError('SoundCloud returned an unreadable response.', 'badResponse');
      }
      return parsed;
    }
  }

  async function requestJSONArray(absoluteUrl) {
    const parsed = await requestJSONAbsolute(absoluteUrl);
    if (!Array.isArray(parsed)) throw new ProviderError('SoundCloud returned an unreadable response.', 'badResponse');
    return parsed;
  }

  async function catalogURL(pathname, query = {}) {
    const url = new URL(`https://api-v2.soundcloud.com${pathname}`);
    const extra = [];
    for (const [name, value] of Object.entries(query)) {
      if (value === undefined || value === null || value === '') continue;
      extra.push([name, String(value)]);
    }
    return withClientID(url.toString(), extra);
  }

  async function requestJSON(pathname, query = {}) {
    return requestJSONAbsolute(await catalogURL(pathname, query));
  }

  // ---- Search ---------------------------------------------------------------

  async function searchHits(query, limit = 20) {
    const body = await requestJSON('/search/tracks', { q: query, limit, linked_partitioning: 1 });
    const collection = Array.isArray(body?.collection) ? body.collection : [];
    return collection
      .filter(isPlayableSearchResult)
      .map((raw) => {
        const track = catalogTrack(raw);
        if (!track) return null;
        const user = raw.user && typeof raw.user === 'object' ? raw.user : {};
        const publisher = raw.publisher_metadata && typeof raw.publisher_metadata === 'object' ? raw.publisher_metadata : {};
        return {
          track,
          uploader: trimString(user.username) || track.artist,
          publisherArtist: nilIfEmpty(publisher.artist),
          plays: number(raw.playback_count) ?? 0,
        };
      })
      .filter(Boolean);
  }

  async function searchArtists(query) {
    const body = await requestJSON('/search/users', { q: query, limit: 10 });
    const collection = Array.isArray(body?.collection) ? body.collection : [];
    return collection.map(artistCollection).filter(Boolean);
  }

  async function searchPlaylists(query) {
    const body = await requestJSON('/search/playlists', { q: query, limit: 10 });
    const collection = Array.isArray(body?.collection) ? body.collection : [];
    return collection.map(playlistCollection).filter(Boolean);
  }

  // ---- Tracks and pages -----------------------------------------------------

  async function track(id) {
    const body = await requestJSON(`/tracks/${id}`);
    const mapped = catalogTrack(body);
    if (!mapped) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    return mapped;
  }

  async function tracks(ids) {
    if (!ids || ids.length === 0) return [];
    const unique = [...new Set(ids)];
    const result = [];
    for (let start = 0; start < unique.length; start += 50) {
      const batch = unique.slice(start, start + 50);
      const url = await catalogURL('/tracks', { ids: batch.join(',') });
      const body = await requestJSONArray(url).catch(() => []);
      for (const raw of body) {
        const mapped = catalogTrack(raw);
        if (mapped) result.push(mapped);
      }
    }
    return result;
  }

  async function hydrateCatalogTracks(rawTracks) {
    const result = [];
    const missing = [];
    for (const item of rawTracks || []) {
      if (!item || typeof item !== 'object') continue;
      if (item.title != null) {
        const mapped = catalogTrack(item);
        if (mapped) result.push(mapped);
      } else {
        const id = number(item.id);
        if (id !== null) missing.push(id);
      }
    }
    if (missing.length > 0) {
      try {
        result.push(...await tracks(missing));
      } catch {
        // Keep what was hydrated.
      }
    }
    const seen = new Set();
    return result.filter((item) => {
      if (seen.has(item.trackId)) return false;
      seen.add(item.trackId);
      return true;
    });
  }

  async function details(collection) {
    if (collection.kind === 'artist') return artist(collection);
    const id = soundCloudId(collection.browseId);
    if (id === null) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    const body = await requestJSON(`/playlists/${id}`, { representation: 'full' });
    const rawTracks = Array.isArray(body?.tracks) ? body.tracks : [];
    let trackList = await hydrateCatalogTracks(rawTracks);
    const title = trimString(body?.title) || collection.title;
    if (collection.kind === 'album' && title) {
      trackList = trackList.map((item) => (item.album ? item : { ...item, album: title }));
    }
    if (trackList.length === 0) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    const owner = trimString(body?.user?.username);
    const isAlbum = collection.kind === 'album' || body?.is_album === true;
    const enriched = {
      id: `sc_${isAlbum ? 'album' : 'playlist'}:${id}`,
      browseId: `sc_${isAlbum ? 'album' : 'playlist'}:${id}`,
      kind: isAlbum ? 'album' : 'playlist',
      source: 'soundcloud',
      title,
      subtitle: owner || collection.subtitle,
      artworkURL: catalogArtwork(body?.artwork_url) || collection.artworkURL || null,
      trackCount: number(body?.track_count) ?? trackList.length,
      year: yearFrom(body) ?? collection.year ?? null,
      verified: body?.user?.verified === true,
      tracks: trackList,
    };
    return { collection: enriched, tracks: trackList };
  }

  async function artist(collection) {
    const id = soundCloudId(collection.browseId);
    if (id === null) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    const [profileResult, topResult, albumsResult] = await Promise.allSettled([
      requestJSON(`/users/${id}`),
      requestJSON(`/users/${id}/toptracks`, { limit: 50 }),
      requestJSON(`/users/${id}/albums`, { limit: 30 }),
    ]);
    if (profileResult.status !== 'fulfilled') {
      throw profileResult.reason || new ProviderError('That catalog page could not be loaded.', 'notFound');
    }
    const profile = profileResult.value || {};
    const name = trimString(profile.username) || collection.title;
    const followers = number(profile.followers_count);
    const cover = catalogArtwork(profile.avatar_url) || collection.artworkURL || null;
    const topCollection = topResult.status === 'fulfilled' ? topResult.value?.collection : [];
    const trackList = (Array.isArray(topCollection) ? topCollection : [])
      .filter(isPlayableSearchResult)
      .map(catalogTrack)
      .filter(Boolean);
    const albumCollection = albumsResult.status === 'fulfilled' ? albumsResult.value?.collection : [];
    const albums = (Array.isArray(albumCollection) ? albumCollection : [])
      .map(playlistCollection)
      .filter(Boolean)
      .map((value) => ({ ...value, kind: 'album' }));
    const page = {
      id: `sc_user:${id}`,
      browseId: `sc_user:${id}`,
      kind: 'artist',
      source: 'soundcloud',
      title: name,
      subtitle: followers !== null ? `${abbreviatedCount(followers)} followers` : 'SoundCloud artist',
      artworkURL: cover,
      trackCount: trackList.length,
      year: null,
      verified: profile.verified === true,
      tracks: trackList,
    };
    return {
      collection: page,
      tracks: trackList,
      albums,
      singles: [],
      bio: nilIfEmpty(profile.description),
      monthlyListeners: followers !== null ? `${abbreviatedCount(followers)} followers` : null,
    };
  }

  async function radio(id, limit = 25) {
    const body = await requestJSON(`/tracks/${id}/related`, { limit });
    const collection = Array.isArray(body?.collection) ? body.collection : [];
    return collection.filter(isPlayableSearchResult).map(catalogTrack).filter(Boolean);
  }

  // ---- Streams --------------------------------------------------------------

  async function streamForTrack(trackInput) {
    const providerID = String(trackInput?.providerTrackID || trackInput?.trackId || '');
    const id = soundCloudId(providerID);
    if (!providerID.startsWith('sc:') || id === null) {
      throw new ProviderError('The track could not be found.', 'notFound');
    }
    const payload = await requestJSON(`/tracks/${id}`);
    return streamFromPayload(payload, `sc:${id}`);
  }

  async function streamFromPayload(payload, providerTrackID) {
    const policy = String(payload?.policy || 'ALLOW').toUpperCase();
    if (policy === 'BLOCK') throw new ProviderError('This SoundCloud track is blocked.', 'unavailable');
    if (policy === 'SNIP') throw new ProviderError('SoundCloud only offers a preview of this track.', 'unavailable');
    if (payload?.streamable === false) throw new ProviderError('This SoundCloud track is not streamable.', 'unavailable');
    if (String(payload?.monetization_model || '').toUpperCase() === 'SUB_HIGH_TIER') {
      throw new ProviderError('This SoundCloud track needs a SoundCloud Go+ subscription.', 'unavailable');
    }

    const duration = number(payload?.duration);
    const fullDuration = number(payload?.full_duration);
    if (duration !== null && fullDuration !== null && duration > 0 && fullDuration > duration + 5000) {
      throw new ProviderError('SoundCloud only offers a preview of this track.', 'unavailable');
    }

    const nested = payload?.media && Array.isArray(payload.media.transcodings) ? payload.media.transcodings : null;
    const transcodings = nested || (Array.isArray(payload?.transcodings) ? payload.transcodings : []);
    if (transcodings.length === 0) {
      throw new ProviderError('This SoundCloud track has no playable stream.', 'unavailable');
    }
    if (transcodings.every((item) => item?.snipped === true)) {
      throw new ProviderError('SoundCloud only offers a preview of this track.', 'unavailable');
    }

    const trackAuthorization = typeof payload?.track_authorization === 'string' ? payload.track_authorization : '';
    const candidates = [];
    for (const item of transcodings) {
      if (!item || item.snipped === true) continue;
      const urlString = item.url;
      const format = item.format;
      if (typeof urlString !== 'string' || !format || typeof format !== 'object') continue;
      const protocolName = String(format.protocol || '');
      const mime = String(format.mime_type || '').toLowerCase();
      // The mpegurl HLS preset is advertised but commonly returns 404.
      if (protocolName === 'hls' && mime.includes('mpegurl')) continue;
      let codec;
      if (mime.includes('opus')) codec = 'opus';
      else if (mime.includes('mp4') || mime.includes('aac')) codec = 'aac';
      else codec = 'mp3';
      candidates.push({ url: urlString, codec, protocolName });
    }

    const ranked = candidates
      .filter((candidate) => candidate.codec !== 'opus')
      .sort((a, b) => streamRank(a.codec, a.protocolName) - streamRank(b.codec, b.protocolName));
    if (ranked.length === 0) {
      throw new ProviderError('This SoundCloud track has no compatible AAC or MP3 stream.', 'unavailable');
    }

    let lastError = null;
    for (const chosen of ranked) {
      try {
        const extra = [];
        if (trackAuthorization) extra.push(['track_authorization', trackAuthorization]);
        const requestUrl = await withClientID(chosen.url, extra);
        const streamPayload = await requestJSONAbsolute(requestUrl);
        const streamString = typeof streamPayload?.url === 'string' ? streamPayload.url : '';
        if (!streamString) throw new ProviderError('SoundCloud returned an unreadable response.', 'badResponse');
        new URL(streamString);
        const isHLS = chosen.protocolName === 'hls';
        const mimeType = isHLS
          ? (chosen.codec === 'aac' ? 'audio/mp4' : 'audio/mpeg')
          : (chosen.codec === 'mp3' ? 'audio/mpeg' : 'audio/mp4');
        return {
          url: streamString,
          source: 'soundcloud',
          providerTrackID,
          codec: chosen.codec,
          mimeType,
          isHLS,
          expiresAt: expireAt(streamString),
          hlsPlaylistUrl: isHLS ? streamString : null,
        };
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError || new ProviderError('This SoundCloud track has no playable stream.', 'unavailable');
  }

  return {
    searchHits,
    searchArtists,
    searchPlaylists,
    details,
    artist,
    track,
    tracks,
    radio,
    streamForTrack,
    get clientID() {
      return clientID;
    },
  };
}

module.exports = {
  SAFARI_UA,
  isPlayableSearchResult,
  catalogTrack,
  playlistCollection,
  artistCollection,
  catalogArtwork,
  soundCloudId,
  streamRank,
  createSoundCloudProvider,
};
