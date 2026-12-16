// Full-screen lyrics view with the Liner-style motion from the iOS app:
// active line pops and settles, background lines sit at 0.75 scale / 0.30
// opacity, the current word glows while it fills, scrolling lands on a damped
// spring and word fill advances smoothly. All per-frame work runs on the
// player's single requestAnimationFrame loop, which only runs while playing.

import { h, mount, iconSpan, cover, circleButton, glassButton, toast } from './dom.js';
import {
  LyricSettle,
  KARAOKE_LEAD,
  lineIndex,
  makePieces,
  wordFraction,
  wordGlow,
  clamp,
  formatLongTime,
} from './settle.js';
import {
  documentSyncLabel,
  documentStatusText,
  parseDocument,
} from './lyrics.js';
import {
  searchLyrics,
  recordToStoredLyrics,
  recordSyncLevel,
  SYNC_LEVEL,
  storedDocument,
} from './lyricsService.js';

const FREE_SCROLL_WINDOW = 6;
const FOLLOW_RESUME_MS = FREE_SCROLL_WINDOW * 1000;

function syncText(record) {
  const level = recordSyncLevel(record);
  if (level === SYNC_LEVEL.wordSynced) return 'WORD SYNC';
  if (level === SYNC_LEVEL.lineSynced) return 'SYNCED';
  if (level === SYNC_LEVEL.plain) return 'PLAIN';
  return '—';
}

