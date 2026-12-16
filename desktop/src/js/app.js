// Lilt Desktop entry point: glass, local API wiring, routing and the overlay
// stack (Now Playing, Lyrics, Up Next, mini player). No account or API key is
// needed: the catalog comes from public sources through the Electron main
// process, and the library lives on this PC.

import { mountGlass } from '../glass/index.js';
import { mount, h, toast, closeMenu } from './dom.js';
import { createLocal } from './local.js';
import { LocalApi } from './localApi.js';
import { Store } from './store.js';
import { Player } from './player.js';
import {
  findLyrics,
  hasUsableLyrics,
  recordToStoredLyrics,
  recordSyncLevel,
  trackSyncLevel,
  SYNC_LEVEL,
} from './lyricsService.js';
import {
  renderSidebar as renderSidebarView,
  renderHome,
  renderSearch,
  renderLibrary,
  renderPlaylists,
  renderArtists,
  renderPlaylistDetail,
  renderLibraryAlbum,
  renderLibraryArtist,
  renderCatalogCollection,
  renderSettings,
  renderProfile,
} from './views.js';
import { createMiniPlayer, openNowPlaying, openQueueDrawer } from './player-views.js';
import { createLyricsView } from './karaoke.js';

const root = document.getElementById('app');
const overlays = document.getElementById('overlays');
const bgLayer = document.getElementById('bg');

const electron = window.lilt || null;
const isElectron = Boolean(electron);

async function transport(request) {
  if (electron?.net?.request) return electron.net.request(request);
  // Browser fallback (development only) for LRCLIB / lyricsfile.
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), request.timeoutMs || 20000);
  try {
    const response = await fetch(request.url, {
      method: request.method || 'GET',
      headers: request.headers,
      body: request.body,
      signal: controller.signal,
    });
    const bodyText = await response.text();
    return { status: response.status, bodyText, headers: { 'content-type': response.headers.get('content-type') || '' } };
  } catch (error) {
    return {
      status: 0,
      error: error?.name === 'AbortError' ? 'The request timed out.' : 'The request could not be sent.',
      bodyText: '',
    };
  } finally {
    clearTimeout(timer);
  }
}

async function catalogRequest(action, params) {
  if (electron?.catalog?.request) return electron.catalog.request({ action, params });
  throw new Error('The catalog needs the Lilt desktop app.');
}

function cleanErrorMessage(error) {
  const raw = String(error?.message || error || '');
  return raw.replace(/^Error invoking remote method '[^']+':\s*(Error:\s*)?/, '');
}

const local = createLocal();
const prefs = local.getPrefs();

const ctx = {
  api: null,
  store: null,
  player: null,
  local,
  prefs,
  transport,
  appInfo: null,
  appRuntime: null,
  connected: false,
  route: { name: 'home' },
  navStack: [],
  viewState: {
    libraryQuery: '',
    search: {
      query: '',
      results: null,
      loading: false,
      error: null,
    },
  },
  catalogCache: new Map(),
  nowPlaying: null,
  lyricsController: null,
  queueDrawer: null,
  miniPlayer: null,
  lyricsInFlight: new Map(),
};

let mainArea = null;

// ---- Prefs & theme ---------------------------------------------------------

const darkQuery = window.matchMedia('(prefers-color-scheme: dark)');

function applyPrefs() {
  const appearance = prefs.appearance || 'system';
  const dark = appearance === 'dark' || (appearance === 'system' && darkQuery.matches);
  document.documentElement.dataset.theme = dark ? 'dark' : 'light';
  bgLayer.dataset.canvas = prefs.canvas || 'gradient';
  document.documentElement.classList.toggle('reduce-motion', prefs.reduceMotion === true);
}

darkQuery.addEventListener('change', () => {
  if ((prefs.appearance || 'system') === 'system') applyPrefs();
});

// ---- Rendering -------------------------------------------------------------

const VIEWS = {
  home: renderHome,
  search: renderSearch,
  library: renderLibrary,
  playlists: renderPlaylists,
  artists: renderArtists,
  playlist: renderPlaylistDetail,
  'library-album': renderLibraryAlbum,
  'library-artist': renderLibraryArtist,
  catalog: renderCatalogCollection,
  settings: renderSettings,
  profile: renderProfile,
};

function renderSidebar() {
  if (!ctx.connected) return;
  const shell = root.querySelector('.app-shell');
  if (!shell) return;
  const existing = shell.querySelector('.sidebar');
  const fresh = renderSidebarView(ctx);
  if (existing) existing.replaceWith(fresh);
  else shell.prepend(fresh);
}

