// Lyrics lookup ported from ios/MOTIF/LyricsService.swift. Lilt API v1 has no
// lyrics endpoint, so the desktop app asks LRCLIB the same way the iOS app does.

import { parseLyrics, parseLyricsFile, parseDocument, plainTextFromLyricsFile } from './lyrics.js';

export const LRCLIB_BASE = 'https://lrclib.net';
export const LRCLIB_USER_AGENT = 'Lilt/1.0 (https://github.com/shavinsvm-dotcom/MusicWebsite)';

export const SYNC_LEVEL = { none: 0, plain: 1, lineSynced: 2, wordSynced: 3 };

export class LyricsServiceError extends Error {
  constructor(message, code) {
    super(message);
    this.name = 'LyricsServiceError';
    this.code = code;
  }
}

const MESSAGES = {
  emptyQuery: 'Enter a song title first.',
  invalidURL: 'Couldn’t build the lyrics search request.',
  invalidResponse: 'The lyrics service returned an unexpected response.',
  rateLimited: 'The lyrics service is busy right now. Try again in a moment.',
  serverUnavailable: 'The lyrics service is temporarily unavailable.',
  requestFailed: 'Couldn’t reach the lyrics service. Check your connection and try again.',
};

export function lyricsText(record) {
  if (!record || record.instrumental === true) return null;
  for (const candidate of [record.syncedLyrics, record.plainLyrics]) {
    if (typeof candidate === 'string' && candidate.trim()) return candidate;
  }
  if (record.lyricsfile) {
    const plain = plainTextFromLyricsFile(record.lyricsfile);
    if (plain && plain.trim()) return plain;
  }
  return null;
}

export function isWordSynced(record) {
  if (!record || record.instrumental === true || !record.lyricsfile) return false;
  if (!String(record.lyricsfile).trim()) return false;
  const document = parseLyricsFile(record.lyricsfile);
  return Boolean(document && document.isWordSynced);
}

export function hasUsableLyrics(record) {
  return Boolean(record) && record.instrumental !== true && (lyricsText(record) !== null || isWordSynced(record));
}

export function isSynced(record) {
  if (!record) return false;
  if (isWordSynced(record)) return true;
  if (record.lyricsfile) {
    const document = parseLyricsFile(record.lyricsfile);
    if (document && document.isSynced) return true;
  }
  return typeof record.syncedLyrics === 'string' && record.syncedLyrics.trim().length > 0;
}

export function recordSyncLevel(record) {
  if (!record) return SYNC_LEVEL.none;
  if (isWordSynced(record)) return SYNC_LEVEL.wordSynced;
  if (isSynced(record)) return SYNC_LEVEL.lineSynced;
  if (lyricsText(record) !== null) return SYNC_LEVEL.plain;
  return SYNC_LEVEL.none;
}

/** Sync level of lyrics already stored on a track/track-like object. */
export function trackSyncLevel(track) {
  let level = SYNC_LEVEL.none;
  if (track?.lyricsFile) {
    const document = parseLyricsFile(track.lyricsFile);
    if (document) {
      if (document.isWordSynced) return SYNC_LEVEL.wordSynced;
      if (document.isSynced) level = SYNC_LEVEL.lineSynced;
    }
  }
  if (track?.lyrics) {
    const document = parseLyrics(String(track.lyrics));
    if (document.isWordSynced) return SYNC_LEVEL.wordSynced;
    if (document.isSynced && level < SYNC_LEVEL.lineSynced) level = SYNC_LEVEL.lineSynced;
    if (level === SYNC_LEVEL.none) level = SYNC_LEVEL.plain;
  }
  return level;
}

function normalize(value) {
  return String(value ?? '')
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter(Boolean)
    .join('');
}

function tokens(value) {
  return String(value ?? '')
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter(Boolean);
}

function usableDuration(value) {
  if (value === null || value === undefined) return null;
  const number = Number(value);
  if (!Number.isFinite(number) || number < 1 || number > 3600) return null;
  return number;
}

function lyricsDocument(record) {
  if (record?.lyricsfile) {
    const document = parseLyricsFile(record.lyricsfile);
    if (document) return document;
  }
  if (record?.syncedLyrics) return parseLyrics(record.syncedLyrics);
  return null;
}

export function matchesTrackMetadata(record, track) {
  const recordTitle = normalize(record.trackName);
  const trackTitle = normalize(track.title);
  if (!recordTitle || !trackTitle) return false;
  if (!(recordTitle === trackTitle || recordTitle.includes(trackTitle) || trackTitle.includes(recordTitle))) {
    return false;
  }
  const recordArtist = normalize(record.artistName);
  const trackArtist = normalize(track.artist);
  if (recordArtist && trackArtist) {
    if (!(recordArtist === trackArtist || recordArtist.includes(trackArtist) || trackArtist.includes(recordArtist))) {
      return false;
    }
  }
  return true;
}

