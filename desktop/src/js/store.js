// App data store: library, playlists, progress, recent plays, stats and the
// "For You" catalog shelves. The local API owns the stored library and a local
// snapshot makes the next launch instant.

import { Emitter } from './emitter.js';
import { uniqueId } from './ids.js';

const FEATURED_SEEDS = ['Daft Punk', 'Frank Ocean', 'Tame Impala', 'SZA'];
const FEATURED_TTL = 6 * 60 * 60 * 1000;

function dedupeTracks(tracks) {
  const seen = new Set();
  const out = [];
  for (const track of tracks) {
    if (!track || seen.has(track.trackId)) continue;
    seen.add(track.trackId);
    out.push(track);
  }
  return out;
}

function dedupeCollections(collections) {
  const seen = new Set();
  const out = [];
  for (const item of collections) {
    if (!item || seen.has(`${item.kind}:${item.browseId}`)) continue;
    seen.add(`${item.kind}:${item.browseId}`);
    out.push(item);
  }
  return out;
}

export class Store extends Emitter {
  constructor({ api, local }) {
    super();
    this.api = api;
    this.local = local;
    this.state = {
      loaded: false,
      loading: false,
      refreshing: false,
      error: null,
      library: [],
      playlists: [],
      recent: [],
      progress: [],
      stats: { tracks: 0, playlists: 0, plays: 0, favorites: 0, lastPlayedAt: null },
      plays: local?.getPlays() || {},
      featured: { tracks: [], albums: [], artists: [], loadedAt: 0 },
      featuredLoading: false,
      featuredError: null,
      home: { shelves: [], stats: null },
    };
  }

  hydrate() {
    const cached = this.local?.getCache();
    if (!cached) return false;
    try {
      if (Array.isArray(cached.library)) this.state.library = cached.library;
      if (Array.isArray(cached.playlists)) this.state.playlists = cached.playlists;
      if (Array.isArray(cached.recent)) this.state.recent = cached.recent;
      if (Array.isArray(cached.progress)) this.state.progress = cached.progress;
      if (cached.stats) this.state.stats = { ...this.state.stats, ...cached.stats };
      if (cached.featured && Array.isArray(cached.featured.tracks)) this.state.featured = cached.featured;
      this.state.loaded = true;
      this.emit('change');
      return true;
    } catch {
      return false;
    }
  }

  persist() {
    this.local?.setCache({
      library: this.state.library,
      playlists: this.state.playlists,
      recent: this.state.recent,
      progress: this.state.progress,
      stats: this.state.stats,
      featured: this.state.featured,
      savedAt: new Date().toISOString(),
    });
  }

  _handleAuthError(error) {
    if (error && (error.code === 'invalid_key' || error.code === 'missing_key')) {
      this.emit('authError', error);
      return true;
    }
    return false;
  }

  async refreshAll() {
    if (this.state.refreshing) return;
    this.state.refreshing = true;
    this.state.loading = !this.state.loaded;
    this.state.error = null;
    this.emit('change');
    try {
      await this._loadLibrary();
      const results = await Promise.allSettled([
        this.api.playlists(),
        this.api.recent(30),
        this.api.progress(),
        this.api.stats(),
        this.api.home().catch(() => ({ shelves: [], stats: null })),
      ]);
      const [playlists, recent, progress, stats, home] = results;
      if (playlists.status === 'fulfilled') this.state.playlists = playlists.value;
      if (recent.status === 'fulfilled') this.state.recent = recent.value;
      if (progress.status === 'fulfilled') this.state.progress = progress.value;
      if (stats.status === 'fulfilled') this.state.stats = stats.value;
      if (home.status === 'fulfilled') this.state.home = home.value;
      this.state.loaded = true;
      this.persist();
    } catch (error) {
      if (!this._handleAuthError(error)) {
        this.state.error = error?.message || 'Could not load your library.';
      }
    } finally {
      this.state.refreshing = false;
      this.state.loading = false;
      this.emit('change');
    }
  }

  async _loadLibrary() {
    let cursor = null;
    let pages = 0;
    const items = [];
    do {
      const page = await this.api.library({ cursor, limit: 200 });
      items.push(...page.items);
      cursor = page.nextCursor;
      pages += 1;
    } while (cursor && pages < 20);

    const existing = new Map(this.state.library.map((track) => [track.trackId, track]));
    const library = [];
    for (const item of items) {
      if (item.deleted) {
        existing.delete(item.trackId);
        continue;
      }
      const track = item.track || existing.get(item.trackId);
      if (!track) continue;
      library.push({
        ...track,
        savedAt: item.savedAt || track.savedAt || null,
        favorite: item.favorite === true,
      });
    }
    // A delta read may return tombstones; when a full read arrives, trust it.
    this.state.library = library;
  }

