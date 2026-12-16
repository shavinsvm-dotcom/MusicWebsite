// Local API for Lilt Desktop. The catalog (search, pages, streams) comes from
// the Electron main process; the library, playlists, recent plays and progress
// stay on this PC in localStorage. It has the same method names as the old
// server-backed LiltApi so the store and views work unchanged.

import { normalizeTrack, normalizeCollection } from './api.js';

function cleanIpcMessage(error) {
  const raw = String(error?.message || error || '');
  return raw.replace(/^Error invoking remote method '[^']+':\s*(Error:\s*)?/, '').trim();
}

export class LocalApiError extends Error {
  constructor(message, { code = '' } = {}) {
    super(message);
    this.name = 'LocalApiError';
    this.code = code;
  }
}

const MAX_TRACKS = 2000;
const MAX_RECENT = 50;
const MAX_PROGRESS = 40;

export class LocalApi {
  constructor({ local, request } = {}) {
    this.local = local;
    this.request = request;
    this._tracks = new Map();
    this._library = [];
    this._playlists = [];
    this._recent = [];
    this._progress = [];

    const storedTracks = local?.getLocal('tracks', {});
    if (storedTracks && typeof storedTracks === 'object') {
      for (const [key, value] of Object.entries(storedTracks)) {
        const track = normalizeTrack(value);
        if (track) this._tracks.set(track.trackId || key, track);
      }
    }
    const storedLibrary = local?.getLocal('library', []);
    if (Array.isArray(storedLibrary)) {
      this._library = storedLibrary
        .map((entry) => {
          const track = normalizeTrack(entry?.track);
          if (!track) return null;
          return {
            trackId: track.trackId,
            track,
            favorite: entry.favorite === true,
            savedAt: entry.savedAt || null,
          };
        })
        .filter(Boolean);
    }
    const storedPlaylists = local?.getLocal('playlists', []);
    if (Array.isArray(storedPlaylists)) {
      this._playlists = storedPlaylists
        .map((playlist) => this._cleanStoredPlaylist(playlist))
        .filter(Boolean);
    }
    const storedRecent = local?.getLocal('recent', []);
    if (Array.isArray(storedRecent)) {
      this._recent = storedRecent
        .map((entry) => {
          const track = normalizeTrack(entry?.track);
          if (!track || !entry?.trackId) return null;
          return { trackId: track.trackId, track, playedAt: entry.playedAt || null };
        })
        .filter(Boolean);
    }
    const storedProgress = local?.getLocal('progress', []);
    if (Array.isArray(storedProgress)) {
      this._progress = storedProgress
        .filter((entry) => entry && typeof entry.trackId === 'string')
        .map((entry) => ({
          trackId: entry.trackId,
          position: Number(entry.position) || 0,
          duration: Number(entry.duration) || 0,
          updatedAt: entry.updatedAt || null,
        }));
    }
  }

  _cleanStoredPlaylist(raw) {
    if (!raw || typeof raw !== 'object' || typeof raw.id !== 'string' || !raw.id) return null;
    const items = Array.isArray(raw.items)
      ? raw.items
        .map((item, index) => {
          const track = normalizeTrack(item?.track || item);
          const trackId = String(item?.trackId ?? track?.trackId ?? '');
          if (!trackId) return null;
          return { position: index, trackId, track };
        })
        .filter(Boolean)
      : [];
    return {
      id: raw.id,
      name: String(raw.name ?? 'Playlist'),
      description: String(raw.description ?? ''),
      coverURL: raw.coverURL || null,
      createdAt: raw.createdAt || null,
      updatedAt: raw.updatedAt || null,
      items,
    };
  }

  // ---- Storage -------------------------------------------------------------

  _persist() {
    if (!this.local?.setLocal) return;
    const tracksObject = {};
    for (const [key, track] of this._tracks) tracksObject[key] = track;
    this.local.setLocal('tracks', tracksObject);
    this.local.setLocal('library', this._library);
    this.local.setLocal('playlists', this._playlists);
    this.local.setLocal('recent', this._recent);
    this.local.setLocal('progress', this._progress);
  }

  _remember(raw) {
    const track = normalizeTrack(raw);
    if (!track) return null;
    const existing = this._tracks.get(track.trackId);
    this._tracks.delete(track.trackId);
    this._tracks.set(track.trackId, { ...existing, ...track });
    if (this._tracks.size > MAX_TRACKS) {
      const oldest = this._tracks.keys().next().value;
      if (oldest !== undefined) this._tracks.delete(oldest);
    }
    return track;
  }