export function hasAlternateVersionMismatch(record, track) {
  const markers = ['live', 'remix', 'acoustic', 'instrumental', 'karaoke', 'cover', 'sped', 'nightcore', 'demo', 'reprise', 'remaster'];
  const recordTokens = new Set(tokens(record.trackName));
  const trackTokens = new Set(tokens(track.title));
  const recordMarkers = markers.filter((marker) => recordTokens.has(marker));
  const trackMarkers = new Set(markers.filter((marker) => trackTokens.has(marker)));
  return recordMarkers.some((marker) => !trackMarkers.has(marker));
}

export function timestampsFit(record, duration) {
  const document = lyricsDocument(record);
  if (!document) return recordSyncLevel(record) < SYNC_LEVEL.lineSynced;
  if (!document.isSynced) return true;

  const timedLines = document.lines.filter((line) => line.timestamp != null);
  if (timedLines.length < 2) return false;
  const first = timedLines[0].timestamp;
  const last = timedLines[timedLines.length - 1].timestamp;

  const introTolerance = Math.max(12, duration * 0.35);
  if (!(first >= -1 && first <= introTolerance && last >= duration * 0.35 && last <= duration + 2)) {
    return false;
  }

  let previousStart = -Infinity;
  for (const line of timedLines) {
    const start = line.timestamp;
    if (!(start >= -1 && start >= previousStart - 0.05)) return false;
    if (line.end != null && (line.end < start - 0.05 || line.end > duration + 2)) return false;

    let previousWordStart = -Infinity;
    for (const word of line.words) {
      if (!(word.start >= -0.5 && word.start <= duration + 2 && word.start >= start - 1.5 && word.start >= previousWordStart - 0.05)) {
        return false;
      }
      if (word.end != null && (word.end < word.start - 0.05 || word.end > duration + 3)) return false;
      previousWordStart = word.start;
    }
    previousStart = start;
  }
  return true;
}

export function isAcceptable(record, track, duration) {
  if (!hasUsableLyrics(record)) return false;
  if (!matchesTrackMetadata(record, track)) return false;
  if (hasAlternateVersionMismatch(record, track)) return false;
  if (duration !== null) {
    const recordDuration = Number(record.duration);
    if (Number.isFinite(recordDuration) && recordDuration >= 1) {
      const tolerance = Math.max(3, Math.min(8, duration * 0.03));
      if (Math.abs(recordDuration - duration) > tolerance) return false;
    }
    if (!timestampsFit(record, duration)) return false;
  }
  return true;
}

export function scoreRecord(record, track, duration) {
  let score = 0;
  const recordTitle = normalize(record.trackName);
  const trackTitle = normalize(track.title);
  if (recordTitle === trackTitle) score += 1000;
  else if (recordTitle.includes(trackTitle) || trackTitle.includes(recordTitle)) score += 250;
  if (normalize(record.artistName) === normalize(track.artist)) score += 400;
  if (record.albumName && normalize(record.albumName) === normalize(track.album)) score += 60;
  if (duration !== null) {
    const recordDuration = Number(record.duration);
    if (Number.isFinite(recordDuration)) score -= Math.abs(recordDuration - duration) * 100;
  }
  const level = recordSyncLevel(record);
  if (level === SYNC_LEVEL.wordSynced) score += 400;
  else if (level === SYNC_LEVEL.lineSynced) score += 80;
  if (duration !== null) {
    const document = lyricsDocument(record);
    const last = document?.lines?.[document.lines.length - 1]?.timestamp;
    if (last != null) {
      const coverage = last / duration;
      if (coverage < 0.45) score -= 30;
      else if (coverage > 0.85) score += 15;
    }
  }
  return score;
}

function best(candidates, track, duration) {
  let winner = null;
  let winnerScore = -Infinity;
  for (const candidate of candidates) {
    const value = scoreRecord(candidate, track, duration);
    if (winner === null || value > winnerScore) {
      winner = candidate;
      winnerScore = value;
    }
  }
  return winner;
}

