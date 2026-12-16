// Lyric parsing ported from ios/MOTIF/LyricsView.swift (LRC with word tags) and
// ios/MOTIF/LyricsFileParser.swift (LRCLIB Lyricsfile YAML).

const LINE_TIMESTAMP = /\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]/g;
const WORD_TIMESTAMP = /<(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?>/g;

function parseTimestampParts(minutes, seconds, fraction) {
  let value = Number(minutes) * 60 + Number(seconds);
  if (fraction !== undefined && fraction !== null && fraction !== '') {
    value += Number(`0.${fraction}`);
  }
  return value;
}

function makeWords(text) {
  WORD_TIMESTAMP.lastIndex = 0;
  const matches = [];
  let match;
  while ((match = WORD_TIMESTAMP.exec(text)) !== null) {
    matches.push({
      start: parseTimestampParts(match[1], match[2], match[3]),
      index: match.index,
      length: match[0].length,
    });
  }
  if (matches.length === 0) {
    return { text: text.trim(), words: [] };
  }

  const parsed = [];
  for (let i = 0; i < matches.length; i++) {
    const current = matches[i];
    const segmentStart = current.index + current.length;
    const segmentEnd = i + 1 < matches.length ? matches[i + 1].index : text.length;
    if (segmentStart > segmentEnd) continue;
    const segment = text.slice(segmentStart, segmentEnd);
    if (segment.trim() === '') {
      // A trailing empty word tag gives the preceding word an explicit end.
      if (parsed.length > 0) parsed[parsed.length - 1].end = current.start;
      continue;
    }
    parsed.push({ start: current.start, text: segment, end: null });
  }

  if (parsed.length === 0) {
    return { text: text.trim(), words: [] };
  }

  const words = parsed.map((word, index) => ({
    id: index,
    text: word.text,
    start: word.start,
    end: word.end,
  }));
  for (let i = 0; i < words.length; i++) {
    if (words[i].end == null && i + 1 < words.length) {
      words[i].end = words[i + 1].start;
    }
  }
  const joined = words.map((word) => word.text).join('').trim();
  return { text: joined, words };
}

/** Parses [mm:ss.xx] lines and <mm:ss.xx> word tags. */
export function parseLyrics(raw) {
  const normalized = String(raw ?? '').replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const rawLines = normalized.split('\n');
  const timed = [];
  const plain = [];
  let nextId = 0;

  for (const rawLine of rawLines) {
    const line = rawLine.trim();
    if (!line) {
      if (plain.length > 0) plain.push('');
      continue;
    }

    LINE_TIMESTAMP.lastIndex = 0;
    const lineMatches = [];
    let match;
    while ((match = LINE_TIMESTAMP.exec(line)) !== null) {
      lineMatches.push({
        start: parseTimestampParts(match[1], match[2], match[3]),
      });
    }

    if (lineMatches.length === 0) {
      if (!line.startsWith('[')) plain.push(line);
      continue;
    }

    const text = line.replace(LINE_TIMESTAMP, '').trim();
    if (!text) continue;
    const parsedWords = makeWords(text);

    for (const item of lineMatches) {
      timed.push({
        id: nextId++,
        timestamp: item.start,
        end: null,
        text: parsedWords.text || text,
        words: parsedWords.words.map((word) => ({ ...word })),
      });
    }
  }

  if (timed.length > 0) {
    timed.sort((a, b) => (a.timestamp ?? 0) - (b.timestamp ?? 0));
    for (let i = 0; i < timed.length; i++) {
      const nextStart = i + 1 < timed.length ? timed[i + 1].timestamp : null;
      timed[i].end = nextStart;
      for (const word of timed[i].words) {
        if (word.end == null) word.end = nextStart ?? (word.start + 0.4);
      }
    }
    return {
      lines: timed,
      isSynced: true,
      isWordSynced: timed.some((line) => line.words.length > 0),
    };
  }

  while (plain.length > 0 && plain[0] === '') plain.shift();
  while (plain.length > 0 && plain[plain.length - 1] === '') plain.pop();
  return {
    lines: plain.map((text, index) => ({ id: index, timestamp: null, end: null, text, words: [] })),
    isSynced: false,
    isWordSynced: false,
  };
}

// ---------------------------------------------------------------------------
// Lyricsfile YAML (small, forgiving YAML subset: maps, sequences, scalars,
// quoted strings and literal blocks).

function indentOf(line) {
  let count = 0;
  for (const char of line) {
    if (char === ' ') count += 1;
    else if (char === '\t') count += 2;
    else break;
  }
  return count;
}

function stripComment(text) {
  let quote = null;
  for (let i = 0; i < text.length; i++) {
    const char = text[i];
    if (quote) {
      if (char === quote && text[i - 1] !== '\\') quote = null;
      continue;
    }
    if (char === '"' || char === "'") {
      quote = char;
    } else if (char === '#' && (i === 0 || /\s/.test(text[i - 1]))) {
      return text.slice(0, i).trimEnd();
    }
  }
  return text.trimEnd();
}

function splitKey(text) {
  let quote = null;
  for (let i = 0; i < text.length; i++) {
    const char = text[i];
    if (quote) {
      if (char === quote && text[i - 1] !== '\\') quote = null;
      continue;
    }
    if (char === '"' || char === "'") {
      quote = char;
      continue;
    }
    if (char === ':' && (i === text.length - 1 || /\s/.test(text[i + 1]))) {
      let key = text.slice(0, i).trim();
      if ((key.startsWith('"') && key.endsWith('"')) || (key.startsWith("'") && key.endsWith("'"))) {
        key = key.slice(1, -1);
      }
      return { key, rest: text.slice(i + 1).trim() };
    }
  }
  return null;
}

function parseYamlScalar(text) {
  const value = text.trim();
  if (!value) return '';
  if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
    try {
      return JSON.parse(value);
    } catch {
      return value.slice(1, -1);
    }
  }
  if (value.startsWith("'") && value.endsWith("'") && value.length >= 2) {
    return value.slice(1, -1).replace(/''/g, "'");
  }
  if (value === 'null' || value === '~') return null;
  if (value === 'true') return true;
  if (value === 'false') return false;
  if (/^-?\d+(\.\d+)?$/.test(value)) return Number(value);
  return value;
}

