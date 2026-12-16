'use strict';

// Text rules ported from ios/MOTIF/SearchText.swift (Liner's matching layer):
// normalisation, junk stripping, version tags, artist aliases, similarity and
// query ranking. Pure functions, covered by unit tests.

function normalizeWords(value) {
  return String(value ?? '')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
}

function normalizeTrackString(value) {
  const withoutExtension = String(value ?? '').replace(/\.(?:mp3|wav|flac|m4a|aac|ogg)\b/gi, '');
  return normalizeWords(withoutExtension.replace(/ё/g, 'е'));
}

function normalizeSearchText(value) {
  let result = String(value ?? '').toLowerCase();
  result = result.replace(/ё/g, 'е').replace(/!/g, 'i').replace(/\$/g, 's');
  result = result
    .replace(/[()[\]\-–—_‘’"'!?.,:;/\\|#]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  return result;
}

// ---- Junk -------------------------------------------------------------------

const JUNK_PATTERNS = [
  /\.(?:mp3|wav|flac|m4a|aac|ogg)\b/gi,
  /(?:\(|\[|\{)?\s*(?:tgk|tg|t\.me|vk\.com|soundcloud\.com|soundcloud|instagram\.com|instagram|insta|inst|twitter\.com|x\.com)\s*[:/]?\s*[^)\]}]+(?:\)|\]|\})?/gi,
  /@[\w.-]+/gi,
  /(?:\(|\[|\{)?\s*(?:prod(?:uced)?\s+by|beat\s+by|prod\b\.?|beat\b\.?)\s*[:/]?\s*[^)\]}]+(?:\)|\]|\})?/gi,
  /(?:\(|\[|\{)\s*(?:free\s*(?:dl|download)|download(?:\s*link)?|free\s*beat|link\s+in\s+(?:bio|desc(?:ription)?)|out\s+now|stream\s+now|buy\s+now|premiere|exclusive|clip\s+officiel|official\s+video|official\s+audio|official\s+music\s+video|music\s+video|lyric\s+video|visualizer|official\s+visualizer|audio\s+visualizer|og\s+version|og\s+beat|full\s+version|hq|hd|4k)[^)\]}]*[)\]}]/gi,
  /\s*[([{]\s*(?:remaster(?:ed)?(?:\s*\d{4})?|ремастеринг(?:\s*\d{4})?|deluxe(?:\s+edition)?|anniversary(?:\s+edition)?|original\s+mix|album\s+version|single\s+version|ost|soundtrack|из\s+(?:телесериала|фильма|к\/ф)[^)\]}]*)[^)\]}]*[)\]}]/gi,
  /\s*[-–—|]\s*(?:out\s+now|premiere|exclusive|free\s*dl|official\s*video|visualizer|audio|remaster(?:ed)?|ремастеринг|prod\s+by[^\s]+).*$/gi,
  /\*+[^*]+\*+/gi,
  /\(\s*\)|\[\s*\]|\{\s*\}/gi,
];

function stripJunk(value) {
  let result = String(value ?? '');
  for (const pattern of JUNK_PATTERNS) result = result.replace(pattern, '');
  return result.replace(/\s+/g, ' ').trim();
}

const CLEAN_SEARCH_PATTERNS = [
  /[([]\s*(?:official\s+(?:music\s+)?(?:video|audio)|visualizer|lyrics?|audio|hd|4k|mood\s+video|music\s+video|best\s+part)\s*[)\]]/gi,
  /[([]\s*p(?:rod)?(?:\.|uced)?\s+by\s+[^)\]]+[)\]]/gi,
  /\[\s*p\.[^\]]+\]/gi,
  /@\w+/gi,
  /[([]\s*(?:explicit|e|18\+)\s*[)\]]/gi,
];

function cleanSearchTitle(value) {
  let result = String(value ?? '');
  for (const pattern of CLEAN_SEARCH_PATTERNS) result = result.replace(pattern, ' ');
  return result.replace(/\s+/g, ' ').trim();
}

// ---- Versions ---------------------------------------------------------------

const B = '(?<![\\p{L}\\p{N}])';
const E = '(?![\\p{L}\\p{N}])';
const V = (inner) => new RegExp(`${B}(?:${inner})${E}`, 'iu');

