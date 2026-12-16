'use strict';

// Catalog layer ported from ios/MOTIF/CatalogClient.swift: YouTube Music is
// the primary catalog, SoundCloud adds its own songs, artists and playlists,
// and search results are merged with the Liner ranking rules (SearchMerge).

const { createYouTubeCatalog } = require('./youtubeCatalog.cjs');
const { createSoundCloudProvider } = require('./soundcloudProvider.cjs');
const { merge } = require('./searchMerge.cjs');
const { isVerifiedArtist, parseMonthlyListenersCount } = require('./searchText.cjs');
const { ProviderError } = require('./youtubeProvider.cjs');

const FEATURED_SEEDS = ['Daft Punk', 'Frank Ocean', 'Tame Impala', 'SZA'];

function timed(promise, ms) {
  return new Promise((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      resolve(null);
    }, ms);
    Promise.resolve(promise).then(
      (value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve(value);
      },
      () => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve(null);
      },
    );
  });
}

function isVerifiedSoundCloudArtist(collection) {
  if (!collection) return false;
  if (collection.verified === true) return true;
  return isVerifiedArtist(collection.subtitle);
}

function dedupeTracks(tracks) {
  const seen = new Set();
  return tracks.filter((track) => {
    if (!track) return false;
    const key = track.trackId || track.providerTrackID || track.id;
    if (!key || seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

function dedupeCollections(collections) {
  const seen = new Set();
  const out = [];
  for (const collection of collections) {
    if (!collection) continue;
    const key = collection.id || `${collection.kind}:${collection.browseId}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(collection);
  }
  return out;
}

function sourceOf(id) {
  const value = String(id ?? '');
  if (value.startsWith('sc_') || value.startsWith('sc:')) return 'soundcloud';
  return 'youtube';
}

function createCatalog({ fetchImpl = globalThis.fetch, youtubeCatalog = null, soundcloud = null } = {}) {
  const yt = youtubeCatalog || createYouTubeCatalog({ fetchImpl });
  const sc = soundcloud || createSoundCloudProvider({ fetchImpl });

  async function search(rawQuery) {
    const query = String(rawQuery ?? '').trim();
    if (query.length < 2) return { query, tracks: [], collections: [] };

    const [youtubeResult, soundCloudHits, soundCloudArtists, soundCloudPlaylists] = await Promise.allSettled([
      yt.search(query),
      sc.searchHits(query, 20),
      sc.searchArtists(query),
      sc.searchPlaylists(query),
    ]);

    let youtubeError = null;
    let youtubeTracks = [];
    const collections = [];
    if (youtubeResult.status === 'fulfilled') {
      youtubeTracks = Array.isArray(youtubeResult.value?.tracks) ? youtubeResult.value.tracks : [];
      collections.push(...(Array.isArray(youtubeResult.value?.collections) ? youtubeResult.value.collections : []));
    } else {
      youtubeError = youtubeResult.reason;
    }

    const hits = soundCloudHits.status === 'fulfilled' ? soundCloudHits.value : [];
    if (soundCloudArtists.status === 'fulfilled') {
      collections.push(...(Array.isArray(soundCloudArtists.value) ? soundCloudArtists.value : []));
    }
    if (soundCloudPlaylists.status === 'fulfilled') {
      collections.push(...(Array.isArray(soundCloudPlaylists.value) ? soundCloudPlaylists.value : []));
    }

    if (youtubeTracks.length === 0 && hits.length === 0 && collections.length === 0) {
      if (youtubeError) throw youtubeError;
      const failed = [soundCloudHits, soundCloudArtists, soundCloudPlaylists]
        .find((result) => result.status === 'rejected')?.reason;
      if (failed) throw failed;
      return { query, tracks: [], collections: [] };
    }

    const mergedTracks = dedupeTracks(merge(query, youtubeTracks, hits)).slice(0, 30);
    const mergedCollections = dedupeCollections(collections).slice(0, 16);
    return { query, tracks: mergedTracks, collections: mergedCollections };
  }

  async function soundCloudFeatured(limit) {
    const result = { tracks: [], albums: [], artists: [] };
    const seenTracks = new Set();
    const seenCollections = new Set();
    for (const seed of FEATURED_SEEDS) {
      if (result.tracks.length >= limit * 2) break;
      const [hitsResult, artistsResult, playlistsResult] = await Promise.allSettled([
        sc.searchHits(seed, 8),
        sc.searchArtists(seed),
        sc.searchPlaylists(seed),
      ]);
      if (hitsResult.status === 'fulfilled') {
        for (const hit of hitsResult.value) {
          const track = hit?.track;
          if (!track) continue;
          if (!(track.verified || hit.publisherArtist)) continue;
          const key = track.id || track.trackId;
          if (seenTracks.has(key)) continue;
          seenTracks.add(key);
          result.tracks.push(track);
        }
      }
      if (artistsResult.status === 'fulfilled') {
        for (const artist of artistsResult.value.slice(0, 2)) {
          if (!isVerifiedSoundCloudArtist(artist)) continue;
          const key = artist.id || `artist:${artist.browseId}`;
          if (seenCollections.has(key)) continue;
          seenCollections.add(key);
          result.artists.push(artist);
        }
      }
      if (playlistsResult.status === 'fulfilled') {
        for (const album of playlistsResult.value) {
          if (album.kind !== 'album') continue;
          const key = album.id || `album:${album.browseId}`;
          if (seenCollections.has(key)) continue;
          seenCollections.add(key);
          result.albums.push(album);
        }
      }
    }
    return {
      tracks: result.tracks.slice(0, limit * 2),
      albums: result.albums.slice(0, limit),
      artists: result.artists.slice(0, limit),
    };
  }

  async function featured(limit = 12) {
    const cloudTask = soundCloudFeatured(limit);
    let result = await timed(yt.home(limit), 9000);
    if (!result || typeof result !== 'object') result = { tracks: [], albums: [], artists: [] };
    result = {
      tracks: Array.isArray(result.tracks) ? [...result.tracks] : [],
      albums: Array.isArray(result.albums) ? [...result.albums] : [],
      artists: Array.isArray(result.artists) ? [...result.artists] : [],
    };

    if (result.tracks.length === 0 || result.albums.length === 0 || result.artists.length === 0) {
      const cloud = await timed(cloudTask, 7000);
      if (cloud) {
        if (result.tracks.length === 0) result.tracks = cloud.tracks || [];
        if (result.albums.length === 0) result.albums = cloud.albums || [];
        if (result.artists.length === 0) result.artists = cloud.artists || [];
      }
    }

    if (result.tracks.length === 0 && result.albums.length === 0 && result.artists.length === 0) {
      const fallback = await timed(yt.search('Daft Punk'), 7000);
      if (fallback) {
        const collections = Array.isArray(fallback.collections) ? fallback.collections : [];
        result.artists = collections.filter((item) => item.kind === 'artist').slice(0, limit);
        result.albums = collections.filter((item) => item.kind === 'album').slice(0, limit);
        result.tracks = (fallback.tracks || []).slice(0, limit * 2);
      }
    }

    return {
      tracks: dedupeTracks(result.tracks).slice(0, limit * 2),
      albums: dedupeCollections(result.albums).slice(0, limit),
      artists: dedupeCollections(result.artists).slice(0, limit),
    };
  }

  async function collection(kind, browseId) {
    const id = String(browseId ?? '');
    if (!id) throw new ProviderError('That catalog page could not be loaded.', 'notFound');
    if (sourceOf(id) === 'soundcloud') {
      if (kind === 'artist' || id.startsWith('sc_user:')) {
        const result = await sc.artist({ kind: 'artist', browseId: id, title: '', subtitle: '' });
        return { collection: result.collection, extra: { albums: result.albums, singles: result.singles, bio: result.bio } };
      }
      const result = await sc.details({ kind, browseId: id, title: '', subtitle: '' });
      return { collection: result.collection };
    }
    if (kind === 'artist') {
      const result = await yt.artist(id, null);
      return { collection: result.collection, extra: { albums: result.albums, singles: result.singles, bio: result.bio } };
    }
    const result = await yt.details(id, kind, null);
    return { collection: result.collection, extra: { artist: result.artist, year: result.year, description: result.description } };
  }

  // Search one provider only. Used by the resolver's fallback matcher so a
  // failed source can be matched against the other source's own results (the
  // merged list drops SoundCloud twins of YouTube rows).
  async function searchSource(source, rawQuery) {
    const query = String(rawQuery ?? '').trim();
    if (!query) return [];
    if (source === 'soundcloud') {
      const hits = await sc.searchHits(query, 20);
      return hits.map((hit) => hit.track).filter(Boolean);
    }
    if (source === 'youtube') {
      const result = await yt.search(query);
      return Array.isArray(result?.tracks) ? result.tracks : [];
    }
    const merged = await search(query);
    return merged.tracks;
  }

  async function radio(trackId, limit = 25) {
    const id = String(trackId ?? '');
    if (!id) return [];
    if (id.startsWith('sc:')) {
      const numeric = Number(id.slice(3));
      if (!Number.isFinite(numeric)) return [];
      return sc.radio(numeric, limit);
    }
    return yt.radio(id, limit);
  }

  async function track(trackId) {
    const id = String(trackId ?? '');
    if (!id) throw new ProviderError('The track could not be found.', 'notFound');
    if (id.startsWith('sc:')) {
      const numeric = Number(id.slice(3));
      if (!Number.isFinite(numeric)) throw new ProviderError('The track could not be found.', 'notFound');
      return sc.track(numeric);
    }
    return yt.track(id);
  }

  return { search, searchSource, featured, collection, radio, track };
}

module.exports = {
  FEATURED_SEEDS,
  createCatalog,
  timed,
  isVerifiedSoundCloudArtist,
  parseMonthlyListenersCount,
};