  async refreshLibrary() {
    try {
      await this._loadLibrary();
      this.state.loaded = true;
      this.persist();
      this.emit('change');
    } catch (error) {
      if (!this._handleAuthError(error)) {
        this.state.error = error?.message || 'Could not refresh the library.';
      }
      this.emit('change');
    }
  }

  // ---- Featured catalog shelves (For You) --------------------------------

  async loadFeatured({ force = false } = {}) {
    const featured = this.state.featured;
    const fresh = featured.loadedAt && Date.now() - featured.loadedAt < FEATURED_TTL;
    if (!force && fresh && featured.tracks.length > 0) return;
    if (this.state.featuredLoading) return;
    this.state.featuredLoading = true;
    this.state.featuredError = null;
    this.emit('change');
    try {
      let tracks;
      let albums;
      let artists;
      if (typeof this.api.featured === 'function') {
        const data = await this.api.featured();
        tracks = dedupeTracks(Array.isArray(data?.tracks) ? data.tracks : []).slice(0, 10);
        albums = dedupeCollections(Array.isArray(data?.albums) ? data.albums : []).slice(0, 8);
        artists = dedupeCollections(Array.isArray(data?.artists) ? data.artists : []).slice(0, 6);
      } else {
        const requests = FEATURED_SEEDS.map((seed) =>
          this.api.search({ q: seed, type: 'all', limit: 6 }).catch(() => null)
        );
        const settled = await Promise.all(requests);
        const results = settled.filter(Boolean);
        tracks = dedupeTracks(results.flatMap((result) => result.tracks)).slice(0, 10);
        albums = dedupeCollections(results.flatMap((result) => result.albums)).slice(0, 8);
        artists = dedupeCollections(results.flatMap((result) => result.artists)).slice(0, 6);
      }
      if (tracks.length > 0 || albums.length > 0 || artists.length > 0) {
        this.state.featured = { tracks, albums, artists, loadedAt: Date.now() };
        this.state.featuredError = null;
        this.persist();
      } else if (featured.tracks.length === 0) {
        this.state.featuredError = 'The catalog did not answer. Check your connection and try again.';
      }
    } catch (error) {
      if (this._handleAuthError(error)) return;
      if (featured.tracks.length === 0) {
        this.state.featuredError = error?.message || 'The catalog did not answer.';
      }
    } finally {
      this.state.featuredLoading = false;
      this.emit('change');
    }
  }

  async search(query) {
    return this.api.search({ q: query, type: 'all', limit: 24 });
  }

  async loadCollection(kind, browseId) {
    return this.api.collection(kind, browseId);
  }

  async loadRelated(trackId) {
    return this.api.related(trackId, 20);
  }

  // ---- Library mutations --------------------------------------------------

  findLibraryTrack(trackId) {
    return this.state.library.find((track) => track.trackId === trackId) || null;
  }

  isSaved(trackId) {
    return this.state.library.some((track) => track.trackId === trackId);
  }

  isFavorite(trackId) {
    return this.state.library.some((track) => track.trackId === trackId && track.favorite);
  }

  async saveTrack(track) {
    if (!track) return;
    if (this.isSaved(track.trackId)) return;
    const result = await this.api.saveTrack(track.trackId, false, track);
    const existing = this.findLibraryTrack(track.trackId);
    if (!existing) {
      this.state.library = [
        { ...track, favorite: result?.favorite === true, savedAt: result?.savedAt || new Date().toISOString() },
        ...this.state.library,
      ];
    }
    this.persist();
    this.emit('change');
  }

  async removeTrack(track) {
    const trackId = typeof track === 'string' ? track : track?.trackId;
    if (!trackId) return;
    await this.api.removeTrack(trackId);
    this.state.library = this.state.library.filter((item) => item.trackId !== trackId);
    this.persist();
    this.emit('change');
  }

  async toggleFavorite(track) {
    if (!track) return;
    const saved = this.findLibraryTrack(track.trackId);
    if (!saved) {
      const result = await this.api.saveTrack(track.trackId, true, track);
      this.state.library = [
        { ...track, favorite: result?.favorite !== false, savedAt: result?.savedAt || new Date().toISOString() },
        ...this.state.library,
      ];
      this.persist();
      this.emit('change');
      return;
    }
    const next = !saved.favorite;
    await this.api.patchTrack(track.trackId, { favorite: next });
    this.state.library = this.state.library.map((item) =>
      item.trackId === track.trackId ? { ...item, favorite: next } : item
    );
    this.persist();
    this.emit('change');
  }

  async toggleLibraryFavorite(trackId) {
    const track = this.findLibraryTrack(trackId);
    if (!track) return;
    await this.toggleFavorite(track);
  }

  // ---- Playlists ----------------------------------------------------------

  playlistById(id) {
    return this.state.playlists.find((playlist) => playlist.id === id) || null;
  }