const VERSION_PATTERNS = [
  ['remix', V('remix(?:ed)?|ремикс|rmx')],
  ['vip', V('vip|v\\.i\\.p\\.?')],
  ['flip', V('flip|флип')],
  ['bootleg', V('bootleg|бутлег')],
  ['mashup', V('mash\\s*up|мэшап|мешап')],
  ['edit', V('(?:radio|club|extended)?\\s*edit|эдит')],
  ['slowed', V('slowed(?:\\s*(?:\\+|&|and)\\s*reverb)?|слоу')],
  ['reverb', V('reverb|реверб')],
  ['sped_up', V('sp(?:ed|eed)\\s*up|sp(?:ed|eed)up|спид\\s*ап|спидап')],
  ['nightcore', V('nightcore|найткор')],
  ['instrumental', V('instrumental|инструментал|inst\\.?')],
  ['acoustic', V('acoustic|акустика')],
  ['live', V('live(?:\\s+at[^)]+)?|лайв|концерт')],
  ['cover', V('cover|кавер')],
  ['bass_boosted', V('bass\\s*boost(?:ed)?|басс\\s*буст')],
];

function versionTags(value) {
  const tags = new Set();
  const text = String(value ?? '');
  for (const [tag, pattern] of VERSION_PATTERNS) {
    if (pattern.test(text)) tags.add(tag);
  }
  return tags;
}

function compareVersionTags(source, candidate) {
  if (source.size === 0 && candidate.size === 0) return { matches: true, penalty: 0, bonus: 5 };
  if (source.size > 0 && candidate.size > 0) {
    const common = [...source].some((tag) => candidate.has(tag));
    return common ? { matches: true, penalty: 0, bonus: 15 } : { matches: false, penalty: 50, bonus: 0 };
  }
  return { matches: false, penalty: 50, bonus: 0 };
}

function cleanBaseTitle(value) {
  let result = stripJunk(value);
  result = result.replace(/(?:[([{]\s*)?(?<![\p{L}\p{N}])(?:feat\.?|ft\.?|with)\s+[^)\]}]*[)\]}]*/giu, '');
  result = result.replace(/\s*[-–—]\s*(?:mono|stereo|remaster(?:ed)?(?:\s*\d{4})?|ремастеринг|live(?:\s+at[^)]+)?|acoustic|instrumental|radio\s+edit|single\s+version|original\s+mix|album\s+version)\b.*$/gi, '');
  for (const [, pattern] of VERSION_PATTERNS) result = result.replace(new RegExp(pattern.source, 'giu'), '');
  return normalizeTrackString(result);
}

function tokens(value) {
  return new Set(cleanBaseTitle(value).split(/\s+/).filter(Boolean));
}

function overlap(left, right) {
  const a = tokens(left);
  const b = tokens(right);
  if (a.size === 0 || b.size === 0) return 0;
  let common = 0;
  for (const token of a) if (b.has(token)) common += 1;
  const union = new Set([...a, ...b]).size;
  return common / union;
}

// ---- Artist and title -------------------------------------------------------

function titleParts(value) {
  return String(value ?? '')
    .split(/[-–—:|~]/)
    .map((part) => part.trim())
    .filter(Boolean);
}

function cleanParsedArtistAndTitle(rawTitle) {
  const cleaned = stripJunk(rawTitle);
  const parts = titleParts(cleaned);
  if (parts.length >= 3 && parts[1].length >= 2 && parts[2]) {
    return { artist: parts[1], title: parts.slice(2).join(' - ') };
  }
  if (parts.length === 2 && parts[0].length >= 2 && parts[1] && /\p{L}/u.test(parts[0])) {
    return { artist: parts[0], title: parts[1] };
  }
  return { artist: null, title: cleaned };
}

function parseArtistAndTitle(value) {
  return cleanParsedArtistAndTitle(value);
}

function cleanSoundCloudMetadata(rawTitle, uploaderArtist = null) {
  const parsed = cleanParsedArtistAndTitle(rawTitle);
  const tags = versionTags(rawTitle);
  const cleanedTitle = stripJunk(parsed.title);
  const artist = String(parsed.artist ?? uploaderArtist ?? '').trim();
  const query = artist && !cleanedTitle.toLowerCase().startsWith(artist.toLowerCase())
    ? `${artist} ${cleanedTitle}`
    : cleanedTitle;
  return {
    artist,
    title: cleanedTitle,
    cleanTitle: cleanBaseTitle(cleanedTitle),
    versionTags: tags,
    searchQuery: query.replace(/\s+/g, ' ').trim(),
  };
}

function matches(pattern, value) {
  return pattern.test(value);
}

// ---- Phonetics and aliases --------------------------------------------------

