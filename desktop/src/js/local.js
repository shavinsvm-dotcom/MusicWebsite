// Local preferences, caches and library state. Everything here stays on this
// PC: preferences, cached library, lyrics, local API data and play counts.

export const DEFAULT_PREFS = {
  appearance: 'system',
  canvas: 'gradient',
  automaticLyrics: true,
  volume: 0.9,
  librarySection: 'songs',
  librarySort: 'recentlyAdded',
  verifiedOnly: true,
};

const KEYS = {
  prefs: 'lilt.prefs.v1',
  cache: 'lilt.cache.v1',
  lyrics: 'lilt.lyrics.v1',
  timing: 'lilt.timing.v1',
  searches: 'lilt.searches.v1',
  plays: 'lilt.plays.v1',
};

function memoryStorage() {
  const map = new Map();
  return {
    getItem: (key) => (map.has(key) ? map.get(key) : null),
    setItem: (key, value) => map.set(key, String(value)),
    removeItem: (key) => map.delete(key),
  };
}

export function createLocal(storage) {
  let backend = storage;
  if (!backend) {
    try {
      backend = globalThis.localStorage || memoryStorage();
    } catch {
      backend = memoryStorage();
    }
  }

  function read(key, fallback) {
    try {
      const raw = backend.getItem(key);
      if (!raw) return fallback;
      const parsed = JSON.parse(raw);
      return parsed === null || parsed === undefined ? fallback : parsed;
    } catch {
      return fallback;
    }
  }

  function write(key, value) {
    try {
      backend.setItem(key, JSON.stringify(value));
    } catch {
      // Storage can be full or blocked; the app still runs from memory.
    }
  }

  return {
    getPrefs() {
      return { ...DEFAULT_PREFS, ...read(KEYS.prefs, {}) };
    },
    setPrefs(patch) {
      const next = { ...this.getPrefs(), ...patch };
      write(KEYS.prefs, next);
      return next;
    },

    getCache() {
      return read(KEYS.cache, null);
    },
    setCache(snapshot) {
      write(KEYS.cache, snapshot);
    },

    getLyricsMap() {
      const value = read(KEYS.lyrics, {});
      return value && typeof value === 'object' ? value : {};
    },
    getLyrics(trackId) {
      return this.getLyricsMap()[trackId] || null;
    },
    setLyrics(trackId, entry) {
      const map = this.getLyricsMap();
      map[trackId] = entry;
      write(KEYS.lyrics, map);
    },
    removeLyrics(trackId) {
      const map = this.getLyricsMap();
      delete map[trackId];
      write(KEYS.lyrics, map);
    },

    getTiming(trackId) {
      const map = read(KEYS.timing, {});
      const value = Number(map[trackId]);
      return Number.isFinite(value) ? Math.min(Math.max(value, -5), 5) : 0;
    },
    setTiming(trackId, value) {
      const map = read(KEYS.timing, {});
      const clamped = Math.min(Math.max(Number(value) || 0, -5), 5);
      map[trackId] = clamped;
      write(KEYS.timing, map);
      return clamped;
    },

    getSearches() {
      const list = read(KEYS.searches, []);
      return Array.isArray(list) ? list.filter((item) => typeof item === 'string') : [];
    },
    setSearches(list) {
      write(KEYS.searches, Array.isArray(list) ? list.slice(0, 12) : []);
    },

    getPlays() {
      const map = read(KEYS.plays, {});
      return map && typeof map === 'object' ? map : {};
    },
    bumpPlay(trackId) {
      const map = this.getPlays();
      map[trackId] = (Number(map[trackId]) || 0) + 1;
      write(KEYS.plays, map);
      return map;
    },

    // Local library state for the desktop LocalApi (songs, playlists, recent,
    // progress). Stored under lilt.local.<key>.v1.
    getLocal(key, fallback) {
      return read(`lilt.local.${key}.v1`, fallback);
    },
    setLocal(key, value) {
      write(`lilt.local.${key}.v1`, value);
    },
    removeLocal(key) {
      try {
        backend.removeItem(`lilt.local.${key}.v1`);
      } catch {
        // Ignore.
      }
    },
  };
}
