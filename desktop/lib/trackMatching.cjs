'use strict';

// Recording matcher ported from ios/MOTIF/TrackMatching.swift (Liner's
// sourceProfile + rank + acceptance thresholds).

const {
  artistsMatch,
  cleanBaseTitle,
  cleanSoundCloudMetadata,
  normalizeTrackString,
  parseArtistAndTitle,
  stripJunk,
  titleParts,
  toPhoneticLatin,
  tokenSortRatio,
  tokenSetRatio,
  versionTags,
  compareVersionTags,
} = require('./searchText.cjs');

const DISQUALIFIED_DELTA = 15;

function artistNames(value) {
  const names = [];
  const folded = String(value ?? '').replace(/\s+(?:feat\.?|ft\.?|with)\s+/gi, ',');
  for (const part of folded.split(/[&,/]/)) {
    const trimmed = part.trim();
    if (trimmed && !names.some((name) => name.toLowerCase() === trimmed.toLowerCase())) {
      names.push(trimmed);
    }
  }
  return names;
}

class RecordingProfile {
  constructor(title, artists = [], duration = 0) {
    const meta = cleanSoundCloudMetadata(title, artists[0]);
    const all = artists.filter((name) => String(name ?? '').trim().length > 0);
    if (meta.artist && !all.some((name) => artistsMatch(name, meta.artist))) {
      all.push(meta.artist);
    }

    const parsed = parseArtistAndTitle(title);
    const parts = titleParts(stripJunk(title));
    const twoParts = parts.length === 2 && parts[0].length >= 2 && parts[1].length > 0;

    this.title = title;
    this.meta = meta;
    this.baseTitle = cleanBaseTitle(parsed.title || title);
    this.fullClean = cleanBaseTitle(title);
    this.versionTags = meta.versionTags;
    this.artists = all;
    this.primaryArtist = all[0] || '';
    this.hasTwoParts = twoParts;
    this.part0Clean = twoParts ? cleanBaseTitle(parts[0]) : '';
    this.part1Clean = twoParts ? cleanBaseTitle(parts[1]) : '';
    this.duration = Number(duration) || 0;
  }
}

function bestRatio(left, right) {
  return Math.max(tokenSortRatio(left, right), tokenSetRatio(left, right));
}

function isNearSubstring(left, right) {
  const minimum = Math.min(Array.from(left).length, Array.from(right).length);
  const maximum = Math.max(Array.from(left).length, Array.from(right).length);
  if (maximum === 0) return false;
  return minimum >= 4 && minimum / maximum >= 0.7 && (left.includes(right) || right.includes(left));
}

function artistScore(profile, candidateArtists) {
  const primary = candidateArtists[0] || '';
  const direct = artistsMatch(profile.primaryArtist, primary)
    || (profile.meta.artist && candidateArtists.some((name) => artistsMatch(profile.meta.artist, name)))
    || profile.artists.some((source) => candidateArtists.some((name) => artistsMatch(source, name)));
  const inTitle = candidateArtists.some((artist) => {
    const normalized = normalizeTrackString(artist);
    if (Array.from(normalized).length < 3) return false;
    return profile.fullClean.includes(normalized)
      || toPhoneticLatin(profile.title).includes(toPhoneticLatin(artist));
  });
  if (direct || inTitle) return { exact: true, ratio: 100 };

  let ratio = 0;
  for (const source of profile.artists) {
    for (const candidate of candidateArtists) {
      ratio = Math.max(ratio, bestRatio(source, candidate));
      ratio = Math.max(ratio, tokenSortRatio(toPhoneticLatin(source), toPhoneticLatin(candidate)));
    }
  }
  return { exact: ratio >= 85, ratio };
}