const CYRILLIC_TO_LATIN = {
  а: 'a', б: 'b', в: 'v', г: 'g', д: 'd', е: 'e', ё: 'e', ж: 'zh', з: 'z', и: 'i', й: 'y',
  к: 'k', л: 'l', м: 'm', н: 'n', о: 'o', п: 'p', р: 'r', с: 's', т: 't', у: 'u', ф: 'f', х: 'h',
  ц: 'ts', ч: 'ch', ш: 'sh', щ: 'shch', ъ: '', ы: 'y', ь: '', э: 'e', ю: 'yu', я: 'ya',
  є: 'ye', і: 'i', ї: 'yi', ґ: 'g',
};

function toPhoneticLatin(value) {
  let result = '';
  for (const character of String(value ?? '').toLowerCase()) {
    result += Object.prototype.hasOwnProperty.call(CYRILLIC_TO_LATIN, character)
      ? CYRILLIC_TO_LATIN[character]
      : character;
  }
  result = result
    .replace(/kh/g, 'h')
    .replace(/y/g, 'i')
    .replace(/j/g, 'i')
    .replace(/w/g, 'v')
    .replace(/ph/g, 'f')
    .replace(/oo/g, 'u')
    .replace(/ee/g, 'i')
    .replace(/z/g, 's')
    .replace(/e\b/g, '');
  return normalizeWords(result);
}

const KNOWN_ARTIST_ALIASES = [
  ['в цой', 'виктор цой', 'цой', 'кино'],
  ['горшок', 'михаил горшенев', 'князь', 'андрей князев', 'киш', 'король и шут'],
  ['лсп', 'lsp'],
  ['пошлая молли', 'poshlaya molly'],
  ['xxxmanera', 'хххманера'],
  ['og buda', 'ог буда'],
  ['scally milano', 'скалли милано'],
  ['uglystephan', 'аглистефан'],
  ['три дня дождя', 'three days of rain'],
  ['miyagi', 'мияги', 'эндшпиль', 'endspiel', 'andy panda', 'энди панда', 'hajime'],
  ['скриптонит', 'scriptonite', 'gruppa skryptonite'],
  ['pharaoh', 'фараон'],
  ['boulevard depo', 'бульвар депо'],
  ['saluki', 'салуки'],
  ['markul', 'маркул'],
  ['oxxxymiron', 'оксимирон'],
  ['noize mc', 'нойз мс'],
  ['валентин стрыкало', 'юрий каплан', 'стрыкало'],
  ['serebro', 'серебро'],
  ['tatu', 't a t u', 'тату'],
  ['macan', 'макан'],
  ['kizaru', 'кизару'],
  ['big baby tape', 'биг бейби тейп', 'bbtape'],
  ['егор крид', 'egor kreed'],
  ['morgenshtern', 'моргенштерн'],
  ['mc doni', 'doni', 'дони'],
  ['не будите спящих', 'ne budite spyashchikh'],
  ['дискотека авария', 'diskoteka avariya'],
].map((group) => new Set(group.map((name) => normalizeTrackString(name))));

function containsEither(left, right, minimum) {
  return left.length >= minimum && right.length >= minimum && (left.includes(right) || right.includes(left));
}

function artistsMatch(sourceArtist, candidateArtist) {
  if (!sourceArtist || !candidateArtist) return false;
  const source = normalizeTrackString(sourceArtist);
  const candidate = normalizeTrackString(candidateArtist);
  if (source && source === candidate) return true;

  const sourceCompact = source.replace(/ /g, '');
  const candidateCompact = candidate.replace(/ /g, '');
  if (sourceCompact && sourceCompact === candidateCompact) return true;

  if (KNOWN_ARTIST_ALIASES.some((group) => group.has(source) && group.has(candidate))) return true;
  if (containsEither(sourceCompact, candidateCompact, 3)) return true;

  const sourcePhonetic = toPhoneticLatin(sourceArtist);
  const candidatePhonetic = toPhoneticLatin(candidateArtist);
  if (sourcePhonetic && sourcePhonetic === candidatePhonetic) return true;
  return containsEither(sourcePhonetic, candidatePhonetic, 4);
}

// ---- Similarity -------------------------------------------------------------