export function createLyricsView(ctx, trackId) {
  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  const state = {
    trackId,
    track: ctx.findTrack(trackId),
    entry: ctx.local.getLyrics(trackId),
    document: null,
    delay: ctx.local.getTiming(trackId),
    follows: true,
    activeLine: null,
    settled: false,
    settleTimer: null,
    spreadTimer: null,
    resumeTimer: null,
    frameUnsub: null,
    eventsUnsub: [],
    lineEls: [],
    wordEls: new Map(),
    scroll: null,
    spring: null,
    programmaticScroll: false,
    plainFocus: null,
    destroyed: false,
    timestamps: [],
  };

  const root = h('div', { class: 'lyrics-overlay', attrs: { role: 'dialog', 'aria-label': 'Lyrics' } });

  function currentTrack() {
    const playerTrack = ctx.player.current;
    if (playerTrack && playerTrack.trackId === state.trackId) return playerTrack;
    return state.track || ctx.findTrack(state.trackId);
  }

  function reloadDocument() {
    clearTimeout(state.settleTimer);
    clearTimeout(state.spreadTimer);
    state.settleTimer = null;
    state.spreadTimer = null;
    state.entry = ctx.local.getLyrics(state.trackId);
    state.document = state.entry ? storedDocument(state.entry) : parseDocument({});
    state.timestamps = state.document.lines.map((line) => line.timestamp).filter((value) => value != null);
    state.activeLine = null;
    state.lineEls = [];
    state.wordEls.clear();
    state.plainFocus = null;
    state.spring = null;
  }

  // ---- Header & shell -----------------------------------------------------

  function buildHeader() {
    const track = currentTrack();
    const document = state.document;
    const label = documentSyncLabel(document);
    const badges = h('div', { class: 'lyrics-label-row' },
      h('span', { class: 'lyrics-eyebrow', text: 'LYRICS' })
    );
    if (label) badges.appendChild(h('span', { class: 'badge', text: label }));
    if (state.entry?.source === 'automatic') badges.appendChild(h('span', { class: 'badge', text: 'AUTO' }));

    const header = h('div', { class: 'lyrics-header glass-panel' },
      cover({ title: track?.title || '', artist: track?.artist || '', artworkURL: track?.artworkURL, radius: 12, letterSize: 22 }),
      h('div', { class: 'lyrics-header-info' },
        badges,
        h('div', { class: 'lyrics-header-title', text: track?.title || 'Unknown title' }),
        h('div', { class: 'lyrics-header-artist', text: track?.artist || 'Unknown artist' }),
        h('div', { class: 'lyrics-header-status', text: documentStatusText(document) })
      )
    );
    return header;
  }

  function buildEmptyState() {
    ctx.ensureLyrics?.(currentTrack(), { force: false });
    const card = h('div', { class: 'lyrics-empty glass-panel' },
      iconSpan('quote', 30),
      h('h3', { text: 'Lyrics aren’t available for this track.' }),
      h('p', { text: 'Lilt checks automatically when a track starts, preferring word-synced lyrics that fit the recording.' }),
      glassButton({
        label: 'Find Lyrics Online',
        iconName: 'globe',
        onClick: () => openFinder(),
      })
    );
    if (retry && typeof retry.then === 'function') {
      retry.catch(() => {});
    }
    return card;
  }

  // ---- Synced lines -------------------------------------------------------

  function buildLines() {
    const container = h('div', { class: 'lyrics-lines' });
    state.lineEls = [];

    state.document.lines.forEach((line, index) => {
      const lineEl = h('div', {
        class: 'lyric-line',
        style: { '--i': String(Math.min(index, 30)) },
        dataset: { index: String(index) },
        attrs: { role: 'button', tabindex: '-1' },
        onClick: () => seekToLine(line),
      });
      const body = h('div', { class: 'lyric-body' });
      body.appendChild(h('p', { class: 'lyric-text', text: line.text }));
      lineEl.appendChild(body);
      container.appendChild(lineEl);
      state.lineEls.push({ root: lineEl, body, line, wordsBuilt: false, entryIndex: index });
    });
    return container;
  }

  function buildWordNodes(entry) {
    const pieces = makePieces(entry.line);
    entry.body.replaceChildren();
    const wordsWrap = h('div', { class: 'lyric-words', attrs: { 'aria-label': entry.line.text } });
    const wordNodes = [];
    for (const piece of pieces) {
      const word = h('span', { class: 'lw-word' });
      word.appendChild(h('span', { class: 'lw-base', text: piece.text }));
      const fill = h('span', { class: 'lw-fill', text: piece.text });
      fill.style.setProperty('--p', '0');
      fill.style.setProperty('--e', '0');
      fill.style.setProperty('--gs', '0px');
      fill.style.setProperty('--glow-a', '0');
      word.appendChild(fill);
      wordsWrap.appendChild(word);
      if (piece.spaceAfter) wordsWrap.appendChild(h('span', { class: 'lw-gap' }));
      wordNodes.push({ piece, fill, lastP: -1, lastE: -1 });
    }
    entry.body.appendChild(wordsWrap);
    entry.wordsBuilt = true;
    state.wordEls.set(entry.line.id ?? entry.entryIndex, wordNodes);
    return wordNodes;
  }

  function updateWords(entry, time) {
    if (!entry.line.words || entry.line.words.length === 0) return;
    if (!entry.wordsBuilt) buildWordNodes(entry);
    const nodes = state.wordEls.get(entry.line.id ?? entry.entryIndex);
    if (!nodes) return;
    for (const node of nodes) {
      const { piece, fill } = node;
      const p = wordFraction(time, piece.start, piece.end);
      const energy = reduceMotion ? 0 : wordGlow(piece.start, piece.end, time);
      if (Math.abs(p - node.lastP) > 0.002) {
        node.lastP = p;
        fill.style.setProperty('--p', p.toFixed(4));
      }
      if (Math.abs(energy - node.lastE) > 0.004) {
        node.lastE = energy;
        fill.style.setProperty('--e', energy.toFixed(3));
        fill.style.setProperty('--gs', `${(energy * 7).toFixed(2)}px`);
        fill.style.setProperty('--glow-a', (energy * 0.58).toFixed(3));
      }
    }
  }

  function timeForClock() {
    const player = ctx.player;
    return player.liveTime() + KARAOKE_LEAD - state.delay;
  }

  function activeIndexFor(time) {
    if (state.timestamps.length === 0) return null;
    return lineIndex(state.timestamps, time);
  }

  function setActiveLine(index, { animate = true } = {}) {
    if (index === state.activeLine) return;
    const previous = state.activeLine;
    state.activeLine = index;

    if (previous != null && state.lineEls[previous]) {
      state.lineEls[previous].root.classList.remove('is-active', 'is-settled');
      clearTimeout(state.settleTimer);
      state.settleTimer = null;
    }
    clearSpread();

    // Plain text line -> restore plain text on the line that just stopped being sung.
    if (previous != null) {
      const prevEntry = state.lineEls[previous];
      if (prevEntry && prevEntry.wordsBuilt) {
        prevEntry.body.replaceChildren(h('p', { class: 'lyric-text', text: prevEntry.line.text }));
        prevEntry.wordsBuilt = false;
      }
    }

    if (index == null || !state.lineEls[index]) {
      state.spring = null;
      return;
    }

    const entry = state.lineEls[index];
    entry.root.classList.add('is-active');
    if (reduceMotion || !animate) {
      entry.root.classList.add('is-settled');
    } else {
      state.settleTimer = setTimeout(() => {
        if (state.activeLine === index && state.lineEls[index]) {
          state.lineEls[index].root.classList.add('is-settled');
        }
      }, 330);
    }

    // Word-synced lines switch to per-word fill while active.
    if (entry.line.words && entry.line.words.length > 0) {
      buildWordNodes(entry);
    }

    armSpread(index);
    if (state.follows) glideTo(index, animate);
  }

  function armSpread(anchor) {
    clearSpread();
    if (reduceMotion) return;
    const spread = new Map();
    for (let i = 0; i < state.lineEls.length; i++) {
      const steps = LyricSettle.spreadSteps(i, anchor);
      if (steps === 0) continue;
      const value = `${steps * LyricSettle.spreadPoints}px`;
      state.lineEls[i].root.style.setProperty('--spread', value);
      spread.set(i, true);
    }
    const gap = lineGap(anchor);
    const glide = glideDuration(anchor);
    const closeAfter = LyricSettle.gapCloseDelay(glide) * 1000 + Math.min(220, gap * 20);
    state.spreadTimer = setTimeout(() => {
      for (const i of spread.keys()) {
        state.lineEls[i]?.root.style.setProperty('--spread', '0px');
      }
      state.spreadTimer = null;
    }, Math.min(closeAfter, 900));
  }

  function clearSpread() {
    if (state.spreadTimer) {
      clearTimeout(state.spreadTimer);
      state.spreadTimer = null;
    }
    for (const entry of state.lineEls) {
      entry.root.style.setProperty('--spread', '0px');
    }
  }

  // ---- Spring scroll ------------------------------------------------------

  function lineDuration(index) {
    const lines = state.document.lines;
    const start = lines[index]?.timestamp;
    const next = lines[index + 1]?.timestamp;
    if (start == null || next == null || next <= start) return 0.78;
    return clamp((next - start) * 0.6, 0.22, 0.78);
  }

  function glideDuration(index) {
    return lineDuration(index);
  }

  function lineGap(index) {
    const lines = state.document.lines;
    const start = lines[index]?.timestamp;
    const next = lines[index + 1]?.timestamp;
    if (start == null || next == null || next <= start) return 2.5;
    return next - start;
  }

  function targetScrollFor(index) {
    const entry = state.lineEls[index];
    const scroller = state.scroll;
    if (!entry || !scroller) return null;
    const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    const center = entry.root.offsetTop + entry.root.offsetHeight / 2 - scroller.clientHeight / 2;
    return clamp(center, 0, max);
  }

  function setScrollTop(value) {
    if (!state.scroll) return;
    state.programmaticScroll = true;
    state.scroll.scrollTop = value;
    state.programmaticScroll = false;
  }

  function glideTo(index, animate = true) {
    const target = targetScrollFor(index);
    const scroller = state.scroll;
    if (target == null || !scroller) return;
    if (!animate || reduceMotion) {
      state.spring = null;
      setScrollTop(target);
      return;
    }
    const from = scroller.scrollTop;
    if (Math.abs(target - from) < 0.5) {
      state.spring = null;
      return;
    }
    const duration = Math.min(0.78, Math.max(0.42, glideDuration(index)));
    state.spring = {
      from,
      to: target,
      start: performance.now(),
      spring: { response: clamp(duration, 0.42, 0.68), dampingFraction: 0.86, delay: 0 },
    };
  }

  function stepSpring(now) {
    if (!state.spring || !state.scroll) return;
    const { from, to, start, spring } = state.spring;
    const elapsed = (now - start) / 1000;
    const progress = LyricSettle.progress(elapsed, spring);
    setScrollTop(from + (to - from) * progress);
    if (elapsed > spring.response * 3.4 + 0.45) {
      setScrollTop(to);
      state.spring = null;
    }
  }

  // ---- Follow / free scroll ----------------------------------------------

  function pauseFollow() {
    if (!state.follows) {
      scheduleResume();
      return;
    }
    state.follows = false;
    state.spring = null;
    updateFollowButton();
    scheduleResume();
  }

  function scheduleResume() {
    clearTimeout(state.resumeTimer);
    state.resumeTimer = setTimeout(() => {
      state.resumeTimer = null;
      if (!state.follows && !state.destroyed) {
        setFollow(true);
      }
    }, FOLLOW_RESUME_MS);
  }

  function setFollow(value) {
    if (state.follows === value) return;
    state.follows = value;
    clearTimeout(state.resumeTimer);
    state.resumeTimer = null;
    updateFollowButton();
    if (value) {
      const time = timeForClock();
      const index = activeIndexFor(time);
      if (index != null) glideTo(index, true);
    }
  }

  let followButton = null;

  function updateFollowButton() {
    if (!followButton) return;
    const name = state.follows ? 'location-on' : 'location-off';
    followButton.innerHTML = '';
    followButton.appendChild(iconSpan(name, 17));
    followButton.setAttribute('aria-label', state.follows ? 'Stop following lyrics' : 'Follow lyrics');
    followButton.setAttribute('title', state.follows ? 'Stop following lyrics' : 'Follow lyrics');
  }

  // ---- Plain lyrics -------------------------------------------------------

  function buildPlainLines() {
    const card = h('div', { class: 'plain-card glass-panel' });
    state.lineEls = [];
    state.document.lines.forEach((line, index) => {
      const row = h('div', {
        class: 'plain-line',
        style: { '--i': String(Math.min(index, 30)) },
        text: line.text,
      });
      row.addEventListener('click', () => {
        state.plainFocus = state.plainFocus === index ? null : index;
        applyPlainFocus();
      });
      card.appendChild(row);
      state.lineEls.push({ root: row, line, entryIndex: index });
    });
    return card;
  }

  function applyPlainFocus() {
    const anchor = state.plainFocus;
    state.lineEls.forEach((entry, index) => {
      const focused = anchor != null && index === anchor;
      entry.root.classList.toggle('is-focused', focused);
      let spread = 0;
      if (anchor != null) spread = LyricSettle.spreadSteps(index, anchor) * LyricSettle.spreadPoints;
      entry.root.style.setProperty('--spread', `${spread}px`);
    });
  }

  // ---- Frame driver -------------------------------------------------------

  function onFrame(_audioTime, _player) {
    if (state.destroyed) return;
    const now = performance.now();
    stepSpring(now);
    if (state.document.isSynced) {
      const time = timeForClock();
      const index = activeIndexFor(time);
      if (index !== state.activeLine) setActiveLine(index, { animate: true });
      if (state.activeLine != null) {
        updateWords(state.lineEls[state.activeLine], time);
      }
    }
  }

  function applyOnce() {
    if (state.destroyed) return;
    if (state.document.isSynced) {
      const time = timeForClock();
      const index = activeIndexFor(time);
      if (index !== state.activeLine) setActiveLine(index, { animate: !ctx.player.isPlaying ? false : true });
      if (state.activeLine != null) updateWords(state.lineEls[state.activeLine], time);
    }
  }

  function seekToLine(line) {
    if (line.timestamp == null) return;
    if (ctx.player.current?.trackId !== state.trackId) return;
    ctx.player.seek(Math.max(0, line.timestamp + state.delay));
  }

  // ---- Finder modal -------------------------------------------------------

  function openFinder() {
    const track = currentTrack();
    const note = h('div', { class: 'form-note' });
    const list = h('div', { class: 'finder-list' });
    const status = h('div', { class: 'form-error' });
    let modal = null;

    const titleInput = h('input', { class: 'input', attrs: { type: 'text', placeholder: 'Song title', id: 'finder-title' } });
    titleInput.value = track?.title || '';
    const artistInput = h('input', { class: 'input', attrs: { type: 'text', placeholder: 'Artist', id: 'finder-artist' } });
    artistInput.value = track?.artist || '';

    const searchButton = glassButton({
      label: 'Search',
      iconName: 'search',
      prominent: true,
      onClick: () => runSearch(),
    });

    async function runSearch() {
      status.textContent = '';
      note.textContent = '';
      mount(list, h('div', { class: 'loading-row' }, h('span', { class: 'spinner' }), 'Searching LRCLIB…'));
      try {
        const results = await searchLyrics(titleInput.value, artistInput.value, ctx.transport);
        if (!results || results.length === 0) {
          mount(list, h('div', { class: 'form-note', text: 'No lyrics were found for that title and artist. Try a shorter title.' }));
          return;
        }
        const usable = results.filter((record) => record.instrumental !== true);
        mount(list, ...usable.slice(0, 12).map((record) => {
          const row = h('button', {
            class: 'finder-result',
            attrs: { type: 'button' },
            onClick: () => useRecord(record),
          },
          iconSpan('quote', 16),
          h('div', { style: { minWidth: '0', flex: '1' } },
            h('div', { class: 'finder-result-title', text: record.trackName || track?.title || '' }),
            h('div', { class: 'finder-result-sub', text: `${record.artistName || ''} · ${formatLongTime(Number(record.duration) || 0)} · ${syncText(record)}` })
          ),
          iconSpan('check-circle', 16));
          return row;
        }));
        if (usable.length === 0) {
          mount(list, h('div', { class: 'form-note', text: 'Only instrumental results were returned.' }));
        }
      } catch (error) {
        mount(list, h('div', { class: 'form-error', text: error?.message || 'Couldn’t reach the lyrics service.' }));
      }
    }

    function useRecord(record) {
      ctx.local.setLyrics(state.trackId, recordToStoredLyrics(record, 'manual'));
      modal?.close();
      reloadDocument();
      rebuild();
      toast('Lyrics updated', { kind: 'success' });
    }

    const content = h('div', {},
      h('div', { class: 'modal-head' },
        h('h2', { class: 'modal-title', text: 'Find Lyrics' }),
        circleButton({ iconName: 'x', onClick: () => modal?.close(), label: 'Close' })
      ),
      h('div', { class: 'field' }, h('label', { attrs: { for: 'finder-title' }, text: 'Title' }), titleInput),
      h('div', { class: 'field' }, h('label', { attrs: { for: 'finder-artist' }, text: 'Artist' }), artistInput),
      h('div', { style: { display: 'flex', alignItems: 'center', gap: '10px', marginTop: '4px' } }, searchButton, note, status),
      list
    );
    artistInput.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') runSearch();
    });
    titleInput.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') runSearch();
    });
    modal = ctx.openModal(content, { className: 'is-wide' });
    runSearch();
  }

  // ---- Timing menu --------------------------------------------------------

  function adjustDelay(delta) {
    state.delay = ctx.local.setTiming(state.trackId, state.delay + delta);
    applyOnce();
    toast(state.delay === 0 ? 'Lyrics timing reset' : `Lyrics timing ${state.delay > 0 ? '+' : ''}${state.delay.toFixed(1)}s`);
  }

  function openTimingMenu(anchor) {
    const items = [
      { label: '0.5s Earlier', action: () => adjustDelay(-0.5) },
      { label: '0.1s Earlier', action: () => adjustDelay(-0.1) },
      { label: '0.1s Later', action: () => adjustDelay(0.1) },
      { label: '0.5s Later', action: () => adjustDelay(0.5) },
    ];
    if (state.delay !== 0) {
      items.push({ divider: true });
      items.push({ label: 'Reset Timing', icon: 'refresh', action: () => adjustDelay(-state.delay) });
    }
    ctx.openMenu(anchor, items);
  }

  // ---- Build & lifecycle --------------------------------------------------

  function rebuild() {
    reloadDocument();
    const track = currentTrack();
    mount(root, buildScrollArea(track));
    applyOnce();
    requestAnimationFrame(() => {
      if (state.destroyed) return;
      applyOnce();
      const time = timeForClock();
      const index = state.document.isSynced ? activeIndexFor(time) : null;
      state.activeLine = null;
      if (index != null) setActiveLine(index, { animate: false });
    });
  }

  function buildScrollArea(track) {
    const document = state.document;

    const backdrop = h('div', { class: 'lyrics-backdrop' });
    const bg = h('div', { class: 'bg-layer', dataset: { canvas: ctx.prefs.canvas } });
    backdrop.appendChild(bg);
    if (track?.artworkURL) {
      backdrop.appendChild(h('div', {
        class: 'lyrics-cover-wash',
        style: { backgroundImage: `url("${track.artworkURL}")` },
      }));
    } else {
      backdrop.appendChild(h('div', {
        class: 'lyrics-cover-wash',
        style: { background: 'linear-gradient(135deg, #2a2140, #101018)' },
      }));
    }
    backdrop.appendChild(h('div', { class: 'lyrics-wash' }));

    const topbar = h('div', { class: 'lyrics-topbar' },
      circleButton({ iconName: 'chevron-down', onClick: () => ctx.closeLyrics(), label: 'Close lyrics', size: 40 }),
      h('div', { class: 'lyrics-topbar-title', text: 'Lyrics' }),
      h('div', { class: 'lyrics-toolbar' })
    );

    const toolbar = topbar.querySelector('.lyrics-toolbar');
    const findBtn = circleButton({ iconName: 'globe', onClick: () => openFinder(), label: 'Find different lyrics', size: 40 });
    toolbar.appendChild(findBtn);

    if (document.isSynced) {
      const timerBtn = circleButton({
        iconName: 'timer',
        label: state.delay === 0 ? 'Lyrics timing: on time' : `Lyrics timing: ${state.delay > 0 ? '+' : ''}${state.delay.toFixed(1)}s`,
        size: 40,
        onClick: () => openTimingMenu(timerBtn),
      });
      toolbar.appendChild(timerBtn);

      followButton = circleButton({
        iconName: 'location-on',
        label: 'Stop following lyrics',
        size: 40,
        className: state.follows ? 'is-active' : '',
        onClick: () => {
          setFollow(!state.follows);
          if (state.follows) {
            followButton.classList.add('is-active');
          } else {
            followButton.classList.remove('is-active');
          }
        },
      });
      toolbar.appendChild(followButton);
      updateFollowButton();
    } else {
      followButton = null;
    }

    toolbar.appendChild(glassButton({ label: 'Done', onClick: () => ctx.closeLyrics(), small: true }));

    const scroll = h('div', { class: 'lyrics-scroll' });
    state.scroll = scroll;
    const inner = h('div', { class: 'lyrics-inner' });
    inner.appendChild(buildHeader());

    if (document.lines.length === 0) {
      inner.appendChild(buildEmptyState());
    } else if (document.isSynced) {
      inner.appendChild(buildLines());
    } else {
      inner.appendChild(buildPlainLines());
    }
    scroll.appendChild(inner);
    state.spring = null;

    const onUserScroll = () => pauseFollow();
    scroll.addEventListener('wheel', onUserScroll, { passive: true });
    scroll.addEventListener('touchstart', onUserScroll, { passive: true });
    scroll.addEventListener('pointerdown', (event) => {
      if (event.target === scroll) pauseFollow();
    });
    scroll.addEventListener('keydown', (event) => {
      if (['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End', ' '].includes(event.key)) {
        pauseFollow();
      }
    });

    return [backdrop, topbar, scroll];
  }

  // ---- Mount --------------------------------------------------------------

  reloadDocument();
  mount(root, buildScrollArea(currentTrack()));

  state.frameUnsub = ctx.player.onFrame(onFrame);

  state.eventsUnsub.push(ctx.player.on('state', () => {
    // Paused: snap the spring and refresh the paused frame once.
    if (!ctx.player.isPlaying) {
      if (state.spring && state.scroll) setScrollTop(state.spring.to);
      state.spring = null;
      applyOnce();
    }
  }));
  state.eventsUnsub.push(ctx.player.on('seek', () => {
    applyOnce();
    if (state.follows && state.activeLine != null) glideTo(state.activeLine, false);
  }));
  state.eventsUnsub.push(ctx.player.on('duration', () => applyOnce()));
  state.eventsUnsub.push(ctx.player.on('track', (track) => {
    if (track && track.trackId !== state.trackId) {
      state.trackId = track.trackId;
      state.track = track;
      state.delay = ctx.local.getTiming(track.trackId);
      state.follows = true;
      rebuild();
    }
  }));

  requestAnimationFrame(() => {
    if (state.destroyed) return;
    applyOnce();
    if (state.follows && state.activeLine != null) {
      setScrollTop(targetScrollFor(state.activeLine) ?? 0);
    }
  });

  return {
    element: root,
    currentTrackId() {
      return state.trackId;
    },
    reloadIfTrack(trackId) {
      if (state.destroyed) return;
      if (trackId === state.trackId) {
        reloadDocument();
        rebuild();
      }
    },
    destroy() {
      state.destroyed = true;
      clearTimeout(state.settleTimer);
      clearTimeout(state.spreadTimer);
      clearTimeout(state.resumeTimer);
      state.frameUnsub?.();
      for (const off of state.eventsUnsub) off?.();
      state.eventsUnsub = [];
      ctx.closeMenu?.();
    },
  };
}
