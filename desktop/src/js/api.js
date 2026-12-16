// Lilt API v1 client. Lives in the renderer; every request goes through the
// injected transport (Electron main process IPC in the app, a fake in tests).

export const API_ORIGIN = 'https://lilt-api-girrfa-preview.freebuff.site';
export const API_BASE = `${API_ORIGIN}/v1`;

export class LiltApiError extends Error {
  constructor(message, { status = 0, code = '', requestId = '' } = {}) {
    super(message);
    this.name = 'LiltApiError';
    this.status = status;
    this.code = code;
    this.requestId = requestId;
  }
}

const NETWORK_ERROR = 'Could not reach the Lilt API. Check your internet connection and try again.';

function friendlyMessage(status, code, message) {
  if (code === 'invalid_key') return 'That API key is not valid.';
  if (code === 'missing_key') return 'Enter your Lilt app key to connect.';
  if (status === 429) return 'The Lilt API is busy right now. Try again in a moment.';
  if (status >= 500) return `The Lilt API is temporarily unavailable (HTTP ${status}).`;
  return message || `The Lilt API returned HTTP ${status}.`;
}

/** Build the header-less playback URL from a POST /play token path. */
export function playbackUrl(path, base = API_BASE, origin = API_ORIGIN) {
  const raw = String(path ?? '').trim();
  if (!raw) return '';
  if (/^https?:\/\//i.test(raw)) return raw;
  if (raw.startsWith('/v1/')) return `${origin.replace(/\/+$/, '')}${raw}`;
  return `${base.replace(/\/+$/, '')}/${raw.replace(/^\/+/, '')}`;
}

export function normalizeTrack(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const trackId = String(raw.trackId ?? raw.providerTrackID ?? raw.id ?? '').trim();
  if (!trackId) return null;
  const num = (value, fallback = 0) => {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : fallback;
  };
  return {
    trackId,
    source: raw.source || (trackId.startsWith('sc:') ? 'soundcloud' : 'youtube'),
    providerTrackID: raw.providerTrackID || trackId,
    title: String(raw.title ?? 'Unknown title'),
    artist: String(raw.artist ?? ''),
    album: String(raw.album ?? ''),
    duration: num(raw.duration, 0),
    year: raw.year == null ? null : num(raw.year, null),
    artworkURL: typeof raw.artworkURL === 'string' && raw.artworkURL ? raw.artworkURL : null,
    pageURL: typeof raw.pageURL === 'string' && raw.pageURL ? raw.pageURL : null,
    explicit: raw.explicit === true,
    verified: raw.verified === true,
    unavailable: raw.unavailable === true,
    playable: raw.playable !== false,
    plays: raw.plays == null ? null : num(raw.plays, null),
    cached: raw.cached === true,
    savedAt: raw.savedAt || null,
    favorite: raw.favorite === true,
  };
}

export function normalizeCollection(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const browseId = String(raw.browseId ?? raw.id ?? '').trim();
  if (!browseId) return null;
  return {
    browseId,
    kind: raw.kind || 'album',
    source: raw.source || '',
    title: String(raw.title ?? ''),
    subtitle: String(raw.subtitle ?? ''),
    artworkURL: raw.artworkURL || raw.coverURL || null,
    trackCount: raw.trackCount == null ? null : Number(raw.trackCount) || 0,
    tracks: Array.isArray(raw.tracks) ? raw.tracks.map(normalizeTrack).filter(Boolean) : [],
  };
}

export function normalizePlaylist(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const id = String(raw.id ?? '').trim();
  if (!id) return null;
  const items = Array.isArray(raw.items) ? raw.items : [];
  return {
    id,
    name: String(raw.name ?? 'Playlist'),
    description: String(raw.description ?? ''),
    coverURL: raw.coverURL || null,
    createdAt: raw.createdAt || null,
    updatedAt: raw.updatedAt || null,
    items: items.map((item, index) => ({
      position: Number.isFinite(Number(item.position)) ? Number(item.position) : index,
      trackId: String(item.trackId ?? item.track?.trackId ?? ''),
      track: normalizeTrack(item.track || item),
    })).filter((item) => item.track || item.trackId),
  };
}

export class LiltApi {
  constructor({ transport, getKey, base = API_BASE, origin = API_ORIGIN } = {}) {
    this.transport = transport;
    this.getKey = getKey || (() => null);
    this.base = base;
    this.origin = origin;
  }

  async request(path, { method = 'GET', query = null, body = undefined, auth = true, timeoutMs = 20000 } = {}) {
    const url = new URL(this.base.replace(/\/+$/, '') + (path.startsWith('/') ? path : `/${path}`));
    if (query) {
      for (const [name, value] of Object.entries(query)) {
        if (value === undefined || value === null || value === '') continue;
        url.searchParams.set(name, String(value));
      }
    }

    const headers = { Accept: 'application/json' };
    if (auth) {
      const key = this.getKey();
      if (key) headers.Authorization = `Bearer ${key}`;
    }
    let payload = body;
    if (body !== undefined && body !== null && typeof body !== 'string') {
      headers['Content-Type'] = 'application/json';
      payload = JSON.stringify(body);
    }

    let response;
    try {
      response = await this.transport({
        url: url.toString(),
        method,
        headers,
        body: payload,
        timeoutMs,
      });
    } catch {
      throw new LiltApiError(NETWORK_ERROR, { code: 'network' });
    }

    if (!response || response.status === 0) {
      const detail = response && response.error ? response.error : '';
      throw new LiltApiError(
        detail && /timed out/i.test(detail)
          ? 'The Lilt API did not answer in time. Check your connection and try again.'
          : NETWORK_ERROR,
        { code: 'network' }
      );
    }

    const status = Number(response.status) || 0;
    const text = typeof response.bodyText === 'string' ? response.bodyText : '';
    let parsed = null;
    if (text) {
      try {
        parsed = JSON.parse(text);
      } catch {
        parsed = null;
      }
    }

    if (status < 200 || status >= 300) {
      const info = parsed && parsed.error && typeof parsed.error === 'object' ? parsed.error : {};
      const code = String(info.code ?? '');
      const message = friendlyMessage(status, code, String(info.message ?? ''));
      throw new LiltApiError(message, { status, code, requestId: String(info.requestId ?? '') });
    }

    if (status === 204 || text.trim() === '') return null;
    if (parsed === null) {
      throw new LiltApiError('The Lilt API returned an unreadable response.', { status, code: 'bad_response' });
    }
    return parsed;
  }

  health() {
    return this.request('/health', { auth: false });
  }

  app() {
    return this.request('/app');
  }

  async search({ q, type = 'all', provider = 'all', limit = 20 } = {}) {
    const data = await this.request('/search', { query: { q, type, provider, limit } });
    const items = (list) => (Array.isArray(list) ? list.map(normalizeCollection).filter(Boolean) : []);
    return {
      query: String(data?.query ?? q ?? ''),
      tracks: Array.isArray(data?.tracks) ? data.tracks.map(normalizeTrack).filter(Boolean) : [],
      albums: items(data?.albums),
      artists: items(data?.artists),
      playlists: items(data?.playlists),
    };
  }

  suggestions(q) {
    return this.request('/search/suggestions', { query: { q } });
  }

  async track(trackId) {
    return normalizeTrack(await this.request(`/tracks/${encodeURIComponent(trackId)}`));
  }

  async related(trackId, limit = 20) {
    const data = await this.request(`/tracks/${encodeURIComponent(trackId)}/related`, { query: { limit } });
    return Array.isArray(data?.items) ? data.items.map(normalizeTrack).filter(Boolean) : [];
  }

  async album(browseId) {
    return normalizeCollection(await this.request(`/albums/${encodeURIComponent(browseId)}`));
  }

  async artist(browseId) {
    return normalizeCollection(await this.request(`/artists/${encodeURIComponent(browseId)}`));
  }

  async catalogPlaylist(browseId) {
    return normalizeCollection(await this.request(`/catalog-playlists/${encodeURIComponent(browseId)}`));
  }

  async collection(kind, browseId) {
    if (kind === 'artist') return this.artist(browseId);
    if (kind === 'playlist') return this.catalogPlaylist(browseId);
    return this.album(browseId);
  }

  async play(trackId, ttlSeconds = 900) {
    const data = await this.request('/play', {
      method: 'POST',
      body: { trackId, ttlSeconds },
    });
    const path = String(data?.path ?? '');
    return {
      trackId: data?.trackId || trackId,
      path,
      expiresIn: Number(data?.expiresIn) || ttlSeconds,
      url: playbackUrl(path, this.base, this.origin),
    };
  }

  async resolvePlayUrl(trackId) {
    const token = await this.play(trackId);
    if (!token.url) throw new LiltApiError('The Lilt API did not return a play link for this track.', { code: 'no_play_path' });
    return token.url;
  }

  async importUrl(url) {
    const data = await this.request('/imports', { method: 'POST', body: { url } });
    return {
      track: normalizeTrack(data?.track || null),
      collection: normalizeCollection(data?.collection || null),
    };
  }

  async match({ title, artist, duration }) {
    const data = await this.request('/matches', {
      method: 'POST',
      body: { title, artist, duration },
    });
    return { match: normalizeTrack(data?.match || null), confidence: Number(data?.confidence) || 0 };
  }

  async library({ since, cursor, limit = 200 } = {}) {
    const data = await this.request('/me/library', { query: { since, cursor, limit } });
    const items = Array.isArray(data?.items) ? data.items : [];
    return {
      userId: data?.userId || '',
      nextCursor: data?.nextCursor || null,
      items: items.map((item) => {
        const track = normalizeTrack(item.track || item);
        return {
          trackId: String(item.trackId ?? track?.trackId ?? ''),
          track,
          savedAt: item.savedAt || null,
          favorite: item.favorite === true,
          deleted: item.deleted === true,
        };
      }).filter((item) => item.trackId),
    };
  }

  saveTrack(trackId, favorite = false) {
    return this.request('/me/tracks', { method: 'POST', body: { trackId, favorite } });
  }

  removeTrack(trackId) {
    return this.request(`/me/tracks/${encodeURIComponent(trackId)}`, { method: 'DELETE' });
  }

  patchTrack(trackId, patch) {
    return this.request(`/me/tracks/${encodeURIComponent(trackId)}`, { method: 'PATCH', body: patch });
  }

  async playlists() {
    const data = await this.request('/me/playlists');
    return Array.isArray(data?.items) ? data.items.map(normalizePlaylist).filter(Boolean) : [];
  }

  async playlist(playlistId) {
    return normalizePlaylist(await this.request(`/me/playlists/${encodeURIComponent(playlistId)}`));
  }

  async createPlaylist(payload) {
    return normalizePlaylist(await this.request('/me/playlists', { method: 'POST', body: payload }));
  }

  async patchPlaylist(playlistId, patch) {
    return normalizePlaylist(await this.request(`/me/playlists/${encodeURIComponent(playlistId)}`, { method: 'PATCH', body: patch }));
  }

  deletePlaylist(playlistId) {
    return this.request(`/me/playlists/${encodeURIComponent(playlistId)}`, { method: 'DELETE' });
  }

  async addPlaylistTracks(playlistId, trackIds, insertAt) {
    return normalizePlaylist(await this.request(`/me/playlists/${encodeURIComponent(playlistId)}/tracks`, {
      method: 'POST',
      body: insertAt === undefined ? { trackIds } : { trackIds, insertAt },
    }));
  }

  async replacePlaylistTracks(playlistId, trackIds) {
    return normalizePlaylist(await this.request(`/me/playlists/${encodeURIComponent(playlistId)}/tracks`, {
      method: 'PUT',
      body: { trackIds },
    }));
  }

  recordPlay({ trackId, position, duration, completed }) {
    const body = { trackId };
    if (Number.isFinite(position)) body.position = position;
    if (Number.isFinite(duration)) body.duration = duration;
    if (typeof completed === 'boolean') body.completed = completed;
    return this.request('/me/plays', { method: 'POST', body });
  }

  async progress() {
    const data = await this.request('/me/progress');
    return Array.isArray(data?.items) ? data.items.map((item) => ({
      trackId: String(item.trackId ?? item.track?.trackId ?? ''),
      position: Number(item.position) || 0,
      duration: Number(item.duration) || 0,
      updatedAt: item.updatedAt || null,
      track: normalizeTrack(item.track || null),
    })).filter((item) => item.trackId) : [];
  }

  async trackProgress(trackId) {
    const data = await this.request(`/me/progress/${encodeURIComponent(trackId)}`);
    return {
      trackId: String(data?.trackId ?? trackId),
      position: Number(data?.position) || 0,
      duration: Number(data?.duration) || 0,
      updatedAt: data?.updatedAt || null,
    };
  }

  putProgress(trackId, position, duration) {
    const body = { position };
    if (Number.isFinite(duration)) body.duration = duration;
    return this.request(`/me/progress/${encodeURIComponent(trackId)}`, { method: 'PUT', body });
  }

  async recent(limit = 30) {
    const data = await this.request('/me/recent', { query: { limit } });
    return Array.isArray(data?.items) ? data.items.map((item) => ({
      trackId: String(item.trackId ?? item.track?.trackId ?? ''),
      playedAt: item.playedAt || null,
      track: normalizeTrack(item.track || item),
    })).filter((item) => item.track) : [];
  }

  async stats() {
    const data = await this.request('/me/stats');
    return {
      tracks: Number(data?.tracks) || 0,
      playlists: Number(data?.playlists) || 0,
      plays: Number(data?.plays) || 0,
      favorites: Number(data?.favorites) || 0,
      lastPlayedAt: data?.lastPlayedAt || null,
    };
  }

  async home() {
    const data = await this.request('/me/home');
    return {
      shelves: Array.isArray(data?.shelves) ? data.shelves : [],
      stats: data?.stats || null,
    };
  }

  async generatePlaylist(prompt, limit = 25) {
    return this.request('/playlists/generate', { method: 'POST', body: { prompt, limit } });
  }
}