function titleRatio(profile, candidateBaseTitle, candidateFullClean) {
  let ratio = Math.max(
    bestRatio(profile.baseTitle, candidateBaseTitle),
    bestRatio(profile.fullClean, candidateFullClean),
    bestRatio(profile.baseTitle, candidateFullClean),
    bestRatio(profile.fullClean, candidateBaseTitle),
  );
  if (isNearSubstring(profile.baseTitle, candidateBaseTitle) || isNearSubstring(profile.fullClean, candidateFullClean)) {
    ratio = Math.max(ratio, 92);
  }
  const phonetic = bestRatio(toPhoneticLatin(profile.baseTitle), toPhoneticLatin(candidateBaseTitle));
  return Math.max(ratio, phonetic);
}

function invertedMatch(profile, candidateBaseTitle, candidateArtists) {
  if (!profile.hasTwoParts) return null;
  const title = bestRatio(profile.part0Clean, candidateBaseTitle);
  const artist = candidateArtists.length > 0
    ? Math.max(...candidateArtists.map((name) => bestRatio(profile.part1Clean, cleanBaseTitle(name))))
    : 0;
  return title >= 85 && artist >= 85 ? { title, artist } : null;
}

function rank(profile, candidate) {
  const parsed = parseArtistAndTitle(candidate.title);
  const baseTitle = cleanBaseTitle(parsed.title || candidate.title);
  const fullClean = cleanBaseTitle(candidate.title);
  const versions = compareVersionTags(profile.versionTags, versionTags(candidate.title));

  const candidateArtists = artistNames(candidate.artist);
  if (parsed.artist && !candidateArtists.some((name) => artistsMatch(name, parsed.artist))) {
    candidateArtists.push(parsed.artist);
  }
  const primaryArtist = candidateArtists[0] || '';

  let title = titleRatio(profile, baseTitle, fullClean);
  let artist = artistScore(profile, candidateArtists);

  const inverted = invertedMatch(profile, baseTitle, candidateArtists);
  if (inverted) {
    title = Math.max(title, inverted.title);
    artist = { exact: true, ratio: Math.max(artist.ratio, inverted.artist) };
  }

  const delta = profile.duration > 0 && candidate.duration > 0
    ? Math.abs(profile.duration - candidate.duration)
    : null;

  let raw = Math.round(45 * title / 100) + Math.round(30 * artist.ratio / 100);
  if (delta !== null) {
    if (delta <= 3) raw += 30;
    else if (delta <= 5) raw += 22;
    else if (delta <= 8) raw += 12;
    else if (delta <= 12) raw += 2;
    else if (delta <= DISQUALIFIED_DELTA) raw -= 20;
    else raw -= 100;
  } else {
    raw += 10;
  }
  raw += versions.bonus;
  raw -= versions.penalty;

  return {
    track: candidate,
    score: Math.max(0, Math.min(100, raw)),
    delta,
    isDisqualified: (delta ?? 0) > DISQUALIFIED_DELTA,
    titleExact: title >= 90,
    bestTitleRatio: title,
    artistExact: artist.exact,
    bestArtistRatio: artist.ratio,
    titleClean: baseTitle,
    primaryArtist,
    versionMatches: versions.matches,
  };
}

function isConfirmed(ranked) {
  if (ranked.isDisqualified || !ranked.versionMatches) return false;
  if (ranked.delta !== null) {
    if (ranked.artistExact && ranked.bestTitleRatio >= 85) return ranked.delta <= 10;
    return ranked.bestTitleRatio >= 92
      && Array.from(ranked.titleClean).length >= 4
      && ranked.delta <= 2;
  }
  return ranked.artistExact && ranked.bestTitleRatio >= 90;
}

function isSameRecording(profile, candidate) {
  return isConfirmed(rank(profile, candidate));
}

function isAmbiguous(best, second) {
  if (!second || second.isDisqualified || best.score - second.score >= 10) return false;
  const bestDelta = best.delta ?? Infinity;
  const secondDelta = second.delta ?? Infinity;
  const duplicate = best.titleClean === second.titleClean
    && artistsMatch(best.primaryArtist, second.primaryArtist)
    && bestDelta <= 3
    && secondDelta <= 3;
  const clearWinner = best.score >= 75 && best.versionMatches && best.artistExact && bestDelta <= 4;
  return !duplicate && !clearWinner && (!best.titleExact || !best.versionMatches);
}

