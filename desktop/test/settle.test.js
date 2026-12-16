import test from 'node:test';
import assert from 'node:assert/strict';

import {
  LyricSettle,
  lineIndex,
  nextTimestamp,
  wordFraction,
  wordGlow,
  makePieces,
  KaraokeTiming,
  formatTime,
  formatLongTime,
  clamp,
} from '../src/js/settle.js';

test('lineIndex finds the active line and nextTimestamp finds the upcoming one', () => {
  const timestamps = [0, 4, 10, 20];
  assert.equal(lineIndex(timestamps, -1), null);
  assert.equal(lineIndex(timestamps, 0), 0);
  assert.equal(lineIndex(timestamps, 9.9), 1);
  assert.equal(lineIndex(timestamps, 25), 3);
  assert.equal(nextTimestamp(timestamps, -1), 0);
  assert.equal(nextTimestamp(timestamps, 4), 10);
  assert.equal(nextTimestamp(timestamps, 20), null);
});

test('LyricSettle spreads gaps around the anchor and caps at three steps', () => {
  assert.equal(LyricSettle.spreadSteps(0, 0), 0);
  assert.equal(LyricSettle.spreadSteps(1, 0), 1);
  assert.equal(LyricSettle.spreadSteps(8, 0), 3);
  assert.equal(LyricSettle.spreadSteps(0, 5), -3);
  assert.equal(LyricSettle.spreadSteps(5, 5), 0);
  assert.equal(LyricSettle.gapCloseDelay(0.3), 0.42);
  assert.ok(Math.abs(LyricSettle.gapCloseDelay(0.78) - 0.702) < 1e-9);
});

test('LyricSettle row stagger follows distance and idle gap', () => {
  assert.equal(LyricSettle.steps(5, 2, 40), 3);
  assert.equal(LyricSettle.steps(1, 2, 40), 0);
  assert.equal(LyricSettle.steps(1, 2, -40), 1);
  assert.equal(LyricSettle.steps(1, 2, 0), 0);

  const slow = LyricSettle.spring(6, 4);
  assert.equal(slow.delay, 0.21);
  assert.equal(slow.response, 0.5);
  assert.ok(Math.abs(slow.dampingFraction - 0.68) < 1e-9);

  const fast = LyricSettle.spring(0, 1);
  assert.equal(fast.delay, 0);
  assert.equal(fast.response, 0.28);
  assert.ok(Math.abs(fast.dampingFraction - 0.8) < 1e-9);
});

test('LyricSettle spring starts at 0, overshoots and settles at 1', () => {
  const spring = { response: 0.4, dampingFraction: 0.58, delay: 0 };
  assert.equal(LyricSettle.progress(0, spring), 0);
  assert.ok(LyricSettle.progress(0.4, spring) > 0.95);
  const peak = LyricSettle.progress(0.28, spring);
  assert.ok(peak > 1, `expected overshoot, got ${peak}`);
  assert.ok(Math.abs(LyricSettle.progress(4, spring) - 1) < 0.02);
  assert.ok(LyricSettle.settleTime(spring) > 1.5);
});

test('word fill and glow follow the sung word and its tail', () => {
  const start = 5;
  const end = 6;
  assert.equal(wordFraction(4.5, start, end), 0);
  assert.equal(wordFraction(5.5, start, end), 0.5);
  assert.equal(wordFraction(7, start, end), 1);

  assert.equal(wordGlow(start, end, 4.9), 0);
  assert.ok(wordGlow(start, end, 5.5) > 0.6);
  assert.ok(wordGlow(start, end, 6.1) > 0 && wordGlow(start, end, 6.1) < 0.7);
  assert.equal(wordGlow(start, end, 6.4), 0);
  assert.equal(KaraokeTiming.phase(start, end, 4).kind, 'upcoming');
  assert.equal(KaraokeTiming.phase(start, end, 6.2).kind, 'live');
  assert.equal(KaraokeTiming.phase(start, end, 7).kind, 'finished');
});

test('makePieces matches the iOS karaoke word rules', () => {
  const line = {
    text: 'Hello world again',
    words: [
      { id: 0, text: ' Hello ', start: 1 },
      { id: 1, text: 'world ', start: 2, end: 2.5 },
      { id: 2, text: 'again', start: 3 },
    ],
  };
  const pieces = makePieces(line);
  assert.equal(pieces.length, 3);
  assert.deepEqual(pieces.map((piece) => piece.text), ['Hello', 'world', 'again']);
  assert.equal(pieces[0].end, 2);
  assert.equal(pieces[0].spaceAfter, true);
  assert.equal(pieces[1].end, 2.5);
  assert.equal(pieces[1].spaceAfter, true);
  assert.equal(pieces[2].spaceAfter, false);
  // A zero-length word still gets the minimum 0.08s fill window.
  const tiny = makePieces({ words: [{ id: 0, text: 'a', start: 4, end: 4 }] });
  assert.equal(tiny[0].end, 4.08);
});

test('time formatting helpers', () => {
  assert.equal(formatTime(0), '0:00');
  assert.equal(formatTime(65.4), '1:05');
  assert.equal(formatLongTime(NaN), '--:--');
  assert.equal(clamp(12, 0, 10), 10);
});