function isLiteralMarker(value) {
  return /^[|>][+-]?$/.test(value.trim());
}

export function parseYamlLite(raw) {
  const lines = String(raw ?? '').replace(/\r\n?/g, '\n').split('\n');
  let index = 0;

  const isBlank = (line) => {
    const trimmed = line.trim();
    return trimmed === '' || trimmed.startsWith('#');
  };

  function skipBlank() {
    while (index < lines.length && isBlank(lines[index])) index += 1;
  }

  function readLiteral(parentIndent, folded) {
    const collected = [];
    let blockIndent = null;
    while (index < lines.length) {
      const line = lines[index];
      if (line.trim() === '') {
        collected.push('');
        index += 1;
        continue;
      }
      const indent = indentOf(line);
      if (indent <= parentIndent) break;
      if (blockIndent === null) blockIndent = indent;
      collected.push(line.slice(Math.min(blockIndent, line.length)));
      index += 1;
    }
    while (collected.length > 0 && collected[collected.length - 1] === '') collected.pop();
    if (folded) {
      return collected.map((line) => line.trim()).join(' ').trim();
    }
    return collected.join('\n');
  }

  function parseBlock(minIndent) {
    skipBlank();
    if (index >= lines.length) return null;
    const line = lines[index];
    const indent = indentOf(line);
    if (indent < minIndent) return null;
    const text = line.trim();
    if (text === '-' || text.startsWith('- ')) return parseSequence(indent);
    if (splitKey(text)) return parseMapping(indent, null);
    index += 1;
    return parseYamlScalar(stripComment(text));
  }

  function parseSequence(seqIndent) {
    const result = [];
    while (index < lines.length) {
      skipBlank();
      if (index >= lines.length) break;
      const line = lines[index];
      const indent = indentOf(line);
      const text = line.trim();
      if (indent < seqIndent) break;
      if (indent > seqIndent) break;
      if (!(text === '-' || text.startsWith('- '))) break;
      index += 1;
      const rest = text === '-' ? '' : text.slice(1).trimStart();
      if (rest === '') {
        skipBlank();
        if (index < lines.length && indentOf(lines[index]) > seqIndent) {
          result.push(parseBlock(indentOf(lines[index])));
        } else {
          result.push(null);
        }
      } else if (splitKey(rest)) {
        result.push(parseMapping(seqIndent + 1, rest));
      } else if (isLiteralMarker(rest)) {
        result.push(readLiteral(seqIndent, rest.startsWith('>')));
      } else {
        result.push(parseYamlScalar(stripComment(rest)));
      }
    }
    return result;
  }

  function parseMapping(minIndent, inlineFirst) {
    const result = {};
    let first = inlineFirst;
    while (true) {
      let entryText;
      let entryIndent;
      if (first !== null) {
        entryText = first;
        entryIndent = minIndent;
        first = null;
      } else {
        skipBlank();
        if (index >= lines.length) break;
        const line = lines[index];
        const indent = indentOf(line);
        if (indent < minIndent) break;
        const text = line.trim();
        if (text === '-' || text.startsWith('- ')) break;
        if (!splitKey(text)) break;
        entryText = text;
        entryIndent = indent;
        index += 1;
      }
      const pair = splitKey(entryText);
      if (!pair) continue;
      const rest = pair.rest;
      if (rest === '') {
        skipBlank();
        if (index < lines.length && indentOf(lines[index]) > entryIndent) {
          result[pair.key] = parseBlock(indentOf(lines[index]));
        } else {
          result[pair.key] = null;
        }
      } else if (isLiteralMarker(rest)) {
        result[pair.key] = readLiteral(entryIndent, rest.startsWith('>'));
      } else {
        result[pair.key] = parseYamlScalar(stripComment(rest));
      }
    }
    return result;
  }

  skipBlank();
  if (index >= lines.length) return null;
  return parseBlock(0);
}

