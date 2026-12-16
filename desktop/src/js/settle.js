// Shared lyric motion and timing math, ported from the iOS Lilt source
// (ios/LyricSettleCore/Sources/LyricSettleCore/LyricSettle.swift and
// ios/MOTIF/KaraokeLyrics.swift) so the desktop sheet feels the same.

export const LyricSettle = {
  maxSteps: 6,
  maxDelay: 0.21,
  stepDelay: 0.035,
  plainLift: 12,
  spreadPoints: 6,
  maxSpreadSteps: 3,
  gapSpring: { response: 0.44, dampingFraction: 0.72, delay: 0 },
  plainSpreadPoints: 2,
  activeScaleBoost: 0.05,
  activeSpring: { response: 0.36, dampingFraction: 0.58, delay: 0 },

  gapCloseDelay(glideDuration) {
    return Math.max(0.42, glideDuration * 0.9);
  },

  spreadSteps(index, anchor) {
    if (index < anchor) return -Math.min(anchor - index, LyricSettle.maxSpreadSteps);
    return Math.min(Math.max(index - anchor, 0), LyricSettle.maxSpreadSteps);
  },

  steps(index, anchor, delta) {
    if (delta === 0) return 0;
    const raw = delta > 0 ? index - anchor : anchor - index;
    return Math.min(Math.max(raw, 0), LyricSettle.maxSteps);
  },

  spring(distance, gap) {
    const longestDelay = Math.min(LyricSettle.maxDelay, Math.max(0.04, gap * 0.35));
    const delay = Math.min(
      Math.min(Math.max(distance, 0), LyricSettle.maxSteps) * LyricSettle.stepDelay,
      longestDelay
    );
    const tightness = Math.min(Math.max((gap - 1.0) / 1.5, 0), 1);
    const dampingFraction = 0.8 - 0.12 * tightness;
    const response = Math.min(0.5, Math.max(0.26, gap * 0.28));
    return { response, dampingFraction, delay };
  },

  /** Share of the travel finished at `elapsed`: 0 at the old place, 1 at rest. */
  progress(elapsed, spring) {
    const time = elapsed - spring.delay;
    if (time <= 0) return 0;
    const damping = Math.min(Math.max(spring.dampingFraction, 0.05), 0.95);
    const response = Math.max(spring.response, 0.05);
    const omega = (2 * Math.PI) / response;
    const dampedOmega = omega * Math.sqrt(1 - damping * damping);
    const decay = Math.exp(-damping * omega * time);
    const value = 1 - decay * (
      Math.cos(dampedOmega * time) +
      (damping * omega / dampedOmega) * Math.sin(dampedOmega * time)
    );
    return Math.max(0, value);
  },

  restingOffset(drop, elapsed, spring) {
    return drop * (1 - LyricSettle.progress(elapsed, spring));
  },

  settleTime(spring) {
    return spring.delay + spring.response * 3.4 + 0.45;
  },
};

/** Decides which lyric line is active and when the next line starts. */
export function lineIndex(timestamps, time) {
  let low = 0;
  let high = timestamps.length - 1;
  let result = null;
  while (low <= high) {
    const middle = (low + high) >> 1;
    if (timestamps[middle] <= time) {
      result = middle;
      low = middle + 1;
    } else {
      high = middle - 1;
    }
  }
  return result;
}

export function nextTimestamp(timestamps, time) {
  const current = lineIndex(timestamps, time);
  const index = current === null ? 0 : current + 1;
  if (index < 0 || index >= timestamps.length) return null;
  return timestamps[index];
}

/** The three visual states of a karaoke word (matches KaraokeTiming). */
export const KaraokeTiming = {
  glowTail: 0.3,

  phase(start, end, time) {
    if (time <= start) return { kind: 'upcoming' };
    if (time >= end + KaraokeTiming.glowTail) return { kind: 'finished' };
    return { kind: 'live', time };
  },
};

/** How much of the word has been sung, 0..1 (LinerKaraokeFill.wordFraction). */
export function wordFraction(time, start, end) {
  const span = Math.max(end - start, 0.08);
  return Math.min(Math.max((time - start) / span, 0), 1);
}

/** Word glow energy, 0..1: rises while sung, fades over the short tail. */
export function wordGlow(start, end, time) {
  const phase = KaraokeTiming.phase(start, end, time);
  if (phase.kind !== 'live') return 0;
  if (phase.time <= end) {
    return 0.35 + 0.65 * wordFraction(time, start, end);
  }
  return Math.max(0, Math.min(1, 1 - (phase.time - end) / KaraokeTiming.glowTail));
}

/** Piece list for one word-timed line (matches KaraokeLine.makePieces). */
export function makePieces(line) {
  const words = Array.isArray(line.words) ? line.words : [];
  return words.map((word, index) => {
    const trimmed = String(word.text ?? '').trim();
    const nextStart = index + 1 < words.length ? words[index + 1].start : null;
    const rawEnd = word.end ?? nextStart ?? (word.start + 0.4);
    const nextText = index + 1 < words.length ? String(words[index + 1].text ?? '') : '';
    const lastChar = String(word.text ?? '').slice(-1);
    const spaced = /\s/.test(lastChar) || /^\s/.test(nextText);
    return {
      id: word.id ?? index,
      text: trimmed === '' ? String(word.text ?? '') : trimmed,
      start: word.start,
      end: Math.max(rawEnd, word.start + 0.08),
      spaceAfter: spaced,
    };
  });
}

export const KARAOKE_LEAD = 0.05;

export function formatTime(seconds) {
  if (!Number.isFinite(seconds) || seconds <= 0) return '0:00';
  const total = Math.round(seconds);
  const minutes = Math.floor(total / 60);
  const rest = total % 60;
  return `${minutes}:${String(rest).padStart(2, '0')}`;
}

export function formatLongTime(seconds) {
  if (!Number.isFinite(seconds) || seconds <= 0) return '--:--';
  return formatTime(seconds);
}

export function clamp(value, low, high) {
  return Math.min(Math.max(value, low), high);
}