function createLrclibClient(transport) {
  async function requestJson(url) {
    let response;
    try {
      response = await transport({
        url: url.toString(),
        method: 'GET',
        headers: {
          Accept: 'application/json',
          'User-Agent': LRCLIB_USER_AGENT,
        },
        timeoutMs: 15000,
      });
    } catch {
      throw new LyricsServiceError(MESSAGES.requestFailed, 'requestFailed');
    }
    if (!response || response.status === 0) {
      throw new LyricsServiceError(MESSAGES.requestFailed, 'requestFailed');
    }
    const status = Number(response.status);
    let parsed = null;
    try {
      parsed = response.bodyText ? JSON.parse(response.bodyText) : null;
    } catch {
      parsed = null;
    }
    return { status, parsed };
  }

  async function fetchRecord(path, params) {
    const url = new URL(LRCLIB_BASE + path);
    for (const [name, value] of Object.entries(params)) {
      if (value === undefined || value === null || value === '') continue;
      url.searchParams.set(name, String(value));
    }
    const { status, parsed } = await requestJson(url);
    if (status === 200) {
      if (!parsed || typeof parsed !== 'object') throw new LyricsServiceError(MESSAGES.invalidResponse, 'invalidResponse');
      return parsed;
    }
    if (status === 404) return null;
    if (status === 429) throw new LyricsServiceError(MESSAGES.rateLimited, 'rateLimited');
    if (status >= 500 && status <= 599) throw new LyricsServiceError(MESSAGES.serverUnavailable, 'serverUnavailable');
    throw new LyricsServiceError(MESSAGES.invalidResponse, 'invalidResponse');
  }

  async function fetchRecords(path, params) {
    const url = new URL(LRCLIB_BASE + path);
    for (const [name, value] of Object.entries(params)) {
      if (value === undefined || value === null || value === '') continue;
      url.searchParams.set(name, String(value));
    }
    const { status, parsed } = await requestJson(url);
    if (status === 200) {
      if (!Array.isArray(parsed)) throw new LyricsServiceError(MESSAGES.invalidResponse, 'invalidResponse');
      return parsed;
    }
    if (status === 429) throw new LyricsServiceError(MESSAGES.rateLimited, 'rateLimited');
    if (status >= 500 && status <= 599) throw new LyricsServiceError(MESSAGES.serverUnavailable, 'serverUnavailable');
    throw new LyricsServiceError(MESSAGES.invalidResponse, 'invalidResponse');
  }

  return { fetchRecord, fetchRecords };
}

/** Searches LRCLIB using editable title and artist fields. */
export async function searchLyrics(title, artist, transport) {
  const cleanTitle = String(title ?? '').trim();
  const cleanArtist = String(artist ?? '').trim();
  if (!cleanTitle) throw new LyricsServiceError(MESSAGES.emptyQuery, 'emptyQuery');
  const client = createLrclibClient(transport);

  const params = { track_name: cleanTitle };
  if (cleanArtist) params.artist_name = cleanArtist;
  let results = await client.fetchRecords('/api/search', params);

  if (results.length === 0) {
    const broad = { q: cleanArtist ? `${cleanTitle} ${cleanArtist}` : cleanTitle };
    results = await client.fetchRecords('/api/search', broad);
  }
  return results;
}

/** Finds the best available lyrics record for a track (word-synced preferred). */
export async function findLyrics(track, { audioDuration = null, transport } = {}) {
  const title = String(track?.title ?? '').trim();
  const artist = String(track?.artist ?? '').trim();
  if (!title || !artist) return null;

  const duration = usableDuration(audioDuration) ?? usableDuration(track.duration);
  const client = createLrclibClient(transport);

  const exactParams = { track_name: title, artist_name: artist };
  const album = String(track.album ?? '').trim();
  if (album) exactParams.album_name = album;
  if (duration !== null) exactParams.duration = String(Math.round(duration));

  const candidates = [];
  let exactError = null;

  try {
    const exact = await client.fetchRecord('/api/get', exactParams);
    if (exact && hasUsableLyrics(exact)) {
      if (recordSyncLevel(exact) === SYNC_LEVEL.wordSynced && isAcceptable(exact, track, duration)) {
        return exact;
      }
      candidates.push(exact);
    }
  } catch (error) {
    exactError = error;
  }

  try {
    const found = await searchLyrics(title, artist, transport);
    candidates.push(...found);
  } catch (error) {
    if (candidates.length === 0) throw exactError || error;
  }

  const unique = new Map();
  for (const candidate of candidates.filter(hasUsableLyrics)) {
    const existing = unique.get(candidate.id);
    if (existing && recordSyncLevel(existing) >= recordSyncLevel(candidate)) continue;
    unique.set(candidate.id, candidate);
  }

  const eligible = [...unique.values()].filter((record) => isAcceptable(record, track, duration));
  if (eligible.length === 0) return null;

  const word = best(eligible.filter((record) => recordSyncLevel(record) === SYNC_LEVEL.wordSynced), track, duration);
  if (word) return word;
  const line = best(eligible.filter((record) => recordSyncLevel(record) === SYNC_LEVEL.lineSynced), track, duration);
  if (line) return line;
  return best(eligible, track, duration);
}

/** Convert a LRCLIB record into the fields stored for a track. */
export function recordToStoredLyrics(record, source = 'automatic') {
  return {
    lyrics: lyricsText(record),
    lyricsFile: record.lyricsfile || null,
    source,
    recordId: record.id ?? null,
    syncLevel: recordSyncLevel(record),
    savedAt: new Date().toISOString(),
  };
}

export function storedDocument(entry) {
  if (!entry) return { lines: [], isSynced: false, isWordSynced: false };
  return parseDocument({ lyrics: entry.lyrics, lyricsFile: entry.lyricsFile });
}