  _knownTrack(trackId) {
    if (!trackId) return null;
    const id = String(trackId);
    const direct = this._tracks.get(id);
    if (direct) return direct;
    const library = this._library.find((entry) => entry.trackId === id);
    if (library?.track) return library.track;
    for (const playlist of this._playlists) {
      for (const item of playlist.items) {
        if (item.trackId === id && item.track) return item.track;
      }
    }
    const recent = this._recent.find((entry) => entry.trackId === id);
    if (recent?.track) return recent.track;
    return null;
  }

  _rememberAll(tracks) {
    const normalized = [];
    for (const raw of tracks || []) {
      const track = this._remember(raw);
      if (track) normalized.push(track);
    }
    return normalized;
  }

  async _catalog(action, params) {
    if (typeof this.request !== 'function') {
      throw new LocalApiError('The catalog needs the Lilt desktop app.', { code: 'no_catalog' });
    }
    try {
      return await this.request(action, params);
    } catch (error) {
      const message = cleanIpcMessage(error) || 'The catalog did not answer. Check your connection and try again.';
      throw new LocalApiError(message, { code: error?.code || '' });
    }
  }

  async _fetchTrack(trackId) {
    const known = this._knownTrack(trackId);
    if (known) return known;
    try {
      const raw = await this._catalog('track', { trackId });
      return raw ? this._remember(raw) : null;
    } catch {
      return null;
    }
  }

  // ---- Catalog -------------------------------------------------------------

  async app() {
    return { name: 'This PC', keyId: '', scopes: [], rateLimitPerMinute: 0 };
  }

  async search({ q, limit = 24 } = {}) {
    const query = String(q ?? '').trim();
    if (query.length < 2) return { query, tracks: [], albums: [], artists: [], playlists: [] };
    const data = await this._catalog('search', { query, limit });
    const tracks = this._rememberAll(data?.tracks || []);
    const collections = (Array.isArray(data?.collections) ? data.collections : [])
      .map((raw) => normalizeCollection(raw))
      .filter(Boolean);
    this._persist();
    return {
      query: String(data?.query ?? query),
      tracks,
      albums: collections.filter((item) => item.kind === 'album'),
      artists: collections.filter((item) => item.kind === 'artist'),
      playlists: collections.filter((item) => item.kind === 'playlist'),
    };
  }

  async featured() {
    const data = await this._catalog('featured', { limit: 12 });
    const tracks = this._rememberAll(data?.tracks || []);
    const albums = (Array.isArray(data?.albums) ? data.albums : []).map(normalizeCollection).filter(Boolean);
    const artists = (Array.isArray(data?.artists) ? data.artists : []).map(normalizeCollection).filter(Boolean);
    if (tracks.length > 0 || albums.length > 0 || artists.length > 0) this._persist();
    return { tracks, albums, artists };
  }

  async collection(kind, browseId) {
    const data = await this._catalog('collection', { kind, browseId });
    const raw = data?.collection || data;
    const collection = normalizeCollection(raw);
    if (!collection) throw new LocalApiError('That catalog page could not be loaded.');
    if (kind && (!raw?.kind)) collection.kind = kind;
    collection.tracks = this._rememberAll(collection.tracks || []);
    if (collection.tracks.length > 0) this._persist();
    return collection;
  }

  async track(trackId) {
    const track = await this._fetchTrack(trackId);
    if (!track) throw new LocalApiError('The track could not be found.');
    return track;
  }

  async related(trackId, limit = 20) {
    const data = await this._catalog('radio', { trackId, limit });
    const rawTracks = Array.isArray(data) ? data : (data?.tracks || data?.items || []);
    const tracks = this._rememberAll(rawTracks);
    if (tracks.length > 0) this._persist();
    return tracks;
  }

  async resolveStream(track) {
    if (!track) throw new LocalApiError('No track was selected.');
    const payload = {
      trackId: track.trackId || track.providerTrackID || '',
      source: track.source || '',
      providerTrackID: track.providerTrackID || track.trackId || '',
      title: track.title || '',
      artist: track.artist || '',
      duration: Number(track.duration) || 0,
      album: track.album || '',
    };
    let data;
    try {
      data = await this._catalog('resolve', { track: payload });
    } catch (error) {
      throw new LocalApiError(
        error?.message || `Couldn’t play “${track.title || 'this track'}”. The stream link could not be made.`,
        { code: error?.code || 'unavailable' },
      );
    }
    if (!data || typeof data !== 'object' || typeof data.url !== 'string' || !data.url) {
      throw new LocalApiError(`Couldn’t play “${track.title || 'this track'}”. The stream link could not be made.`);
    }
    if (data.matchedTrack) {
      this._remember(data.matchedTrack);
      this._persist();
    }
    return {
      url: data.url,
      isHLS: data.isHLS === true,
      codec: data.codec || '',
      mimeType: data.mimeType || '',
      source: data.source || '',
      providerTrackID: data.providerTrackID || '',
      expiresAt: data.expiresAt || null,
      matchedTrack: data.matchedTrack ? normalizeTrack(data.matchedTrack) : null,
      fallback: data.fallback || null,
    };
  }

