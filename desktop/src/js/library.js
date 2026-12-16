// Library helpers ported from ios/MOTIF (Models.swift, ArtistsView.swift,
// LibraryStore.swift). Pure functions, so the tests can cover them.

export function normalizeWords(value) {
  return String(value ?? '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

export function searchTokens(query) {
  const normalized = normalizeWords(query);
  return normalized ? normalized.split(/\s+/) : [];
}

/** Every token has to match at least one field. */
export function matchesQuery(tokens, fields) {
  if (!tokens || tokens.length === 0) return false;
  const haystack = normalizeWords(fields.filter(Boolean).join(' '));
  return tokens.every((token) => haystack.includes(token));
}

/** Exact title comes first, then prefix, then substring, then the rest. */
export function rankTitle(title, query) {
  const trimmed = normalizeWords(query);
  if (!trimmed) return 0;
  const value = normalizeWords(title);
  if (value === trimmed) return 0;
  if (value.startsWith(trimmed)) return 1;
  if (value.includes(trimmed)) return 2;
  return 3;
}

export const SONG_SORTS = [
  { id: 'recentlyAdded', title: 'Recently added' },
  { id: 'title', title: 'Title' },
  { id: 'artist', title: 'Artist' },
  { id: 'album', title: 'Album' },
  { id: 'mostPlayed', title: 'Most played' },
];

export function sortTracks(tracks, sort = 'recentlyAdded', playCounts = {}) {
  const list = [...tracks];
  const byTitle = (a, b) => a.title.localeCompare(b.title, undefined, { sensitivity: 'base' });
  switch (sort) {
    case 'title':
      return list.sort(byTitle);
    case 'artist':
      return list.sort((a, b) => {
        const cmp = a.artist.localeCompare(b.artist, undefined, { sensitivity: 'base' });
        return cmp !== 0 ? cmp : byTitle(a, b);
      });
    case 'album':
      return list.sort((a, b) => {
        const cmp = (a.album || '').localeCompare(b.album || '', undefined, { sensitivity: 'base' });
        return cmp !== 0 ? cmp : byTitle(a, b);
      });
    case 'mostPlayed':
      return list.sort((a, b) => {
        const diff = (playCounts[b.trackId] || 0) - (playCounts[a.trackId] || 0);
        return diff !== 0 ? diff : byTitle(a, b);
      });
    case 'recentlyAdded':
    default:
      return list.sort((a, b) => String(b.savedAt || '').localeCompare(String(a.savedAt || '')));
  }
}

export function albumGroups(tracks) {
  const groups = new Map();
  for (const track of tracks) {
    const title = (track.album || '').trim();
    const key = (title || 'Singles').toLowerCase();
    if (!groups.has(key)) {
      groups.set(key, {
        id: key,
        title: title || 'Singles',
        artist: track.artist || 'Unknown artist',
        artworkURL: track.artworkURL || null,
        tracks: [],
      });
    }
    const group = groups.get(key);
    group.tracks.push(track);
    if (!group.artworkURL && track.artworkURL) group.artworkURL = track.artworkURL;
  }
  return [...groups.values()].sort((a, b) => a.title.localeCompare(b.title, undefined, { sensitivity: 'base' }));
}

function featuredBase(value) {
  const trimmed = String(value ?? '').trim();
  if (!trimmed) return null;
  const lower = trimmed.toLowerCase();
  const separators = [' feat. ', ' feat ', ' ft. ', ' ft ', ' featuring ', ' with '];
  let earliest = -1;
  for (const separator of separators) {
    const at = lower.indexOf(separator);
    if (at >= 0 && (earliest < 0 || at < earliest)) earliest = at;
  }
  if (earliest < 0) return null;
  const base = trimmed.slice(0, earliest).trim();
  return base || null;
}

function collaborationPrefix(value) {
  const trimmed = String(value ?? '').trim();
  if (!trimmed) return null;
  const lower = trimmed.toLowerCase();
  const separators = [' & ', ', '];
  let earliest = -1;
  for (const separator of separators) {
    const at = lower.indexOf(separator);
    if (at >= 0 && (earliest < 0 || at < earliest)) earliest = at;
  }
  if (earliest < 0) return null;
  const base = trimmed.slice(0, earliest).trim();
  return base.length >= 2 ? base : null;
}

function artistNormalized(value) {
  return String(value ?? '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/&/g, 'and')
    .replace(/[^a-z0-9]+/g, '');
}

function artistKey(value) {
  return artistNormalized(featuredBase(value) ?? value);
}

export function artistMatches(credit, groupName) {
  const target = artistKey(groupName);
  if (!target) return false;
  if (artistKey(credit) === target) return true;
  const base = featuredBase(credit);
  if (base && artistKey(base) === target) return true;
  const prefix = collaborationPrefix(credit);
  if (prefix && artistKey(prefix) === target) return true;
  return false;
}

export function artistGroups(tracks) {
  const exactKeys = new Set(tracks.map((track) => artistKey(String(track.artist || '').trim())));
  const order = [];
  const names = new Map();
  const counts = new Map();
  const artwork = new Map();

  for (const track of tracks) {
    const name = String(track.artist || '').trim();
    if (!name) continue;
    if (name.toLowerCase() === 'unknown artist' || name.toLowerCase() === 'imported') continue;

    let resolved = name;
    const base = featuredBase(name);
    if (base) {
      resolved = base;
    } else {
      const prefix = collaborationPrefix(name);
      if (prefix && exactKeys.has(artistKey(prefix))) resolved = prefix;
    }

    const key = artistKey(resolved);
    if (!key) continue;
    if (!counts.has(key)) {
      order.push(key);
      names.set(key, resolved);
    } else {
      const existing = names.get(key);
      if (existing && existing.length > resolved.length && resolved.length >= 2) {
        names.set(key, resolved);
      }
    }
    counts.set(key, (counts.get(key) || 0) + 1);
    if (!artwork.has(key) && track.artworkURL) artwork.set(key, track.artworkURL);
  }

  return order
    .map((key) => ({
      id: key,
      name: names.get(key) || key,
      artworkURL: artwork.get(key) || null,
      count: counts.get(key) || 0,
    }))
    .sort((a, b) => {
      if (a.count === b.count) return a.name.localeCompare(b.name, undefined, { sensitivity: 'base' });
      return b.count - a.count;
    });
}

/** Cover gradient palette drawn from the title, as iOS ArtworkView does. */
export function coverSeedHue(seed) {
  let hash = 5381n;
  for (const char of String(seed ?? '')) {
    hash = ((hash * 33n) + BigInt(char.codePointAt(0))) & 0xffffffffffffffffn;
  }
  return Number(hash % 360n) / 360;
}

export function coverGradient(seed) {
  const hue = coverSeedHue(seed) * 360;
  const second = (hue + 0.09 * 360) % 360;
  return {
    from: `hsl(${hue.toFixed(1)} 46% 46%)`,
    to: `hsl(${second.toFixed(1)} 58% 20%)`,
    letter: (String(seed ?? '').trim().slice(0, 1) || 'L').toUpperCase(),
  };
}