/** Parses LRCLIB Lyricsfile YAML into a timed document (word timings when present). */
export function parseLyricsFile(raw) {
  let file;
  try {
    file = parseYamlLite(raw);
  } catch {
    return null;
  }
  if (!file || !Array.isArray(file.lines) || file.lines.length === 0) return null;

  const parsed = [];
  let nextId = 0;

  for (const sourceLine of file.lines) {
    if (!sourceLine || typeof sourceLine !== 'object') continue;
    let words = [];
    if (Array.isArray(sourceLine.words)) {
      words = sourceLine.words.map((word, index) => {
        if (!word || typeof word !== 'object') return null;
        const start = Number(word.start_ms);
        if (!Number.isFinite(start) || start < 0) return null;
        const rawEnd = word.end_ms == null ? null : Number(word.end_ms);
        const end = rawEnd !== null && Number.isFinite(rawEnd) && rawEnd >= start ? rawEnd : null;
        return {
          id: index,
          text: word.text == null ? '' : String(word.text),
          start: start / 1000,
          end: end === null ? null : end / 1000,
        };
      }).filter(Boolean);
    }

    for (let i = 0; i < words.length; i++) {
      if (words[i].end == null && i + 1 < words.length) words[i].end = words[i + 1].start;
    }

    const rawStart = Number(sourceLine.start_ms);
    const startMs = sourceLine.start_ms != null && Number.isFinite(rawStart) && rawStart >= 0 ? rawStart : null;
    const lineStart = startMs !== null ? startMs / 1000 : (words[0] ? words[0].start : null);
    if (lineStart === null) continue;

    const rawEnd = Number(sourceLine.end_ms);
    const lineEnd = sourceLine.end_ms != null && Number.isFinite(rawEnd) && rawEnd >= lineStart * 1000
      ? rawEnd / 1000
      : null;

    let text = sourceLine.text == null
      ? words.map((word) => word.text).join('')
      : String(sourceLine.text);
    text = text.trim();
    if (!text) text = words.map((word) => word.text).join('').trim();
    if (!text && words.length === 0) continue;

    parsed.push({
      id: nextId++,
      timestamp: lineStart,
      end: lineEnd,
      text,
      words,
    });
  }

  if (parsed.length === 0) return null;
  parsed.sort((a, b) => (a.timestamp ?? 0) - (b.timestamp ?? 0));
  for (let i = 0; i < parsed.length; i++) {
    const nextStart = i + 1 < parsed.length ? parsed[i + 1].timestamp : null;
    const fallbackEnd = parsed[i].end ?? nextStart;
    parsed[i].end = fallbackEnd;
    for (const word of parsed[i].words) {
      if (word.end == null) word.end = fallbackEnd ?? (word.start + 0.4);
    }
  }

  return {
    lines: parsed,
    isSynced: true,
    isWordSynced: parsed.some((line) => line.words.length > 0),
  };
}

export function plainTextFromLyricsFile(raw) {
  let file;
  try {
    file = parseYamlLite(raw);
  } catch {
    return null;
  }
  if (!file) return null;
  if (typeof file.plain === 'string' && file.plain.trim()) return file.plain.trim();
  if (!Array.isArray(file.lines)) return null;
  const lines = file.lines.map((line) => {
    if (!line || typeof line !== 'object') return '';
    if (line.text != null) return String(line.text).trim();
    if (Array.isArray(line.words)) return line.words.map((word) => String(word?.text ?? '')).join('').trim();
    return '';
  }).filter(Boolean);
  return lines.length > 0 ? lines.join('\n') : null;
}

/** Chooses the best parsed document from a stored track's lyrics fields. */
export function parseDocument({ lyrics = null, lyricsFile = null } = {}) {
  const fileDoc = lyricsFile ? parseLyricsFile(lyricsFile) : null;
  const textDoc = lyrics ? parseLyrics(lyrics) : null;

  if (fileDoc && fileDoc.isWordSynced) return fileDoc;
  if (textDoc && textDoc.isWordSynced) return textDoc;
  if (fileDoc && fileDoc.isSynced) return fileDoc;
  if (textDoc) return textDoc;
  return { lines: [], isSynced: false, isWordSynced: false };
}

export function documentSyncLabel(document) {
  if (document.isWordSynced) return 'WORD SYNC';
  if (document.isSynced) return 'SYNCED';
  if (document.lines.length > 0) return 'PLAIN';
  return null;
}

export function documentStatusText(document) {
  if (document.isWordSynced) return 'Word-synced to this recording';
  if (document.isSynced) return 'Timed lyrics matched to this recording';
  if (document.lines.length > 0) return 'Plain lyrics · timing unavailable';
  return 'No lyrics matched yet';
}