  async resolvePlayUrl(trackId) {
    const track = this._knownTrack(trackId) || { trackId, title: 'this track' };
    const stream = await this.resolveStream(track);
    return stream.url;
  }

  // ---- Library -------------------------------------------------------------

  async library({ limit = 200 } = {}) {
    const items = this._library
      .map((entry) => {
        const track = normalizeTrack(entry.track) || this._knownTrack(entry.trackId);
        if (!track) return null;
        return {
          trackId: entry.trackId,
          track,
          savedAt: entry.savedAt || null,
          favorite: entry.favorite === true,
          deleted: false,
        };
      })
      .filter(Boolean)
      .slice(0, limit);
    return { userId: 'local', nextCursor: null, items };
  }

  async saveTrack(trackId, favorite = false, track = null) {
    const id = String(trackId || track?.trackId || track?.providerTrackID || '');
    if (!id) throw new LocalApiError('That song could not be saved.');
    const normalized = this._remember(track) || this._knownTrack(id);
    if (!normalized) throw new LocalApiError('That song could not be saved.');
    let entry = this._library.find((item) => item.trackId === id);
    if (!entry) {
      entry = {
        trackId: id,
        track: { ...normalized, favorite: favorite === true },
        favorite: favorite === true,
        savedAt: new Date().toISOString(),
      };
      this._library.unshift(entry);
    } else {
      entry.track = { ...entry.track, ...normalized, favorite: entry.favorite || favorite === true };
      entry.favorite = entry.favorite || favorite === true;
    }
    this._persist();
    return { trackId: id, favorite: entry.favorite, savedAt: entry.savedAt };
  }

  async removeTrack(trackId) {
    const id = String(trackId || '');
    this._library = this._library.filter((entry) => entry.trackId !== id);
    this._persist();
    return { ok: true };
  }

  async patchTrack(trackId, patch = {}) {
    const entry = this._library.find((item) => item.trackId === trackId);
    if (entry && typeof patch.favorite === 'boolean') {
      entry.favorite = patch.favorite;
      entry.track = { ...entry.track, favorite: patch.favorite };
      this._persist();
    }
    return { trackId, favorite: entry?.favorite === true };
  }

  // ---- Playlists -----------------------------------------------------------

  _playlistOut(playlist) {
    return {
      id: playlist.id,
      name: playlist.name,
      description: playlist.description || '',
      coverURL: playlist.coverURL || null,
      createdAt: playlist.createdAt || null,
      updatedAt: playlist.updatedAt || null,
      items: playlist.items.map((item, index) => ({
        position: index,
        trackId: item.trackId,
        track: normalizeTrack(item.track) || this._knownTrack(item.trackId),
      })),
    };
  }

  async playlists() {
    return this._playlists.map((playlist) => this._playlistOut(playlist));
  }

  async playlist(playlistId) {
    const playlist = this._playlists.find((item) => item.id === playlistId);
    return playlist ? this._playlistOut(playlist) : null;
  }

  async createPlaylist(payload = {}) {
    const name = String(payload.name ?? '').trim();
    if (!name) throw new LocalApiError('Enter a playlist name.');
    const now = new Date().toISOString();
    const playlist = {
      id: payload.id || `pl_${Date.now()}`,
      name,
      description: String(payload.description ?? '').trim(),
      coverURL: null,
      createdAt: now,
      updatedAt: now,
      items: [],
    };
    this._playlists.unshift(playlist);
    this._persist();
    return this._playlistOut(playlist);
  }

  async patchPlaylist(playlistId, patch = {}) {
    const playlist = this._playlists.find((item) => item.id === playlistId);
    if (!playlist) throw new LocalApiError('The playlist could not be found.');
    if (typeof patch.name === 'string' && patch.name.trim()) playlist.name = patch.name.trim();
    if (typeof patch.description === 'string') playlist.description = patch.description.trim();
    playlist.updatedAt = new Date().toISOString();
    this._persist();
    return this._playlistOut(playlist);
  }