function acceptedScore(best) {
  const within = (limit) => (best.delta ?? 0) <= limit;
  if (best.bestTitleRatio >= 85 && best.artistExact && best.versionMatches && within(10)) {
    return Math.max(best.score, 95);
  }
  if (best.bestTitleRatio >= 88 && Array.from(best.titleClean).length >= 4 && best.delta !== null && within(3) && best.versionMatches) {
    return Math.max(best.score, 88);
  }
  if (best.artistExact && within(4) && best.bestTitleRatio >= 70 && best.versionMatches) {
    return Math.max(best.score, 85);
  }
  if (best.score >= 75 && best.bestTitleRatio >= 75 && (best.artistExact || best.bestArtistRatio >= 70) && best.versionMatches && within(8)) {
    return best.score;
  }
  return null;
}

function evaluate(profile, candidates) {
  const ranked = candidates
    .map((candidate) => rank(profile, candidate))
    .sort((a, b) => b.score - a.score);
  if (ranked.length === 0) return { status: 'rejected', reason: 'no_catalog_candidates', best: null };
  const best = ranked[0];
  if (best.isDisqualified) return { status: 'rejected', reason: 'duration_mismatch', best };
  if (isAmbiguous(best, ranked[1])) return { status: 'rejected', reason: 'ambiguous_match', best };
  const score = acceptedScore(best);
  if (score === null) return { status: 'rejected', reason: 'low_confidence_match', best };
  return { status: 'match', track: best.track, score };
}

function trackKey(track) {
  return track.providerTrackID || track.trackId || track.id || `${track.title}|${track.artist}`;
}

/**
 * Searches the catalog for a confident match of a recording. `search` returns
 * a list of tracks for a query. Mirrors TrackMatching.findCatalogMatch.
 */
async function findCatalogMatch({ title, artist = '', duration = 0, search }) {
  if (typeof search !== 'function') return null;
  const cleanTitle = String(title ?? '').trim();
  const cleanArtist = String(artist ?? '').trim();
  if (!cleanTitle) return null;

  const profile = new RecordingProfile(
    [cleanArtist, cleanTitle].filter(Boolean).join(' '),
    cleanArtist ? [cleanArtist] : [],
    duration,
  );
  const meta = cleanSoundCloudMetadata(cleanTitle, cleanArtist);
  let candidates = [];
  let decision = { status: 'rejected', reason: 'no_catalog_candidates', best: null };

  async function runSearch(query) {
    if (!query) return [];
    try {
      const tracks = await search(query);
      return Array.isArray(tracks) ? tracks.filter((track) => track && track.title) : [];
    } catch {
      return [];
    }
  }

  candidates = await runSearch(meta.searchQuery);
  decision = evaluate(profile, candidates);

  async function attempt(query) {
    const extra = await runSearch(query);
    if (extra.length === 0) return;
    const seen = new Set(candidates.map(trackKey));
    for (const track of extra) {
      const key = trackKey(track);
      if (seen.has(key)) continue;
      seen.add(key);
      candidates.push(track);
    }
    const next = evaluate(profile, candidates);
    if (next.status === 'match' || (next.status === 'rejected' && next.best === null)) {
      decision = next;
    }
  }

  if (decision.status === 'match') {
    if (decision.score < 75) await attempt(meta.searchQuery);
  } else {
    await attempt(meta.searchQuery);
    if (meta.title.length > 3 && meta.title !== meta.searchQuery) await attempt(meta.title);
  }
  return decision.status === 'match' ? decision.track : null;
}

module.exports = {
  DISQUALIFIED_DELTA,
  RecordingProfile,
  artistNames,
  artistScore,
  titleRatio,
  invertedMatch,
  rank,
  isSameRecording,
  evaluate,
  findCatalogMatch,
};