function levenshtein(left, right) {
  const a = Array.from(left);
  const b = Array.from(right);
  if (a.length === b.length && a.every((char, index) => char === b[index])) return 0;
  if (a.length === 0) return b.length;
  if (b.length === 0) return a.length;

  let previous = Array.from({ length: b.length + 1 }, (_, index) => index);
  let current = new Array(b.length + 1).fill(0);
  for (let i = 0; i < a.length; i++) {
    current[0] = i + 1;
    for (let j = 0; j < b.length; j++) {
      const cost = a[i] === b[j] ? 0 : 1;
      current[j + 1] = Math.min(current[j] + 1, previous[j + 1] + 1, previous[j] + cost);
    }
    [previous, current] = [current, previous];
  }
  return previous[b.length];
}

function tokenSortRatio(left, right) {
  const a = normalizeTrackString(left);
  const b = normalizeTrackString(right);
  if (!a || !b) return 0;
  if (a === b) return 100;
  const sortedA = a.split(' ').filter(Boolean).sort().join(' ');
  const sortedB = b.split(' ').filter(Boolean).sort().join(' ');
  if (sortedA === sortedB) return 100;
  const distance = levenshtein(sortedA, sortedB);
  const maxLength = Math.max(Array.from(sortedA).length, Array.from(sortedB).length);
  return Math.max(0, Math.trunc((1 - distance / maxLength) * 100));
}

function tokenSetRatio(left, right) {
  const a = normalizeTrackString(left);
  const b = normalizeTrackString(right);
  if (!a || !b) return 0;
  if (a === b) return 100;
  const setA = new Set(a.split(' ').filter(Boolean));
  const setB = new Set(b.split(' ').filter(Boolean));
  const intersection = [...setA].filter((token) => setB.has(token));
  if (intersection.length === 0) return 0;
  if (setA.size === setB.size && intersection.length === setA.size) return 100;
  const minTokens = Math.min(setA.size, setB.size);
  const maxTokens = Math.max(setA.size, setB.size);
  let ratio = Math.trunc((2 * intersection.length / (setA.size + setB.size)) * 100);
  if (intersection.length === minTokens) {
    if (minTokens >= 2) {
      ratio = Math.max(ratio, Math.trunc((minTokens / maxTokens) * 35 + 55));
    } else if (minTokens === 1 && Array.from(intersection[0]).length >= 5 && minTokens / maxTokens >= 0.5) {
      ratio = Math.max(ratio, 72);
    }
  }
  return ratio;
}

// ---- Counts -----------------------------------------------------------------

const PLAY_COUNT_PATTERN = /^([\d][\d,]*(?:\.\d+)?)\s*(k|m|b|thousand|million|billion)?\s+(?:plays?|views?)$/i;

function parsePlayCount(text) {
  const trimmed = String(text ?? '').trim();
  const match = PLAY_COUNT_PATTERN.exec(trimmed);
  if (!match) return null;
  const value = Number(match[1].replace(/,/g, ''));
  if (!Number.isFinite(value)) return null;
  let multiplier = 1;
  const unit = (match[2] || '').toLowerCase();
  if (unit === 'k' || unit === 'thousand') multiplier = 1000;
  else if (unit === 'm' || unit === 'million') multiplier = 1_000_000;
  else if (unit === 'b' || unit === 'billion') multiplier = 1_000_000_000;
  return Math.round(value * multiplier);
}

function isPlayCountText(text) {
  return parsePlayCount(text) !== null;
}

function compactCount(value) {
  const rounded = Math.round(value * 10) / 10;
  if (rounded === Math.round(rounded)) return String(Math.trunc(rounded));
  return rounded.toFixed(1);
}

function abbreviatedCount(value) {
  const amount = Math.abs(Number(value) || 0);
  const sign = value < 0 ? '-' : '';
  if (amount >= 1_000_000_000) return `${sign}${compactCount(amount / 1_000_000_000)}B`;
  if (amount >= 1_000_000) return `${sign}${compactCount(amount / 1_000_000)}M`;
  if (amount >= 1_000) return `${sign}${compactCount(amount / 1_000)}K`;
  return String(value);
}

function abbreviatingCounts(text) {
  return String(text ?? '').replace(/(\d[\d,]*)\s*(followers|monthly listeners|subscribers)/gi, (whole, digits, unit) => {
    const value = Number(digits.replace(/,/g, ''));
    if (!Number.isFinite(value)) return whole;
    return `${abbreviatedCount(value)} ${unit}`;
  });
}