  async deletePlaylist(playlistId) {
    this._playlists = this._playlists.filter((item) => item.id !== playlistId);
    this._persist();
    return { ok: true };
  }

  async addPlaylistTracks(playlistId, trackIds, insertAt) {
    const playlist = this._playlists.find((item) => item.id === playlistId);
    if (!playlist) throw new LocalApiError('The playlist could not be found.');
    const ids = Array.isArray(trackIds) ? trackIds : [trackIds];
    const existing = new Map(playlist.items.map((item) => [item.trackId, item.track]));
    const additions = [];
    for (const rawId of ids) {
      const trackId = String(rawId || '');
      if (!trackId || playlist.items.some((item) => item.trackId === trackId)) continue;
      const track = this._knownTrack(trackId) || existing.get(trackId) || await this._fetchTrack(trackId);
      additions.push({ trackId, track: normalizeTrack(track) || track || null });
    }
    if (typeof insertAt === 'number' && Number.isFinite(insertAt)) {
      const index = Math.max(0, Math.min(Math.trunc(insertAt), playlist.items.length));
      playlist.items.splice(index, 0, ...additions);
    } else {
      playlist.items.push(...additions);
    }
    playlist.updatedAt = new Date().toISOString();
    this._persist();
    return this._playlistOut(playlist);
  }

  async replacePlaylistTracks(playlistId, trackIds) {
    const playlist = this._playlists.find((item) => item.id === playlistId);
    if (!playlist) throw new LocalApiError('The playlist could not be found.');
    const ids = Array.isArray(trackIds) ? trackIds : [trackIds];
    const previous = new Map();
    for (const item of playlist.items) {
      if (!previous.has(item.trackId) && item.track) previous.set(item.trackId, item.track);
    }
    const items = [];
    for (const rawId of ids) {
      const trackId = String(rawId || '');
      if (!trackId) continue;
      const track = previous.get(trackId) || this._knownTrack(trackId) || await this._fetchTrack(trackId);
      items.push({ trackId, track: normalizeTrack(track) || track || null });
    }
    playlist.items = items;
    playlist.updatedAt = new Date().toISOString();
    this._persist();
    return this._playlistOut(playlist);
  }

  // ---- Progress, plays, stats ---------------------------------------------

  async recordPlay({ trackId } = {}) {
    const id = String(trackId || '');
    if (!id) return { ok: false };
    const track = normalizeTrack(this._knownTrack(id));
    this._recent = [
      { trackId: id, track, playedAt: new Date().toISOString() },
      ...this._recent.filter((entry) => entry.trackId !== id),
    ].slice(0, MAX_RECENT);
    this._persist();
    return { ok: true };
  }

  async progress() {
    return this._progress
      .map((entry) => ({
        ...entry,
        track: normalizeTrack(this._knownTrack(entry.trackId)),
      }))
      .filter((entry) => entry.trackId);
  }

  async trackProgress(trackId) {
    const entry = this._progress.find((item) => item.trackId === trackId);
    return {
      trackId,
      position: Number(entry?.position) || 0,
      duration: Number(entry?.duration) || 0,
      updatedAt: entry?.updatedAt || null,
    };
  }

  async putProgress(trackId, position, duration) {
    const id = String(trackId || '');
    if (!id) return { ok: false };
    const entry = {
      trackId: id,
      position: Number(position) || 0,
      duration: Number(duration) || 0,
      updatedAt: new Date().toISOString(),
    };
    this._progress = [entry, ...this._progress.filter((item) => item.trackId !== id)].slice(0, MAX_PROGRESS);
    this._persist();
    return entry;
  }

  async recent(limit = 30) {
    return this._recent
      .slice(0, limit)
      .map((entry) => {
        const track = normalizeTrack(entry.track) || this._knownTrack(entry.trackId);
        if (!track) return null;
        return { trackId: entry.trackId, playedAt: entry.playedAt || null, track };
      })
      .filter(Boolean);
  }

  async stats() {
    const playsMap = this.local?.getPlays?.() || {};
    const plays = Object.values(playsMap).reduce((sum, value) => sum + (Number(value) || 0), 0);
    return {
      tracks: this._library.length,
      playlists: this._playlists.length,
      plays,
      favorites: this._library.filter((entry) => entry.favorite === true).length,
      lastPlayedAt: this._recent[0]?.playedAt || null,
    };
  }

  async home() {
    return { shelves: [], stats: null };
  }

  async generatePlaylist() {
    throw new LocalApiError('Playlist generation is not available on this PC.');
  }
}
