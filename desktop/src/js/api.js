// Shared normalizers for catalog tracks, collections and local playlists.
// Used by the local API (localApi.js); there is no remote Lilt API client.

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