function parseMonthlyListenersCount(value) {
  if (value === null || value === undefined) return null;
  const compact = String(value).replace(/[\s\u00a0\u202f]/g, '');
  const match = /([\d.,]+)\s*(k|m|b|thousand|million|billion|тыс|млн|млрд|mln|bln)?/i.exec(compact);
  if (!match) return null;
  let raw = match[1];
  if (raw.includes(',') && raw.includes('.')) raw = raw.replace(/,/g, '');
  else raw = raw.replace(/,/g, '.');
  const amount = Number(raw);
  if (!Number.isFinite(amount)) return null;
  let multiplier = 1;
  const unit = (match[2] || '').toLowerCase();
  if (['k', 'thousand', 'тыс'].includes(unit)) multiplier = 1000;
  else if (['m', 'million', 'mln', 'млн'].includes(unit)) multiplier = 1_000_000;
  else if (['b', 'billion', 'bln', 'млрд'].includes(unit)) multiplier = 1_000_000_000;
  return Math.round(amount * multiplier);
}

function isVerifiedArtist(monthlyListeners) {
  const count = parseMonthlyListenersCount(monthlyListeners);
  return count !== null && count >= 50_000;
}

// ---- Query ranking ----------------------------------------------------------

const STOP_WORDS = new Set([
  'the', 'a', 'an', 'of', 'in', 'on', 'to', 'and', 'or', 'feat', 'ft',
  'official', 'audio', 'video', 'music', 'lyrics', 'и', 'в', 'на', 'с',
  'со', 'к', 'по', 'о', 'об', 'из', 'клип', 'трек', 'песня',
]);

const JUNK_PHRASES = [
  'reaction', 'reacts', 'reacting', 'first time hearing',
  'first time listening', 'first time reacting', 'tutorial',
  'how to play', 'guitar lesson', 'bass lesson', 'drum lesson',
  'piano tutorial', 'sheet music', 'synthesia', 'guitar tab', 'bass tab',
  'drum tab', 'drum cover', 'guitar cover', 'bass cover', 'fingerstyle',
  'choreography', 'dance cover', 'dance practice', 'dance video',
  'unboxing', 'review', 'podcast', 'interview', 'full episode',
  '1 hour loop', '10 hours', '1 hour version', 'top 10', 'top 20',
  'top 50', 'all songs compilation', 'playlist', 'full album',
  'album stream', 'greatest hits', 'discography', 'реакция', 'реакции',
  'реакцию', 'реагирует', 'разбор', 'как играть', 'ноты', 'обучение',
  'гитарный кавер', 'бас кавер', 'барабанный кавер', 'интервью',
  'подкаст', 'обзор', 'плейлист', 'полный альбом', 'дискография',
  'все песни',
];

const MOD_WORDS = [
  'nightcore', 'slowed', 'reverb', 'sped up', 'speed up', 'bass boosted',
  '8d audio', 'замедленная', 'замедленный', 'реверб',
];

function queryTokens(query) {
  return normalizeSearchText(query).split(' ').filter((token) => token && !STOP_WORDS.has(token));
}

function isJunkVideo(title, query) {
  const normalizedTitle = normalizeSearchText(title);
  const normalizedQuery = normalizeSearchText(query);
  for (const phrase of JUNK_PHRASES) {
    if (normalizedTitle.includes(phrase) && !normalizedQuery.includes(phrase)) return true;
  }
  const userWantsMod = MOD_WORDS.some((word) => normalizedQuery.includes(word));
  return !userWantsMod && MOD_WORDS.some((word) => normalizedTitle.includes(word));
}

function matchesQueryWell(query, title, artists = []) {
  const queryWords = queryTokens(query);
  if (queryWords.length === 0) return true;
  const combined = normalizeSearchText([title, ...artists].join(' '));
  const matched = queryWords.filter((token) => combined.includes(token)).length;
  const threshold = queryWords.length <= 2 ? queryWords.length : Math.ceil(queryWords.length * 0.75);
  return matched >= threshold;
}

module.exports = {
  normalizeWords,
  normalizeTrackString,
  normalizeSearchText,
  stripJunk,
  cleanSearchTitle,
  cleanBaseTitle,
  tokens,
  overlap,
  versionTags,
  versionPatterns: VERSION_PATTERNS,
  compareVersionTags,
  titleParts,
  parseArtistAndTitle,
  cleanParsedArtistAndTitle,
  cleanSoundCloudMetadata,
  matches,
  toPhoneticLatin,
  artistsMatch,
  levenshtein,
  tokenSortRatio,
  tokenSetRatio,
  parsePlayCount,
  isPlayCountText,
  abbreviatedCount,
  abbreviatingCounts,
  parseMonthlyListenersCount,
  isVerifiedArtist,
  queryTokens,
  isJunkVideo,
  matchesQueryWell,
};