function refreshView({ keepFocus = false, resetScroll = false } = {}) {
  if (!mainArea || !ctx.connected) return;
  const active = document.activeElement;
  const activeId = keepFocus && active && typeof active.id === 'string' && active.id && mainArea.contains(active) ? active.id : null;
  let selectionStart = null;
  let selectionEnd = null;
  let activeValue = null;
  let activeTag = null;
  if (activeId) {
    activeValue = active.value;
    activeTag = active.tagName;
    try {
      selectionStart = active.selectionStart;
      selectionEnd = active.selectionEnd;
    } catch {
      // Some inputs do not expose selection.
    }
  }
  const scrollTop = resetScroll ? 0 : mainArea.scrollTop;

  const view = VIEWS[ctx.route.name] || renderHome;
  mount(mainArea, view(ctx));
  mainArea.scrollTop = resetScroll ? 0 : scrollTop;

  if (activeId) {
    const next = mainArea.querySelector(`#${CSS.escape(activeId)}`);
    if (next) {
      if (activeTag !== 'SELECT' && next.value !== activeValue) next.value = activeValue;
      next.focus({ preventScroll: true });
      try {
        if (selectionStart != null && typeof next.setSelectionRange === 'function') {
          next.setSelectionRange(selectionStart, selectionEnd);
        }
      } catch {
        // Ignore selection restore failures.
      }
    }
  }
  renderSidebar();
}

function renderOverlays() {
  mount(overlays);
  ctx.nowPlaying = null;
  ctx.lyricsController = null;
  ctx.queueDrawer = null;
  ctx.miniPlayer = null;
}

function ensureMiniPlayer() {
  if (ctx.miniPlayer) return;
  ctx.miniPlayer = createMiniPlayer(ctx);
  overlays.appendChild(ctx.miniPlayer.element);
}

// ---- Routing ---------------------------------------------------------------

ctx.navigate = (name, params = {}) => {
  if (!ctx.connected) return;
  if (ctx.route.name === name && ctx.route.id === params.id && ctx.route.browseId === params.browseId && ctx.route.artist === params.artist) {
    refreshView({ resetScroll: true });
    return;
  }
  ctx.navStack.push({ ...ctx.route });
  if (ctx.navStack.length > 40) ctx.navStack.shift();
  ctx.route = { name, ...params };
  if (name === 'home' && ctx.store) {
    ctx.store.loadFeatured().catch(() => {});
  }
  refreshView({ resetScroll: true });
};

ctx.back = () => {
  if (!ctx.connected) return;
  const previous = ctx.navStack.pop();
  ctx.route = previous || { name: 'home' };
  refreshView({ resetScroll: true });
};

ctx.refreshView = (options = {}) => refreshView(options);
ctx.applyPrefs = applyPrefs;
ctx.handleAuthError = () => false;

ctx.findTrack = (trackId) => {
  if (!trackId) return null;
  const player = ctx.player;
  const store = ctx.store;
  const candidates = [];
  if (player?.current) candidates.push(player.current);
  if (player?.queue) candidates.push(...player.queue);
  if (store) {
    const lib = store.state.library.find((track) => track.trackId === trackId);
    if (lib) return { ...lib };
    candidates.push(...store.state.recent.map((item) => item.track));
    candidates.push(...store.state.featured.tracks);
    candidates.push(...store.state.library);
    for (const playlist of store.state.playlists) {
      for (const item of playlist.items) {
        if (item.trackId === trackId && item.track) return item.track;
        if (item.track) candidates.push(item.track);
      }
    }
  }
  for (const entry of ctx.catalogCache.values()) {
    if (entry?.collection?.tracks) candidates.push(...entry.collection.tracks);
  }
  return candidates.find((track) => track && track.trackId === trackId) || null;
};

// ---- Overlays --------------------------------------------------------------

ctx.openNowPlaying = () => {
  if (!ctx.player || ctx.nowPlaying) return;
  ctx.nowPlaying = openNowPlaying(ctx);
  overlays.appendChild(ctx.nowPlaying.element);
};

ctx.closeNowPlaying = () => {
  ctx.nowPlaying?.close();
  ctx.nowPlaying = null;
};

ctx.openLyrics = (trackId = ctx.player?.current?.trackId) => {
  if (!trackId) return;
  if (ctx.lyricsController) {
    if (ctx.lyricsController.currentTrackId() === trackId) return;
    ctx.closeLyrics();
  }
  ctx.lyricsController = createLyricsView(ctx, trackId);
  overlays.appendChild(ctx.lyricsController.element);
};

ctx.closeLyrics = () => {
  ctx.lyricsController?.destroy();
  ctx.lyricsController?.element?.remove();
  ctx.lyricsController = null;
};

ctx.toggleQueue = () => {
  if (ctx.queueDrawer) {
    ctx.queueDrawer.close();
    return;
  }
  ctx.onQueueClosed = () => {
    ctx.queueDrawer = null;
  };
  ctx.queueDrawer = openQueueDrawer(ctx);
};

window.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape') return;
  const modalOpen = document.querySelector('#modal-root .modal-backdrop');
  if (modalOpen) return;
  if (ctx.queueDrawer) return;
  if (ctx.lyricsController) {
    ctx.closeLyrics();
    return;
  }
  if (ctx.nowPlaying) {
    ctx.closeNowPlaying();
  }
});

