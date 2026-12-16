'use strict';

// Search ranking and cross-catalog merge ported from ios/MOTIF/SearchMerge.swift.

const {
  cleanSearchTitle,
  isJunkVideo,
  matchesQueryWell,
  normalizeSearchText,
  parseArtistAndTitle,
  queryTokens,
  versionTags,
  artistsMatch,
} = require('./searchText.cjs');
const { RecordingProfile, artistNames, isSameRecording } = require('./trackMatching.cjs');

const RANK_DECAY = 5;
const COVERAGE_WEIGHT = 0.55;
const PRECISION_WEIGHT = 0.25;
const POSITION_WEIGHT = 0.2;
const JUNK_FACTOR = 0.5;
const UNASKED_VERSION_FACTOR = 0.7;
const CROSS_PLATFORM_BONUS = 0.1;

function share(tokens, haystack, empty) {
  if (tokens.length === 0) return empty;
  return tokens.filter((token) => haystack.includes(token)).length / tokens.length;
}

function titleTokens(title) {
  const parsed = parseArtistAndTitle(title);
  const base = cleanSearchTitle(parsed.title || title);
  const withoutBrackets = base.replace(/[([{][^)\]}]*[)\]}]+/g, ' ');
  return queryTokens(withoutBrackets).filter((token) => token.length > 1);
}

function hasUnaskedVersion(query, title) {
  const asked = versionTags(query);
  return [...versionTags(title)].some((tag) => !asked.has(tag));
}

function relevance(query, track, rank) {
  const haystack = normalizeSearchText(`${track.title} ${track.artist}`);
  const coverage = share(queryTokens(query), haystack, 1);
  const precision = share(titleTokens(track.title), normalizeSearchText(query), 0);
  const position = 1 / (1 + rank / RANK_DECAY);
  const score = COVERAGE_WEIGHT * coverage + PRECISION_WEIGHT * precision + POSITION_WEIGHT * position;
  const junk = isJunkVideo(track.title, query) ? JUNK_FACTOR : 1;
  const version = hasUnaskedVersion(query, track.title) ? UNASKED_VERSION_FACTOR : 1;
  return score * junk * version;
}

function isRelevant(query, track) {
  return matchesQueryWell(query, track.title, artistNames(track.artist)) && !isJunkVideo(track.title, query);
}

function dedupeRepeatedRecordings(tracks) {
  const kept = [];
  const profiles = [];
  for (const track of tracks) {
    const profile = new RecordingProfile(track.title, artistNames(track.artist), track.duration || 0);
    if (profiles.some((existing) => isSameRecording(existing, track))) continue;
    profiles.push(profile);
    kept.push(track);
  }
  return kept;
}

function isOriginalUpload(hit) {
  const parsed = parseArtistAndTitle(hit.track.title);
  const claimed = [hit.publisherArtist, parsed.artist].filter(Boolean);
  if (claimed.length === 0) return false;
  return claimed.every((artist) => artistsMatch(artist, hit.uploader));
}

function soundCloudHitScore(query, hit, rank) {
  const base = relevance(query, hit.track, rank);
  const origin = isOriginalUpload(hit) ? 1.15 : 1;
  return base * origin + 0.01 * Math.log10(Math.max(0, hit.plays || 0) + 1);
}

function merge(query, youtube, soundCloudHits) {
  if (!soundCloudHits || soundCloudHits.length === 0) return youtube;

  const youtubeScored = youtube.map((track, index) => ({
    track,
    score: relevance(query, track, index),
  }));

  const candidates = soundCloudHits
    .filter((hit) => isRelevant(query, hit.track))
    .map((hit, index) => ({
      track: hit.track,
      score: soundCloudHitScore(query, hit, index),
    }))
    .sort((a, b) => b.score - a.score);

  const extra = [];
  for (const candidate of candidates) {
    const profile = new RecordingProfile(candidate.track.title, artistNames(candidate.track.artist), candidate.track.duration || 0);
    const twin = youtubeScored.findIndex((item) => isSameRecording(profile, item.track));
    if (twin >= 0) {
      youtubeScored[twin].score += CROSS_PLATFORM_BONUS;
      continue;
    }
    if (extra.some((item) => isSameRecording(profile, item.track))) continue;
    extra.push(candidate);
  }

  if (extra.length === 0) return youtubeScored.map((item) => item.track);

  // Highest-scoring YouTube rows first, so an exact official match with the
  // cross-platform bonus is not held back by a lower row earlier in YT's list.
  youtubeScored.sort((a, b) => b.score - a.score);

  const merged = [];
  let left = 0;
  let right = 0;
  while (left < youtubeScored.length || right < extra.length) {
    const takeYoutube = right >= extra.length
      || (left < youtubeScored.length && youtubeScored[left].score >= extra[right].score);
    if (takeYoutube) {
      merged.push(youtubeScored[left].track);
      left += 1;
    } else {
      merged.push(extra[right].track);
      right += 1;
    }
  }
  return merged;
}

module.exports = {
  relevance,
  isRelevant,
  dedupeRepeatedRecordings,
  isOriginalUpload,
  soundCloudHitScore,
  merge,
};
