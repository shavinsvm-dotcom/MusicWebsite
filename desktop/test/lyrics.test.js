import test from 'node:test';
import assert from 'node:assert/strict';

import {
  parseLyrics,
  parseLyricsFile,
  parseYamlLite,
  plainTextFromLyricsFile,
  parseDocument,
  documentSyncLabel,
  documentStatusText,
} from '../src/js/lyrics.js';

test('parseLyrics keeps plain text lines', () => {
  const document = parseLyrics('First line\nSecond line\n\nThird line');
  assert.equal(document.isSynced, false);
  assert.equal(document.isWordSynced, false);
  assert.deepEqual(document.lines.map((line) => line.text), ['First line', 'Second line', '', 'Third line']);
  assert.equal(documentSyncLabel(document), 'PLAIN');
  assert.match(documentStatusText(document), /Plain lyrics/);
});

test('parseLyrics parses LRC line timestamps and fills end times', () => {
  const document = parseLyrics('[00:10.50] Hello there\n[00:15.00] General Kenobi\n[ar:Someone]');
  assert.equal(document.isSynced, true);
  assert.equal(document.lines.length, 2);
  assert.equal(document.lines[0].timestamp, 10.5);
  assert.equal(document.lines[0].end, 15);
  assert.equal(document.lines[1].text, 'General Kenobi');
  assert.equal(documentSyncLabel(document), 'SYNCED');
});

test('parseLyrics parses word timestamps and trailing empty word end', () => {
  const document = parseLyrics('[00:10.00] <00:10.00> Hello <00:10.60> world<00:11.20>');
  assert.equal(document.isWordSynced, true);
  assert.equal(documentSyncLabel(document), 'WORD SYNC');
  const words = document.lines[0].words;
  assert.equal(words.length, 2);
  assert.equal(words[0].text, ' Hello ');
  assert.equal(words[0].start, 10);
  assert.equal(words[0].end, 10.6);
  assert.equal(words[1].text, ' world');
  assert.equal(words[1].end, 11.2);
});

test('parseYamlLite reads maps, sequences, quoted strings and literal blocks', () => {
  const parsed = parseYamlLite(`
version: "1"
plain: |
  line one
  line two
lines:
  - start_ms: 1000
    end_ms: 2500
    text: "Hello: world"
    words:
      - text: "Hello "
        start_ms: 1000
        end_ms: 1500
      - text: world
        start_ms: 1500
        end_ms: 2500
  - start_ms: 3000
    text: 'It''s fine'
`);
  assert.equal(parsed.version, '1');
  assert.equal(parsed.plain, 'line one\nline two');
  assert.equal(parsed.lines.length, 2);
  assert.equal(parsed.lines[0].text, 'Hello: world');
  assert.equal(parsed.lines[0].words.length, 2);
  assert.equal(parsed.lines[0].words[1].text, 'world');
  assert.equal(parsed.lines[1].text, "It's fine");
});

test('parseLyricsFile builds word-synced lines from start_ms and end_ms', () => {
  const raw = `
version: 1
lines:
  - start_ms: 10000
    end_ms: 14000
    text: "Open the door"
    words:
      - text: "Open "
        start_ms: 10000
        end_ms: 11000
      - text: "the "
        start_ms: 11000
      - text: door
        start_ms: 12000
        end_ms: 13500
  - start_ms: 15000
    end_ms: 18000
    words:
      - text: "Turn "
        start_ms: 15000
        end_ms: 16000
      - text: "around"
        start_ms: 16000
        end_ms: 17500
`;
  const document = parseLyricsFile(raw);
  assert.ok(document);
  assert.equal(document.isWordSynced, true);
  assert.equal(document.lines.length, 2);
  assert.equal(document.lines[0].timestamp, 10);
  assert.equal(document.lines[0].end, 14);
  assert.equal(document.lines[0].words.length, 3);
  assert.equal(document.lines[0].words[1].end, 12);
  assert.equal(document.lines[1].text, 'Turn around');
  assert.equal(document.lines[1].end, 18);
});

test('plainTextFromLyricsFile prefers plain and falls back to line text', () => {
  assert.equal(plainTextFromLyricsFile('plain: |\n  Hello\n  World\n'), 'Hello\nWorld');
  const raw = 'lines:\n  - text: "One"\n  - text: "Two"\n';
  assert.equal(plainTextFromLyricsFile(raw), 'One\nTwo');
  assert.equal(plainTextFromLyricsFile('not: [valid'), null);
});

test('parseDocument prefers word-synced file, then synced text, then plain', () => {
  const lrc = '[00:01.00] One\n[00:03.00] Two';
  const wordFile = `lines:\n  - start_ms: 1000\n    end_ms: 3000\n    words:\n      - text: One\n        start_ms: 1000\n        end_ms: 3000\n  - start_ms: 3000\n    text: Two\n`;
  const syncedFile = `lines:\n  - start_ms: 1000\n    end_ms: 3000\n    text: One\n  - start_ms: 3000\n    text: Two\n`;

  assert.equal(parseDocument({ lyrics: lrc, lyricsFile: wordFile }).isWordSynced, true);
  const synced = parseDocument({ lyrics: lrc, lyricsFile: syncedFile });
  assert.equal(synced.isWordSynced, false);
  assert.equal(synced.isSynced, true);
  assert.equal(synced.lines.length, 2);
  const plain = parseDocument({ lyrics: 'Just words' });
  assert.equal(plain.isSynced, false);
  assert.equal(parseDocument({}).lines.length, 0);
  assert.equal(documentSyncLabel(parseDocument({})), null);
});