// ---- Lyrics ----------------------------------------------------------------

ctx.ensureLyrics = (track, { force = false } = {}) => {
  if (!track || !track.trackId) return Promise.resolve(null);
  if (!force && !prefs.automaticLyrics) return Promise.resolve(null);
  const existing = local.getLyrics(track.trackId);
  if (existing && (existing.source === 'manual' || trackSyncLevel(existing) >= SYNC_LEVEL.wordSynced)) {
    return Promise.resolve(null);
  }
  if (ctx.lyricsInFlight.has(track.trackId)) return ctx.lyricsInFlight.get(track.trackId);

  const player = ctx.player;
  const audioDuration = player?.current?.trackId === track.trackId && player.duration > 0 ? player.duration : track.duration;

  const task = findLyrics(track, { audioDuration, transport })
    .then((record) => {
      if (!record || !hasUsableLyrics(record)) return null;
      const latest = local.getLyrics(track.trackId);
      if (latest && latest.source === 'manual') return null;
      if (latest && trackSyncLevel(latest) >= recordSyncLevel(record)) return null;
      const stored = recordToStoredLyrics(record, 'automatic');
      local.setLyrics(track.trackId, stored);
      if (ctx.lyricsController && ctx.lyricsController.currentTrackId() === track.trackId) {
        ctx.lyricsController.reloadIfTrack(track.trackId);
      }
      return stored;
    })
    .catch(() => null)
    .finally(() => {
      ctx.lyricsInFlight.delete(track.trackId);
    });
  ctx.lyricsInFlight.set(track.trackId, task);
  return task;
};

// ---- Boot ------------------------------------------------------------------

async function establish() {
  const api = new LocalApi({ local, request: catalogRequest });
  ctx.api = api;
  ctx.appInfo = { name: 'This PC' };
  ctx.appRuntime = electron?.info ? await electron.info().catch(() => null) : { isElectron: false };

  const store = new Store({ api, local });
  store.hydrate();
  const player = new Player({ api, local });
  ctx.store = store;
  ctx.player = player;
  ctx.catalogCache = new Map();
  ctx.route = { name: 'home' };
  ctx.navStack = [];
  ctx.connected = true;

  store.on('change', () => {
    if (ctx.connected) refreshView({ keepFocus: true });
  });

  player.on('state', () => {
    if (!ctx.connected) return;
    ctx.miniPlayer?.update();
  });
  player.on('track', () => {
    if (!ctx.connected) return;
    ctx.miniPlayer?.update();
  });
  player.on('error', (message) => {
    if (message) toast(message, { kind: 'error', timeout: 6000 });
  });
  player.on('trackStarted', (track) => {
    if (!track) return;
    store.recordPlay(track.trackId);
    ctx.ensureLyrics(track).catch(() => {});
  });
  player.on('progress', (progress) => {
    if (progress) store.saveProgress(progress);
  });

  renderOverlays();
  renderShellSafe();
  ensureMiniPlayer();

  store.refreshAll();
  store.loadFeatured();
}

function renderShellSafe() {
  mainArea = h('main', { class: 'main-area', id: 'main-area' });
  const shell = h('div', { class: 'app-shell' }, renderSidebarView(ctx), mainArea);
  mount(root, shell);
  refreshView({ resetScroll: true });
}

async function boot() {
  document.documentElement.dataset.theme = darkQuery.matches ? 'dark' : 'light';
  bgLayer.dataset.canvas = prefs.canvas || 'gradient';
  await mountGlass();
  applyPrefs();
  mount(root, h('div', { class: 'loading-row', style: { justifyContent: 'center', height: '100vh' } }, h('span', { class: 'spinner' }), 'Opening Lilt…'));

  if (!isElectron) {
    ctx.appRuntime = { isElectron: false };
  }
  await establish();
}

// Collect renderer errors so the headless smoke check can report them.
window.__liltErrors = [];
window.addEventListener('error', (event) => {
  window.__liltErrors.push(`error: ${event.message || event.error?.message || 'unknown'}`);
});
window.addEventListener('unhandledrejection', (event) => {
  window.__liltErrors.push(`rejection: ${event.reason?.message || String(event.reason)}`);
});

// A tiny diagnostic hook for the headless smoke test.
window.__lilt = {
  ctx,
  get ready() {
    return Boolean(ctx.connected);
  },
  get route() {
    return ctx.route?.name || 'loading';
  },
};

boot().catch((error) => {
  console.error('Lilt failed to start', error);
  mount(root, h('div', { class: 'connect-screen' },
    h('div', { class: 'connect-card glass-panel' },
      h('h1', { class: 'connect-title', text: 'Lilt could not start' }),
      h('p', { class: 'connect-text', text: cleanErrorMessage(error) })
    )
  ));
});