  async refreshPlaylist(id) {
    try {
      const fresh = await this.api.playlist(id);
      if (fresh) {
        this._replacePlaylist(fresh);
        this.persist();
        this.emit('change');
      }
      return fresh;
    } catch (error) {
      this._handleAuthError(error);
      throw error;
    }
  }

  _replacePlaylist(playlist) {
    const exists = this.state.playlists.some((item) => item.id === playlist.id);
    this.state.playlists = exists
      ? this.state.playlists.map((item) => (item.id === playlist.id ? playlist : item))
      : [playlist, ...this.state.playlists];
  }

  async createPlaylist({ name, description = '' }) {
    const trimmed = String(name || '').trim();
    if (!trimmed) throw new Error('Enter a playlist name.');
    const playlist = await this.api.createPlaylist({
      id: uniqueId(),
      name: trimmed,
      description: String(description || '').trim(),
    });
    if (!playlist) throw new Error('The playlist could not be created.');
    this._replacePlaylist({ ...playlist, items: playlist.items || [] });
    this.persist();
    this.emit('change');
    return playlist;
  }

  async updatePlaylist(id, patch) {
    const fresh = await this.api.patchPlaylist(id, patch);
    if (fresh) this._replacePlaylist(fresh);
    this.persist();
    this.emit('change');
    return fresh;
  }

  async deletePlaylist(id) {
    await this.api.deletePlaylist(id);
    this.state.playlists = this.state.playlists.filter((playlist) => playlist.id !== id);
    this.persist();
    this.emit('change');
  }

  async addToPlaylist(id, trackIds, insertAt) {
    const ids = Array.isArray(trackIds) ? trackIds : [trackIds];
    const fresh = await this.api.addPlaylistTracks(id, ids, insertAt);
    if (fresh) this._replacePlaylist(fresh);
    this.persist();
    this.emit('change');
    return fresh;
  }

  async replacePlaylistTracks(id, trackIds) {
    const fresh = await this.api.replacePlaylistTracks(id, trackIds);
    if (fresh) this._replacePlaylist(fresh);
    this.persist();
    this.emit('change');
    return fresh;
  }

  async removeFromPlaylist(id, trackId) {
    const playlist = this.playlistById(id);
    if (!playlist) return;
    const ids = playlist.items.map((item) => item.trackId).filter((value) => value !== trackId);
    return this.replacePlaylistTracks(id, ids);
  }

  async movePlaylistItem(id, fromIndex, toIndex) {
    const playlist = this.playlistById(id);
    if (!playlist) return;
    const ids = playlist.items.map((item) => item.trackId);
    if (fromIndex < 0 || fromIndex >= ids.length) return;
    const target = Math.max(0, Math.min(toIndex, ids.length - 1));
    if (fromIndex === target) return;
    const [moved] = ids.splice(fromIndex, 1);
    ids.splice(target, 0, moved);
    return this.replacePlaylistTracks(id, ids);
  }

  // ---- Plays, progress, stats --------------------------------------------

  recordPlay(trackId) {
    if (!trackId) return;
    this.state.plays = this.local?.bumpPlay(trackId) || this.state.plays;
    this.state.stats = { ...this.state.stats, plays: (Number(this.state.stats.plays) || 0) + 1 };
    this.api.recordPlay({ trackId }).catch(() => {});
    this.emit('change');
  }

  saveProgress({ trackId, position, duration, completed = false }) {
    this.updateProgressLocal({ trackId, position, duration, completed });
    this.api.putProgress(trackId, position, duration).catch(() => {});
    if (completed) {
      this.api.recordPlay({ trackId, position, duration, completed: true }).catch(() => {});
    }
  }

  updateProgressLocal({ trackId, position, duration }) {
    if (!trackId) return;
    const next = { trackId, position, duration, updatedAt: new Date().toISOString() };
    this.state.progress = [next, ...this.state.progress.filter((item) => item.trackId !== trackId)].slice(0, 40);
  }

  progressFor(trackId) {
    return this.state.progress.find((item) => item.trackId === trackId) || null;
  }

  async refreshStats() {
    try {
      this.state.stats = await this.api.stats();
      this.persist();
      this.emit('change');
    } catch {
      // Keep the cached stats.
    }
  }

  /** Library-derived shelves returned by GET /me/home, normalized defensively. */
  homeShelves() {
    const shelves = Array.isArray(this.state.home?.shelves) ? this.state.home.shelves : [];
    const out = [];
    for (const shelf of shelves) {
      if (!shelf || typeof shelf !== 'object') continue;
      const title = String(shelf.title || shelf.name || shelf.label || '').trim();
      const rawItems = Array.isArray(shelf.tracks)
        ? shelf.tracks
        : Array.isArray(shelf.items)
          ? shelf.items
          : [];
      const tracks = dedupeTracks(rawItems.map((item) => item?.track || item).filter((item) => item && item.title));
      if (title && tracks.length > 0) out.push({ title, tracks });
    }
    return out;
  }
}
