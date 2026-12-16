// All Lilt screens: For You, Search, Library, Playlists, Artists, detail pages,
// Settings, Profile and the first-run Connect screen.

import { h, mount, iconSpan, cover, glassButton, circleButton, openModal, openMenu, confirmDialog, toast } from './dom.js';
import { icon } from './icons.js';
import {
  SONG_SORTS,
  albumGroups,
  artistGroups,
  artistMatches,
  sortTracks,
  searchTokens,
  matchesQuery,
  rankTitle,
} from './library.js';
import { formatLongTime, formatTime } from './settle.js';

const CANVAS_OPTIONS = [
  { id: 'paper', title: 'Paper' },
  { id: 'gradient', title: 'Gradient' },
  { id: 'grain', title: 'Grain' },
  { id: 'whiteToBlack', title: 'White to Black' },
  { id: 'ember', title: 'Ember' },
  { id: 'aurora', title: 'Aurora' },
];

const APPEARANCE_OPTIONS = [
  { id: 'system', title: 'System' },
  { id: 'light', title: 'Light' },
  { id: 'dark', title: 'Dark' },
];

// ---- Shared pieces ---------------------------------------------------------

function brandMark() {
  return h('div', { class: 'brand-mark', html: icon('waveform', 20) });
}

function detailSubtitle(track) {
  const parts = [];
  const artist = String(track.artist || '').trim();
  const album = String(track.album || '').trim();
  if (artist) parts.push(artist);
  if (album && !/^youtube music$/i.test(album) && !/^soundcloud$/i.test(album) && album !== artist) {
    parts.push(album);
  }
  return parts.join(' · ') || 'Unknown artist';
}

function playingWave(isPlaying) {
  return h('div', { class: 'playing-wave' + (isPlaying ? '' : ' is-paused') }, h('span'), h('span'), h('span'));
}

export function trackRow(ctx, track, options = {}) {
  const {
    queue = null,
    showIndex = null,
    contextPlaylistId = null,
    extraMenu = [],
    removeAction = null,
    removeLabel = 'Remove',
    subtitle = null,
    artistLink = null,
  } = options;
  const playQueue = queue || [track];
  const isCurrent = ctx.player.current?.trackId === track.trackId;
  const favorite = ctx.store.isFavorite(track.trackId);
  const saved = ctx.store.isSaved(track.trackId);

  const coverButton = h('button', {
    class: 'cover-btn',
    attrs: { type: 'button', 'aria-label': `Play ${track.title}`, title: `Play ${track.title}` },
    onClick: () => ctx.player.play(track, playQueue),
  }, cover({
    title: track.title,
    artist: track.artist,
    artworkURL: track.artworkURL,
    radius: 7,
    letterSize: 18,
    seed: track.title + track.artist,
    playBadge: true,
  }));

  let subEl;
  if (subtitle) {
    subEl = h('div', { class: 'track-sub', text: subtitle });
  } else {
    const parts = [];
    const artistName = String(track.artist || '').trim() || 'Unknown artist';
    const album = String(track.album || '').trim();
    const hasAlbum = album && !/^youtube music$/i.test(album) && !/^soundcloud$/i.test(album) && album !== artistName;
    const linkEnabled = artistLink ?? (saved && ctx.store.state.library.some((item) => artistMatches(item.artist, artistName)));
    if (linkEnabled && artistName !== 'Unknown artist') {
      parts.push(h('button', {
        attrs: { type: 'button', title: `Go to ${artistName}` },
        text: artistName,
        onClick: (event) => {
          event.stopPropagation();
          ctx.navigate('library-artist', { artist: artistName });
        },
      }));
    } else {
      parts.push(artistName);
    }
    if (hasAlbum) parts.push(` · ${album}`);
    subEl = h('div', { class: 'track-sub' }, parts);
  }

  const main = h('div', { class: 'track-main' },
    h('button', {
      class: 'track-title-btn',
      attrs: { type: 'button' },
      onClick: () => ctx.player.play(track, playQueue),
    }, h('span', { class: 'track-title', text: track.title })),
    subEl
  );

  const heartBtn = h('button', {
    class: `row-icon-btn ${favorite ? 'is-fav' : ''}`,
    attrs: { type: 'button', 'aria-label': favorite ? 'Remove favorite' : 'Favorite', title: favorite ? 'Remove favorite' : 'Favorite' },
    html: icon(favorite ? 'heart-fill' : 'heart', 16),
    onClick: async (event) => {
      event.stopPropagation();
      try {
        await ctx.store.toggleFavorite(track);
      } catch (error) {
        toast(error?.message || 'Could not update favorite.', { kind: 'error' });
      }
    },
  });

  const menuItems = [
    { label: 'Play', icon: 'play', action: () => ctx.player.play(track, playQueue) },
    { label: 'Play Next', icon: 'queue', action: () => ctx.player.playNext(track) },
    { label: 'Add to Queue', icon: 'plus', action: () => ctx.player.addToQueue(track) },
    { divider: true },
    {
      label: favorite ? 'Remove favorite' : 'Favorite',
      icon: favorite ? 'heart-fill' : 'heart',
      action: () => ctx.store.toggleFavorite(track),
    },
    saved
      ? { label: 'Remove from library', icon: 'trash', danger: true, action: () => ctx.store.removeTrack(track) }
      : { label: 'Save to library', icon: 'plus', action: () => ctx.store.saveTrack(track) },
  ];
  const playlists = ctx.store.state.playlists.slice(0, 8);
  if (playlists.length > 0) {
    menuItems.push({ divider: true });
    for (const playlist of playlists) {
      menuItems.push({
        label: `Add to ${playlist.name}`,
        icon: 'playlist',
        action: () => ctx.store.addToPlaylist(playlist.id, [track.trackId]),
      });
    }
  }
  if (extraMenu.length > 0) {
    menuItems.push({ divider: true });
    menuItems.push(...extraMenu);
  }
  if (removeAction) {
    menuItems.push({ divider: true });
    menuItems.push({ label: removeLabel, icon: 'trash', danger: true, action: removeAction });
  }

  const moreBtn = h('button', {
    class: 'row-icon-btn',
    attrs: { type: 'button', 'aria-label': 'More', title: 'More' },
    html: icon('more', 17),
    onClick: (event) => {
      event.stopPropagation();
      openMenu(moreBtn, menuItems);
    },
  });

  const row = h('div', { class: `track-row ${isCurrent ? 'is-current' : ''}` },
    showIndex != null ? h('span', { class: 'track-duration', style: { minWidth: '20px', textAlign: 'center' }, text: String(showIndex) }) : null,
    coverButton,
    main,
    isCurrent ? playingWave(ctx.player.isPlaying) : null,
    saved && !favorite ? h('span', { class: 'track-flag', html: icon('check-circle', 15) }) : null,
    heartBtn,
    h('span', { class: 'track-duration', text: formatLongTime(track.duration) }),
    moreBtn
  );
  return row;
}

function trackList(ctx, tracks, options = {}) {
  const rows = tracks.map((track, index) => {
    const row = trackRow(ctx, track, typeof options === 'function' ? options(track, index) : { ...options, showIndex: options.showIndex ? index + 1 : null });
    if (index < tracks.length - 1) {
      return h('div', {}, row, h('div', { class: 'divider' }));
    }
    return row;
  });
  return h('div', { class: 'track-list' }, rows);
}

function playlistTracks(ctx, playlist) {
  return playlist.items
    .map((item) => item.track || ctx.findTrack(item.trackId))
    .filter(Boolean);
}

function playlistArtwork(ctx, playlist, tracks, radius = 12) {
  if (playlist.coverURL) {
    return cover({ title: playlist.name, artworkURL: playlist.coverURL, radius, letterSize: 24 });
  }
  if (tracks.length === 0) {
    return h('div', { class: 'mosaic-empty', style: { borderRadius: `${radius}px` } }, iconSpan('playlist', 30));
  }
  if (tracks.length < 4) {
    const track = tracks.find((item) => item.artworkURL) || tracks[0];
    return cover({
      title: track.title,
      artist: track.artist,
      artworkURL: track.artworkURL,
      seed: track.title + track.artist,
      radius,
      letterSize: 24,
    });
  }
  const mosaic = h('div', { class: 'mosaic' });
  for (let i = 0; i < 4; i++) {
    const track = tracks[i];
    mosaic.appendChild(cover({
      title: track.title,
      artist: track.artist,
      artworkURL: track.artworkURL,
      seed: track.title + track.artist,
      radius: 0,
      letterSize: 16,
    }));
  }
  return h('div', { class: 'cover', style: { borderRadius: `${radius}px` } }, mosaic);
}

function playButton(ctx, label, tracks, { prominent = true, shuffled = false, open = true } = {}) {
  return glassButton({
    label,
    iconName: shuffled ? 'shuffle' : 'play',
    prominent,
    onClick: () => {
      if (!tracks || tracks.length === 0) {
        toast('There are no songs to play yet.');
        return;
      }
      let queue = [...tracks];
      if (shuffled) {
        for (let i = queue.length - 1; i > 0; i--) {
          const j = Math.floor(Math.random() * (i + 1));
          [queue[i], queue[j]] = [queue[j], queue[i]];
        }
      }
      if (ctx.player.isShuffled !== shuffled) ctx.player.toggleShuffle();
      ctx.player.play(queue[0], queue);
      if (open) ctx.openNowPlaying();
    },
  });
}

function errorBanner(message, onRetry) {
  return h('div', { class: 'error-banner' },
    iconSpan('wifi-off', 18),
    h('div', { style: { flex: '1' } },
      h('div', { class: 'error-title', text: 'Something went wrong' }),
      h('div', { class: 'error-body', text: message })
    ),
    onRetry ? glassButton({ label: 'Try Again', small: true, onClick: onRetry }) : null
  );
}

// ---- Sidebar ---------------------------------------------------------------

export function renderSidebar(ctx) {
  const { store, route, appInfo } = ctx;
  const navItems = [
    { id: 'home', label: 'For You', icon: 'sparkles' },
    { id: 'search', label: 'Search', icon: 'search' },
    { id: 'library', label: 'Library', icon: 'library' },
    { id: 'playlists', label: 'Playlists', icon: 'playlist' },
    { id: 'artists', label: 'Artists', icon: 'mic' },
  ];

  const nav = h('nav', { class: 'nav', attrs: { 'aria-label': 'Main' } });
  for (const item of navItems) {
    const active = route.name === item.id
      || (item.id === 'playlists' && route.name === 'playlist')
      || (item.id === 'artists' && route.name === 'library-artist')
      || (item.id === 'library' && (route.name === 'library-album' || route.name === 'library-artist'));
    nav.appendChild(h('button', {
      class: `nav-item ${active ? 'is-active' : ''}`,
      attrs: { type: 'button' },
      onClick: () => ctx.navigate(item.id),
    }, iconSpan(item.icon, 18), h('span', { text: item.label })));
  }

  const addPlaylistBtn = h('button', {
    attrs: { type: 'button', 'aria-label': 'New playlist', title: 'New playlist' },
    html: icon('plus', 14),
    onClick: () => openCreatePlaylistModal(ctx, { onCreated: (playlist) => ctx.navigate('playlist', { id: playlist.id }) }),
  });

  const playlistList = h('div', { class: 'sidebar-playlists' });
  if (store.state.playlists.length === 0) {
    playlistList.appendChild(h('div', { class: 'sidebar-empty', text: 'No playlists yet' }));
  } else {
    for (const playlist of store.state.playlists) {
      const active = route.name === 'playlist' && route.id === playlist.id;
      playlistList.appendChild(h('button', {
        class: `sidebar-playlist ${active ? 'is-active' : ''}`,
        attrs: { type: 'button', title: playlist.name },
        onClick: () => ctx.navigate('playlist', { id: playlist.id }),
      }, iconSpan('playlist', 14), h('span', { text: playlist.name })));
    }
  }

  const name = appInfo?.name || 'Lilt listener';
  const initial = (name.trim()[0] || 'L').toUpperCase();

  const footer = h('div', { class: 'sidebar-footer' },
    h('button', {
      class: 'sidebar-account',
      attrs: { type: 'button', title: 'Profile' },
      onClick: () => ctx.navigate('profile'),
    },
    h('div', { class: 'avatar', text: initial }),
    h('div', { style: { minWidth: '0' } },
      h('div', { class: 'sidebar-account-name', text: name }),
      h('div', { class: 'sidebar-account-sub', text: 'Lilt API v1 · Connected' })
    )),
    circleButton({
      iconName: 'gear',
      label: 'Settings',
      size: 34,
      onClick: () => ctx.navigate('settings'),
    })
  );

  return h('aside', { class: 'sidebar glass-panel' },
    h('div', { class: 'sidebar-brand' },
      brandMark(),
      h('div', {},
        h('div', { class: 'brand-name', text: 'Lilt' }),
        h('div', { class: 'brand-sub', text: 'DESKTOP' })
      )
    ),
    nav,
    h('div', { class: 'sidebar-label' }, h('span', { text: 'Playlists' }), addPlaylistBtn),
    playlistList,
    footer
  );
}

// ---- For You (home) --------------------------------------------------------

function shelf(title, items, onMore) {
  return h('section', { class: 'section' },
    h('div', { class: 'section-head' },
      h('h2', { class: 'section-title', text: title }),
      onMore ? h('div', { class: 'section-actions' }, glassButton({ label: 'Refresh', iconName: 'refresh', small: true, onClick: onMore })) : null
    ),
    h('div', { class: 'carousel' }, items)
  );
}

function songShelfCard(ctx, track, queue) {
  return h('button', {
    class: 'shelf-card',
    attrs: { type: 'button', title: `Play ${track.title}` },
    onClick: () => {
      ctx.player.play(track, queue);
      ctx.openNowPlaying();
    },
  },
  cover({ title: track.title, artist: track.artist, artworkURL: track.artworkURL, seed: track.title + track.artist, radius: 12, letterSize: 30 }),
  h('div', { class: 'shelf-title', text: track.title }),
  h('div', { class: 'shelf-sub', text: track.artist || 'Unknown artist' }));
}

function collectionShelfCard(ctx, collection) {
  return h('button', {
    class: `shelf-card ${collection.kind === 'artist' ? 'is-artist' : ''}`,
    attrs: { type: 'button', title: collection.title },
    onClick: () => ctx.navigate('catalog', { kind: collection.kind, browseId: collection.browseId, title: collection.title }),
  },
  cover({
    title: collection.title,
    artist: collection.subtitle,
    artworkURL: collection.artworkURL,
    seed: collection.title + (collection.kind === 'artist' ? '' : collection.subtitle),
    radius: collection.kind === 'artist' ? 80 : 12,
    letterSize: 30,
  }),
  h('div', { class: 'shelf-title', text: collection.title }),
  h('div', { class: 'shelf-sub', text: collection.subtitle || collection.kind }));
}

function skeletonShelf() {
  return h('div', { class: 'carousel' },
    Array.from({ length: 5 }, () => h('div', { style: { flex: '0 0 auto', width: '152px' } },
      h('div', { style: { width: '152px', height: '152px', borderRadius: '12px', background: 'color-mix(in srgb, var(--ink) 6%, transparent)' } }),
      h('div', { style: { width: '92px', height: '9px', borderRadius: '4px', marginTop: '10px', background: 'color-mix(in srgb, var(--ink) 8%, transparent)' } }),
      h('div', { style: { width: '60px', height: '7px', borderRadius: '4px', marginTop: '6px', background: 'color-mix(in srgb, var(--ink) 5%, transparent)' } })
    ))
  );
}

export function renderHome(ctx) {
  const { store } = ctx;
  const featured = store.state.featured;
  const shelves = store.homeShelves();
  const recentTracks = store.state.recent.map((item) => item.track).filter(Boolean);
  const loading = store.state.featuredLoading && featured.tracks.length === 0 && featured.albums.length === 0 && featured.artists.length === 0 && shelves.length === 0 && recentTracks.length === 0;

  const page = h('div', { class: 'page' },
    h('header', { class: 'page-header' },
      h('h1', { class: 'page-title', text: 'For You' }),
      h('div', { class: 'page-actions' },
        circleButton({
          iconName: 'refresh',
          label: 'Refresh For You',
          size: 38,
          onClick: () => {
            store.refreshAll();
            store.loadFeatured({ force: true });
          },
        })
      )
    )
  );

  if (store.state.error) {
    page.appendChild(errorBanner(store.state.error, () => store.refreshAll()));
  }
  if (store.state.featuredError && !loading) {
    page.appendChild(errorBanner(store.state.featuredError, () => store.loadFeatured({ force: true })));
  }

  if (loading) {
    page.appendChild(h('div', { class: 'section' },
      h('div', { class: 'section-head' }, h('h2', { class: 'section-title', text: 'Top Songs' })),
      h('div', { class: 'loading-row' }, h('span', { class: 'spinner' }), 'Loading For You…')
    ));
    page.appendChild(skeletonShelf());
    return page;
  }

  if (featured.tracks.length > 0) {
    page.appendChild(shelf('Top Songs', featured.tracks.slice(0, 10).map((track) => songShelfCard(ctx, track, featured.tracks))));
  }
  if (featured.albums.length > 0) {
    page.appendChild(shelf('Top Albums', featured.albums.slice(0, 8).map((album) => collectionShelfCard(ctx, album))));
  }
  if (featured.artists.length > 0) {
    page.appendChild(shelf('Artists', featured.artists.slice(0, 6).map((artist) => collectionShelfCard(ctx, artist))));
  }
  if (recentTracks.length > 0) {
    const queue = recentTracks;
    page.appendChild(shelf('Jump Back In', recentTracks.slice(0, 10).map((track) => songShelfCard(ctx, track, queue))));
  }
  for (const group of shelves) {
    page.appendChild(shelf(group.title, group.tracks.slice(0, 12).map((track) => songShelfCard(ctx, track, group.tracks))));
  }

  if (featured.tracks.length === 0 && featured.albums.length === 0 && featured.artists.length === 0 && shelves.length === 0 && recentTracks.length === 0) {
    page.appendChild(h('div', { class: 'empty-state' },
      iconSpan('sparkles', 28, 'empty-icon'),
      h('div', { class: 'empty-title', text: 'The catalog is quiet right now.' }),
      h('div', { class: 'empty-note', text: 'Check your connection and the catalog will fill in again.' }),
      glassButton({ label: 'Try Again', iconName: 'refresh', prominent: true, onClick: () => store.loadFeatured({ force: true }) })
    ));
  }

  return page;
}

// ---- Search ----------------------------------------------------------------

export function renderSearch(ctx) {
  const { store } = ctx;
  const search = ctx.viewState.search;
  const verifiedOnly = ctx.prefs.verifiedOnly;

  const resultsHost = h('div', { id: 'search-results' });
  const input = h('input', {
    id: 'search-input',
    attrs: { type: 'text', placeholder: 'Artists, songs, albums, playlists', autocomplete: 'off', spellcheck: 'false', 'aria-label': 'Search' },
  });
  input.value = search.query;

  const verifiedBtn = circleButton({
    iconName: 'check-circle',
    label: verifiedOnly ? 'Verified only: on' : 'Verified only: off',
    size: 30,
    className: verifiedOnly ? 'is-active' : 'is-muted',
    onClick: () => {
      ctx.prefs.verifiedOnly = !ctx.prefs.verifiedOnly;
      ctx.local.setPrefs({ verifiedOnly: ctx.prefs.verifiedOnly });
      verifiedBtn.className = `glass-circle is-interactive circle-btn glass-btn ${ctx.prefs.verifiedOnly ? 'is-active' : 'is-muted'}`;
      verifiedBtn.setAttribute('aria-label', ctx.prefs.verifiedOnly ? 'Verified only: on' : 'Verified only: off');
      renderResults();
    },
  });

  const clearBtn = circleButton({
    iconName: 'x',
    label: 'Clear search',
    size: 28,
    onClick: () => {
      input.value = '';
      search.query = '';
      search.results = null;
      search.error = null;
      search.loading = false;
      clearTimeout(debounceTimer);
      clearBtn.hidden = true;
      renderResults();
      input.focus();
    },
  });
  clearBtn.hidden = search.query.length === 0;

  const field = h('div', { class: 'search-field glass-pill' },
    iconSpan('search', 16),
    input,
    verifiedBtn,
    clearBtn
  );

  let debounceTimer = null;
  let requestSerial = 0;

  async function performSearch(rawQuery) {
    const query = rawQuery.trim();
    const serial = ++requestSerial;
    search.query = rawQuery;
    if (query.length < 2) {
      search.results = null;
      search.loading = false;
      search.error = null;
      renderResults();
      return;
    }
    search.loading = true;
    search.error = null;
    paintResults();
    try {
      const results = await store.search(query);
      if (serial !== requestSerial) return;
      search.results = results;
      search.loading = false;
      paintResults();
    } catch (error) {
      if (serial !== requestSerial) return;
      if (ctx.handleAuthError(error)) return;
      search.loading = false;
      search.error = error?.message || 'The search could not be completed.';
      search.results = null;
      paintResults();
    }
  }

  function remember(query) {
    const trimmed = query.trim();
    if (!trimmed) return;
    const next = [trimmed, ...ctx.local.getSearches().filter((item) => item !== trimmed)].slice(0, 10);
    ctx.local.setSearches(next);
  }

  function paintResults() {
    if (resultsHost.isConnected) {
      renderResults();
    } else if (ctx.connected && ctx.route.name === 'search') {
      ctx.refreshView({ keepFocus: true });
    }
  }

  function renderResults() {
    if (!resultsHost.isConnected) return;
    const host = resultsHost;
    mount(host);
    const query = search.query.trim();

    if (query.length === 0) {
      const recents = ctx.local.getSearches();
      if (recents.length > 0) {
        host.appendChild(h('section', { class: 'section' },
          h('div', { class: 'section-head' },
            h('h2', { class: 'section-title', text: 'Recent' }),
            h('div', { class: 'section-actions' },
              glassButton({
                label: 'Clear',
                iconName: 'x',
                small: true,
                onClick: () => {
                  ctx.local.setSearches([]);
                  renderResults();
                },
              })
            )
          ),
          h('div', { class: 'chip-row' }, recents.map((term) => h('button', {
            class: 'chip glass-pill is-interactive',
            attrs: { type: 'button' },
            text: term,
            onClick: () => {
              input.value = term;
              clearBtn.hidden = false;
              search.query = term;
              performSearch(term);
            },
          })))
        ));
      }
      host.appendChild(h('div', { class: 'search-hint' },
        h('h2', { text: 'Find anything.' }),
        h('div', { class: 'muted', text: 'Your saved songs, and the whole catalog.' })
      ));
      return;
    }

    if (search.loading) {
      host.appendChild(h('div', { class: 'loading-row' }, h('span', { class: 'spinner' }), `Searching for “${query}”…`));
      return;
    }
    if (search.error) {
      host.appendChild(errorBanner(search.error, () => performSearch(search.query)));
      return;
    }
    const results = search.results;
    if (!results) return;

    // Local library matches first.
    const tokens = searchTokens(query);
    const localMatches = store.state.library
      .filter((track) => matchesQuery(tokens, [track.title, track.artist, track.album]))
      .sort((a, b) => rankTitle(a.title, query) - rankTitle(b.title, query))
      .slice(0, 5);
    if (localMatches.length > 0) {
      host.appendChild(h('section', { class: 'section' },
        h('div', { class: 'section-head' },
          h('h2', { class: 'section-title', text: 'In your library' }),
          h('span', { class: 'section-meta', text: String(localMatches.length) })
        ),
        trackList(ctx, localMatches, { queue: localMatches })
      ));
    }

    const tracks = verifiedOnly ? results.tracks.filter((track) => track.verified) : results.tracks;
    if (tracks.length > 0) {
      host.appendChild(h('section', { class: 'section' },
        h('div', { class: 'section-head' },
          h('h2', { class: 'section-title', text: 'Songs' }),
          h('span', { class: 'section-meta', text: String(tracks.length) })
        ),
        trackList(ctx, tracks, { queue: tracks })
      ));
    }

    if (results.albums.length > 0) {
      host.appendChild(h('section', { class: 'section' },
        h('div', { class: 'section-head' }, h('h2', { class: 'section-title', text: 'Albums' })),
        h('div', { class: 'grid-cards' }, results.albums.map((album) => h('button', {
          class: 'tile',
          attrs: { type: 'button' },
          onClick: () => ctx.navigate('catalog', { kind: 'album', browseId: album.browseId, title: album.title }),
        },
        h('div', { class: 'tile-cover-wrap' },
          cover({ title: album.title, artist: album.subtitle, artworkURL: album.artworkURL, seed: album.title + album.subtitle, radius: 12, letterSize: 34 })),
        h('div', { class: 'tile-title', text: album.title }),
        h('div', { class: 'tile-sub', text: album.subtitle || 'Album' }))))
      ));
    }

    if (results.artists.length > 0) {
      host.appendChild(h('section', { class: 'section' },
        h('div', { class: 'section-head' }, h('h2', { class: 'section-title', text: 'Artists' })),
        h('div', { class: 'grid-cards' }, results.artists.map((artist) => h('button', {
          class: 'tile is-artist',
          attrs: { type: 'button' },
          onClick: () => ctx.navigate('catalog', { kind: 'artist', browseId: artist.browseId, title: artist.title }),
        },
        h('div', { class: 'tile-cover-wrap' },
          cover({ title: artist.title, artworkURL: artist.artworkURL, seed: artist.title, radius: 80, letterSize: 34 })),
        h('div', { class: 'tile-title', text: artist.title }),
        h('div', { class: 'tile-sub', text: artist.subtitle || 'Artist' }))))
      ));
    }

    if (results.playlists.length > 0) {
      host.appendChild(h('section', { class: 'section' },
        h('div', { class: 'section-head' }, h('h2', { class: 'section-title', text: 'Playlists' })),
        h('div', { class: 'grid-cards' }, results.playlists.map((playlist) => h('button', {
          class: 'tile',
          attrs: { type: 'button' },
          onClick: () => ctx.navigate('catalog', { kind: 'playlist', browseId: playlist.browseId, title: playlist.title }),
        },
        h('div', { class: 'tile-cover-wrap' },
          cover({ title: playlist.title, artist: playlist.subtitle, artworkURL: playlist.artworkURL, seed: playlist.title + playlist.subtitle, radius: 12, letterSize: 34 })),
        h('div', { class: 'tile-title', text: playlist.title }),
        h('div', { class: 'tile-sub', text: playlist.subtitle || 'Playlist' }))))
      ));
    }

    if (localMatches.length === 0 && tracks.length === 0 && results.albums.length === 0 && results.artists.length === 0 && results.playlists.length === 0) {
      host.appendChild(h('div', { class: 'empty-state' },
        iconSpan('search', 26, 'empty-icon'),
        h('div', { class: 'empty-title', text: `No results for “${query}”.` }),
        h('div', { class: 'empty-note', text: verifiedOnly ? 'Try turning off Verified only, or check the spelling.' : 'Check the spelling and try again.' })
      ));
    }
  }

  input.addEventListener('input', () => {
    clearBtn.hidden = input.value.length === 0;
    search.query = input.value;
    clearTimeout(debounceTimer);
    const value = input.value;
    debounceTimer = setTimeout(() => performSearch(value), 300);
  });
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      clearTimeout(debounceTimer);
      remember(input.value);
      performSearch(input.value);
    }
  });

  const page = h('div', { class: 'page' },
    h('header', { class: 'page-header' }, h('h1', { class: 'page-title', text: 'Search' })),
    field,
    resultsHost
  );

  renderResults();
  requestAnimationFrame(() => {
    if (input.isConnected && document.activeElement !== input) input.focus();
  });
  return page;
}

// ---- Library ---------------------------------------------------------------

export function renderLibrary(ctx) {
  const { store } = ctx;
  const view = ctx.viewState;
  const section = ctx.prefs.librarySection || 'songs';
  const sort = ctx.prefs.librarySort || 'recentlyAdded';
  const query = view.libraryQuery || '';
  const tokens = searchTokens(query);
  const isSearching = tokens.length > 0;

  const sorted = sortTracks(store.state.library, sort, store.state.plays);
  const albums = albumGroups(store.state.library);
  const artists = artistGroups(store.state.library);
  const playlists = store.state.playlists;

  const matches = (...fields) => !isSearching || matchesQuery(tokens, fields);
  const filteredTracks = sorted.filter((track) => matches(track.title, track.artist, track.album));
  const filteredAlbums = albums.filter((album) => matches(album.title, album.artist));
  const filteredArtists = artists.filter((artist) => matches(artist.name));
  const filteredPlaylists = playlists.filter((playlist) => matches(playlist.name));

  const page = h('div', { class: 'page' },
    h('header', { class: 'page-header' },
      h('h1', { class: 'page-title', text: 'Library' }),
      h('div', { class: 'page-actions' },
        circleButton({ iconName: 'refresh', label: 'Refresh library', size: 38, onClick: () => store.refreshLibrary() }),
        glassButton({
          label: 'New playlist',
          iconName: 'plus',
          small: true,
          onClick: () => openCreatePlaylistModal(ctx, { onCreated: (playlist) => ctx.navigate('playlist', { id: playlist.id }) }),
        })
      )
    )
  );

  if (store.state.error) {
    page.appendChild(errorBanner(store.state.error, () => store.refreshLibrary()));
  }

  const hasContent = store.state.library.length > 0 || playlists.length > 0;
  if (!hasContent && !store.state.loading) {
    page.appendChild(h('div', { class: 'empty-state' },
      iconSpan('library', 28, 'empty-icon'),
      h('div', { class: 'empty-title', text: 'Nothing here yet.' }),
      h('div', { class: 'empty-note', text: 'Search the catalog and save songs to start your library.' }),
      glassButton({ label: 'Find music', iconName: 'search', prominent: true, onClick: () => ctx.navigate('search') })
    ));
    return page;
  }

  const searchInput = h('input', {
    id: 'library-search',
    attrs: { type: 'text', placeholder: 'Search your library', autocomplete: 'off', spellcheck: 'false', 'aria-label': 'Search your library' },
  });
  searchInput.value = query;
  let searchTimer = null;
  searchInput.addEventListener('input', () => {
    view.libraryQuery = searchInput.value;
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => ctx.refreshView({ keepFocus: true }), 120);
  });
  const searchField = h('div', { class: 'search-field glass-pill', style: { marginBottom: '12px' } },
    iconSpan('search', 15),
    searchInput,
    query
      ? circleButton({
        iconName: 'x',
        label: 'Clear library search',
        size: 28,
        onClick: () => {
          view.libraryQuery = '';
          ctx.refreshView();
        },
      })
      : null
  );
  page.appendChild(searchField);

  const chips = h('div', { class: 'chip-row', style: { marginBottom: '16px' } });
  for (const item of [
    { id: 'songs', title: 'Songs' },
    { id: 'playlists', title: 'Playlists' },
    { id: 'albums', title: 'Albums' },
    { id: 'artists', title: 'Artists' },
  ]) {
    const selected = section === item.id;
    chips.appendChild(h('button', {
      class: `chip ${selected ? 'is-selected' : 'glass-pill is-interactive'}`,
      attrs: { type: 'button', 'aria-pressed': selected ? 'true' : 'false' },
      text: item.title,
      onClick: () => {
        if (selected) return;
        ctx.prefs.librarySection = item.id;
        ctx.local.setPrefs({ librarySection: item.id });
        ctx.refreshView();
      },
    }));
  }
  page.appendChild(chips);

  const counts = {
    songs: filteredTracks.length,
    playlists: filteredPlaylists.length,
    albums: filteredAlbums.length,
    artists: filteredArtists.length,
  };
  const titles = { songs: 'Songs', playlists: 'Playlists', albums: 'Albums', artists: 'Artists' };

  const head = h('div', { class: 'section-head', style: { marginBottom: '8px' } },
    h('h2', { class: 'section-title', text: titles[section] }),
    h('span', { class: 'section-meta', text: String(counts[section]) })
  );

  if (section === 'songs') {
    const sortSelect = h('select', { class: 'select', attrs: { 'aria-label': 'Sort songs' } });
    for (const option of SONG_SORTS) {
      const opt = h('option', { text: option.title, value: option.id });
      if (option.id === sort) opt.selected = true;
      sortSelect.appendChild(opt);
    }
    sortSelect.addEventListener('change', () => {
      ctx.prefs.librarySort = sortSelect.value;
      ctx.local.setPrefs({ librarySort: sortSelect.value });
      ctx.refreshView();
    });
    head.appendChild(h('div', { class: 'section-actions' },
      circleButton({
        iconName: 'play',
        label: 'Play all songs',
        size: 30,
        onClick: () => {
          if (filteredTracks.length === 0) return;
          if (ctx.player.isShuffled) ctx.player.toggleShuffle();
          ctx.player.play(filteredTracks[0], filteredTracks);
        },
      }),
      circleButton({
        iconName: 'shuffle',
        label: 'Shuffle all songs',
        size: 30,
        onClick: () => {
          if (filteredTracks.length === 0) return;
          if (!ctx.player.isShuffled) ctx.player.toggleShuffle();
          ctx.player.play(filteredTracks[0], filteredTracks);
        },
      }),
      sortSelect
    ));
  }
  page.appendChild(head);

  if (section === 'songs') {
    if (filteredTracks.length === 0) {
      page.appendChild(h('div', { class: 'empty-note', style: { padding: '6px 0' }, text: isSearching ? `No songs match “${query.trim()}”.` : 'Songs will appear here once you save music.' }));
    } else {
      page.appendChild(trackList(ctx, filteredTracks, { queue: filteredTracks }));
    }
  }

  if (section === 'playlists') {
    if (filteredPlaylists.length === 0 && !isSearching) {
      page.appendChild(h('div', { class: 'empty-state' },
        iconSpan('playlist', 28, 'empty-icon'),
        h('div', { class: 'empty-title', text: 'No playlists yet' }),
        h('div', { class: 'empty-note', text: 'Create a playlist from your saved songs and it stays in your library.' }),
        glassButton({ label: 'New Playlist', iconName: 'plus', prominent: true, onClick: () => openCreatePlaylistModal(ctx) })
      ));
    } else {
      const grid = h('div', { class: 'grid-tiles' });
      for (const playlist of filteredPlaylists) {
        const tracks = playlistTracks(ctx, playlist);
        grid.appendChild(h('button', {
          class: 'tile',
          attrs: { type: 'button' },
          onClick: () => ctx.navigate('playlist', { id: playlist.id }),
        },
        h('div', { class: 'tile-cover-wrap' }, playlistArtwork(ctx, playlist, tracks, 12)),
        h('div', { class: 'tile-title', text: playlist.name }),
        h('div', { class: 'tile-sub', text: tracks.length === 1 ? '1 song' : `${tracks.length} songs` })));
      }
      if (!isSearching) {
        grid.appendChild(h('button', {
          class: 'tile new-playlist-tile',
          attrs: { type: 'button' },
          onClick: () => openCreatePlaylistModal(ctx),
        },
        h('div', { class: 'new-playlist-box', html: icon('plus', 26) }),
        h('div', { class: 'tile-title', text: 'New playlist' }),
        h('div', { class: 'tile-sub', text: 'Start a collection' })));
      }
      page.appendChild(grid);
      if (filteredPlaylists.length === 0) {
        page.appendChild(h('div', { class: 'empty-note', text: `No playlists match “${query.trim()}”.` }));
      }
    }
  }

  if (section === 'albums') {
    if (filteredAlbums.length === 0) {
      page.appendChild(h('div', { class: 'empty-note', style: { padding: '6px 0' }, text: isSearching ? `No albums match “${query.trim()}”.` : 'Albums will appear here once your songs have album details.' }));
    } else {
      page.appendChild(h('div', { class: 'grid-tiles' }, filteredAlbums.map((album) => h('button', {
        class: 'tile',
        attrs: { type: 'button' },
        onClick: () => ctx.navigate('library-album', { id: album.id }),
      },
      h('div', { class: 'tile-cover-wrap' }, cover({ title: album.title, artist: album.artist, artworkURL: album.artworkURL, seed: album.title + album.artist, radius: 12, letterSize: 30 })),
      h('div', { class: 'tile-title', text: album.title }),
      h('div', { class: 'tile-sub', text: `${album.artist} · ${album.tracks.length === 1 ? '1 song' : `${album.tracks.length} songs`}` })))));
    }
  }

  if (section === 'artists') {
    if (filteredArtists.length === 0) {
      page.appendChild(h('div', { class: 'empty-note', style: { padding: '6px 0' }, text: isSearching ? `No artists match “${query.trim()}”.` : 'Artists will appear here once your songs have artist details.' }));
    } else {
      page.appendChild(h('div', { class: 'grid-tiles' }, filteredArtists.map((artist) => h('button', {
        class: 'tile is-artist',
        attrs: { type: 'button' },
        onClick: () => ctx.navigate('library-artist', { artist: artist.name }),
      },
      h('div', { class: 'tile-cover-wrap' }, cover({ title: artist.name, artworkURL: artist.artworkURL, seed: artist.name, radius: 80, letterSize: 30 })),
      h('div', { class: 'tile-title', style: { textAlign: 'center' }, text: artist.name }),
      h('div', { class: 'tile-sub', style: { textAlign: 'center' }, text: artist.count === 1 ? '1 song' : `${artist.count} songs` })))));
    }
  }

  return page;
}

// ---- Playlists & Artists pages ---------------------------------------------

export function renderPlaylists(ctx) {
  const { store } = ctx;
  const page = h('div', { class: 'page' },
    h('header', { class: 'page-header' },
      h('h1', { class: 'page-title', text: 'Playlists' }),
      h('div', { class: 'page-actions' },
        glassButton({ label: 'New playlist', iconName: 'plus', prominent: true, onClick: () => openCreatePlaylistModal(ctx, { onCreated: (playlist) => ctx.navigate('playlist', { id: playlist.id }) }) })
      )
    )
  );
  if (store.state.playlists.length === 0) {
    page.appendChild(h('div', { class: 'empty-state' },
      iconSpan('playlist', 28, 'empty-icon'),
      h('div', { class: 'empty-title', text: 'No playlists yet' }),
      h('div', { class: 'empty-note', text: 'Create a playlist from your saved songs and it stays in your library.' }),
      glassButton({ label: 'New Playlist', iconName: 'plus', prominent: true, onClick: () => openCreatePlaylistModal(ctx, { onCreated: (playlist) => ctx.navigate('playlist', { id: playlist.id }) }) })
    ));
    return page;
  }
  const grid = h('div', { class: 'grid-tiles' });
  for (const playlist of store.state.playlists) {
    const tracks = playlistTracks(ctx, playlist);
    grid.appendChild(h('button', {
      class: 'tile',
      attrs: { type: 'button' },
      onClick: () => ctx.navigate('playlist', { id: playlist.id }),
    },
    h('div', { class: 'tile-cover-wrap' }, playlistArtwork(ctx, playlist, tracks, 12)),
    h('div', { class: 'tile-title', text: playlist.name }),
    h('div', { class: 'tile-sub', text: tracks.length === 1 ? '1 song' : `${tracks.length} songs` })));
  }
  page.appendChild(grid);
  return page;
}

export function renderArtists(ctx) {
  const { store } = ctx;
  const artists = artistGroups(store.state.library);
  const page = h('div', { class: 'page' },
    h('header', { class: 'page-header' }, h('h1', { class: 'page-title', text: 'Artists' }))
  );
  if (artists.length === 0) {
    page.appendChild(h('div', { class: 'empty-state' },
      iconSpan('mic', 28, 'empty-icon'),
      h('div', { class: 'empty-title', text: 'No artists yet' }),
      h('div', { class: 'empty-note', text: 'Save songs to your library and their artists appear here.' }),
      glassButton({ label: 'Find music', iconName: 'search', prominent: true, onClick: () => ctx.navigate('search') })
    ));
    return page;
  }
  page.appendChild(h('div', { class: 'grid-tiles' }, artists.map((artist) => h('button', {
    class: 'tile is-artist',
    attrs: { type: 'button' },
    onClick: () => ctx.navigate('library-artist', { artist: artist.name }),
  },
  h('div', { class: 'tile-cover-wrap' }, cover({ title: artist.name, artworkURL: artist.artworkURL, seed: artist.name, radius: 80, letterSize: 30 })),
  h('div', { class: 'tile-title', style: { textAlign: 'center' }, text: artist.name }),
  h('div', { class: 'tile-sub', style: { textAlign: 'center' }, text: artist.count === 1 ? '1 song' : `${artist.count} songs` })))));
  return page;
}

function backHeader(ctx, titleText, actions = []) {
  return h('header', { class: 'page-header' },
    circleButton({ iconName: 'chevron-left', label: 'Back', size: 38, onClick: () => ctx.back() }),
    h('h1', { class: 'page-title', text: titleText }),
    h('div', { class: 'page-actions' }, actions)
  );
}

export function renderPlaylistDetail(ctx) {
  const { store } = ctx;
  const playlist = store.playlistById(ctx.route.id);
  if (!playlist) {
    return h('div', { class: 'page' },
      backHeader(ctx, 'Playlist'),
      h('div', { class: 'empty-state' },
        h('div', { class: 'empty-title', text: 'Playlist not found.' }),
        h('div', { class: 'empty-note', text: 'It may have been deleted on another device.' })
      )
    );
  }

  const tracks = playlistTracks(ctx, playlist);
  const totalSeconds = tracks.reduce((sum, track) => sum + (Number(track.duration) || 0), 0);
  const minutes = Math.max(1, Math.round(totalSeconds / 60));

  const moreBtn = circleButton({ iconName: 'more', label: 'Playlist options', size: 38 });
  moreBtn.addEventListener('click', () => openMenu(moreBtn, [
    { label: 'Rename playlist', icon: 'search', action: () => openRenamePlaylistModal(ctx, playlist) },
    {
      label: 'Delete playlist',
      icon: 'trash',
      danger: true,
      action: async () => {
        const ok = await confirmDialog({
          title: 'Delete this playlist?',
          message: `“${playlist.name}” will be removed. The songs stay in your library.`,
          confirmLabel: 'Delete',
          danger: true,
        });
        if (!ok) return;
        try {
          await store.deletePlaylist(playlist.id);
          toast('Playlist deleted');
          ctx.navigate('playlists');
        } catch (error) {
          toast(error?.message || 'Could not delete the playlist.', { kind: 'error' });
        }
      },
    },
  ]));

  const page = h('div', { class: 'page' },
    backHeader(ctx, 'Playlist', [
      circleButton({ iconName: 'refresh', label: 'Refresh playlist', size: 38, onClick: () => store.refreshPlaylist(playlist.id).catch((error) => toast(error?.message || 'Could not refresh.', { kind: 'error' })) }),
      moreBtn,
    ]),
    h('div', { class: 'detail-hero' },
      h('div', { class: 'cover detail-art', style: { borderRadius: '18px', boxShadow: '0 20px 46px rgba(0,0,0,.22)' } }, playlistArtwork(ctx, playlist, tracks, 18)),
      h('div', { class: 'detail-info' },
        h('div', { class: 'detail-kind', text: 'PLAYLIST' }),
        h('h2', { class: 'detail-title', text: playlist.name }),
        playlist.description ? h('div', { class: 'detail-description', text: playlist.description }) : null,
        h('div', { class: 'detail-sub', text: `${tracks.length === 1 ? '1 song' : `${tracks.length} songs`} · ${minutes} min` }),
        h('div', { class: 'detail-actions' },
          playButton(ctx, 'Play', tracks),
          playButton(ctx, 'Shuffle', tracks, { prominent: false, shuffled: true }),
          glassButton({ label: 'Add Songs', iconName: 'plus', onClick: () => openAddSongsModal(ctx, playlist.id) })
        )
      )
    )
  );

  if (tracks.length === 0) {
    page.appendChild(h('div', { class: 'empty-state' },
      iconSpan('music', 26, 'empty-icon'),
      h('div', { class: 'empty-note', text: 'This playlist is empty. Add songs from your library.' }),
      glassButton({ label: 'Add Songs', iconName: 'plus', prominent: true, onClick: () => openAddSongsModal(ctx, playlist.id) })
    ));
    return page;
  }

  page.appendChild(h('div', { class: 'track-list' }, tracks.map((track, index) => {
    const row = trackRow(ctx, track, {
      queue: tracks,
      showIndex: index + 1,
      removeAction: async () => {
        try {
          await store.removeFromPlaylist(playlist.id, track.trackId);
          toast('Removed from playlist');
        } catch (error) {
          toast(error?.message || 'Could not remove the song.', { kind: 'error' });
        }
      },
      removeLabel: 'Remove from playlist',
      extraMenu: [
        {
          label: 'Move up',
          icon: 'arrow-up',
          disabled: index === 0,
          action: () => store.movePlaylistItem(playlist.id, index, index - 1).catch((error) => toast(error?.message || 'Could not reorder.', { kind: 'error' })),
        },
        {
          label: 'Move down',
          icon: 'arrow-down',
          disabled: index === tracks.length - 1,
          action: () => store.movePlaylistItem(playlist.id, index, index + 1).catch((error) => toast(error?.message || 'Could not reorder.', { kind: 'error' })),
        },
      ],
    });
    return index < tracks.length - 1 ? h('div', {}, row, h('div', { class: 'divider' })) : row;
  })));
  return page;
}

export function renderLibraryAlbum(ctx) {
  const { store } = ctx;
  const album = albumGroups(store.state.library).find((item) => item.id === ctx.route.id);
  if (!album) {
    return h('div', { class: 'page' },
      backHeader(ctx, 'Album'),
      h('div', { class: 'empty-state' }, h('div', { class: 'empty-title', text: 'Album not found.' }))
    );
  }
  const tracks = album.tracks;
  return h('div', { class: 'page' },
    backHeader(ctx, 'Album'),
    h('div', { class: 'detail-hero' },
      h('div', { class: 'detail-art' }, cover({ title: album.title, artist: album.artist, artworkURL: album.artworkURL, seed: album.title + album.artist, radius: 18, letterSize: 56 })),
      h('div', { class: 'detail-info' },
        h('div', { class: 'detail-kind', text: 'ALBUM' }),
        h('h2', { class: 'detail-title', text: album.title }),
        h('div', { class: 'detail-sub', text: `${album.artist} · ${tracks.length === 1 ? '1 song' : `${tracks.length} songs`}` }),
        h('div', { class: 'detail-actions' },
          playButton(ctx, 'Play', tracks),
          playButton(ctx, 'Shuffle', tracks, { prominent: false, shuffled: true })
        )
      )
    ),
    trackList(ctx, tracks, { queue: tracks })
  );
}

export function renderLibraryArtist(ctx) {
  const { store } = ctx;
  const artistName = ctx.route.artist;
  const tracks = store.state.library.filter((track) => artistMatches(track.artist, artistName));
  const artworkURL = tracks.find((track) => track.artworkURL)?.artworkURL || null;
  const albums = albumGroups(tracks);
  const totalMinutes = Math.max(1, Math.round(tracks.reduce((sum, track) => sum + (Number(track.duration) || 0), 0) / 60));

  const page = h('div', { class: 'page' },
    backHeader(ctx, 'Artist'),
    h('div', { class: 'detail-hero is-artist' },
      h('div', { class: 'detail-art' }, cover({ title: artistName, artworkURL, seed: artistName, radius: 90, letterSize: 48 })),
      h('div', { class: 'detail-info' },
        h('div', { class: 'detail-kind', text: 'ARTIST' }),
        h('h2', { class: 'detail-title', text: artistName }),
        h('div', { class: 'detail-sub', text: `${tracks.length === 1 ? '1 song' : `${tracks.length} songs`} · ${totalMinutes} min` }),
        h('div', { class: 'detail-actions' },
          playButton(ctx, 'Play', tracks),
          playButton(ctx, 'Shuffle', tracks, { prominent: false, shuffled: true })
        )
      )
    )
  );

  if (albums.length > 0) {
    page.appendChild(h('section', { class: 'section' },
      h('div', { class: 'section-head' }, h('h2', { class: 'section-title', text: 'Albums' })),
      h('div', { class: 'carousel' }, albums.map((album) => h('button', {
        class: 'shelf-card',
        attrs: { type: 'button' },
        onClick: () => ctx.navigate('library-album', { id: album.id }),
      },
      cover({ title: album.title, artist: album.artist, artworkURL: album.artworkURL, seed: album.title + album.artist, radius: 12, letterSize: 30 }),
      h('div', { class: 'shelf-title', text: album.title }),
      h('div', { class: 'shelf-sub', text: `${album.tracks.length === 1 ? '1 song' : `${album.tracks.length} songs`}` }))))
    ));
  }

  if (tracks.length === 0) {
    page.appendChild(h('div', { class: 'empty-note', text: 'No songs by this artist.' }));
  } else {
    page.appendChild(h('div', { class: 'section-head' },
      h('h2', { class: 'section-title', text: 'All songs' }),
      h('span', { class: 'section-meta', text: String(tracks.length) })
    ));
    page.appendChild(trackList(ctx, tracks, { queue: tracks }));
  }
  return page;
}

// ---- Catalog collection detail ---------------------------------------------

export function renderCatalogCollection(ctx) {
  const { kind, browseId } = ctx.route;
  const key = `${kind}:${browseId}`;
  const cached = ctx.catalogCache.get(key);

  const page = h('div', { class: 'page' });

  function load(force = false) {
    if (!force && cached && cached.collection) return;
    if (cached?.loading) return;
    const entry = { ...(cached || {}), loading: true, error: null };
    ctx.catalogCache.set(key, entry);
    ctx.store.loadCollection(kind, browseId).then((collection) => {
      ctx.catalogCache.set(key, { collection, loading: false, error: null, allowDownload: false });
      if (page.isConnected) paint();
    }).catch((error) => {
      if (ctx.handleAuthError(error)) return;
      ctx.catalogCache.set(key, { loading: false, error: error?.message || 'That catalog page could not be loaded.' });
      if (page.isConnected) paint();
    });
    if (page.isConnected) paint();
  }

  function paint() {
    const entry = ctx.catalogCache.get(key);
    const collection = entry?.collection;
    const headerTitle = collection?.title || ctx.route.title || (kind === 'artist' ? 'Artist' : kind === 'playlist' ? 'Playlist' : 'Album');
    mount(page);
    page.appendChild(backHeader(ctx, headerTitle));

    if (entry?.loading && !collection) {
      page.appendChild(h('div', { class: 'loading-row' }, h('span', { class: 'spinner' }), 'Loading…'));
      return;
    }
    if (entry?.error && !collection) {
      page.appendChild(errorBanner(entry.error, () => load(true)));
      return;
    }
    if (!collection) return;

    const tracks = collection.tracks || [];
    const isArtist = kind === 'artist' || collection.kind === 'artist';
    const subtitleParts = [collection.subtitle || ''];
    if (tracks.length > 0) subtitleParts.push(tracks.length === 1 ? '1 song' : `${tracks.length} songs`);
    else if (collection.trackCount) subtitleParts.push(collection.trackCount === 1 ? '1 song' : `${collection.trackCount} songs`);

    page.appendChild(h('div', { class: `detail-hero ${isArtist ? 'is-artist' : ''}` },
      h('div', { class: 'detail-art' }, cover({
        title: collection.title,
        artist: collection.subtitle,
        artworkURL: collection.artworkURL,
        seed: collection.title + (isArtist ? '' : collection.subtitle),
        radius: isArtist ? 110 : 18,
        letterSize: 52,
      })),
      h('div', { class: 'detail-info' },
        h('div', { class: 'detail-kind', text: String(collection.kind || kind).toUpperCase() }),
        h('h2', { class: 'detail-title', text: collection.title }),
        subtitleParts.filter(Boolean).length > 0 ? h('div', { class: 'detail-sub', text: subtitleParts.filter(Boolean).join(' · ') }) : null,
        tracks.length > 0 ? h('div', { class: 'detail-actions' },
          playButton(ctx, 'Play', tracks),
          playButton(ctx, 'Shuffle', tracks, { prominent: false, shuffled: true })
        ) : null
      )
    ));

    if (tracks.length === 0) {
      page.appendChild(h('div', { class: 'empty-note', text: 'No songs were returned for this page.' }));
    } else {
      page.appendChild(trackList(ctx, tracks, { queue: tracks }));
    }
  }

  paint();
  load();
  return page;
}

// ---- Settings & Profile ----------------------------------------------------

function bytesText(bytes) {
  if (!bytes) return 'None';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

function localStorageBytes() {
  try {
    let total = 0;
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i);
      if (key && key.startsWith('lilt.')) total += (localStorage.getItem(key) || '').length * 2;
    }
    return total;
  } catch {
    return 0;
  }
}

function settingSwitch(ctx, value, onChange, label) {
  const button = h('button', {
    class: `switch ${value ? 'is-on' : ''}`,
    attrs: { type: 'button', role: 'switch', 'aria-checked': value ? 'true' : 'false', 'aria-label': label },
    onClick: async () => {
      const next = !button.classList.contains('is-on');
      button.classList.toggle('is-on', next);
      button.setAttribute('aria-checked', next ? 'true' : 'false');
      try {
        await onChange(next);
      } catch (error) {
        button.classList.toggle('is-on', !next);
        toast(error?.message || 'That setting could not be saved.', { kind: 'error' });
      }
    },
  });
  return button;
}

export function renderSettings(ctx) {
  const { store, player, appInfo, secretStatus } = ctx;
  const prefs = ctx.prefs;
  const backend = secretStatus?.backend
    ? secretStatus.backend.replace(/_/g, ' ')
    : 'system encryption (DPAPI)';

  const appearanceSeg = h('div', { class: 'segmented' });
  for (const option of APPEARANCE_OPTIONS) {
    appearanceSeg.appendChild(h('button', {
      class: prefs.appearance === option.id ? 'is-selected' : '',
      attrs: { type: 'button' },
      text: option.title,
      onClick: () => {
        prefs.appearance = option.id;
        ctx.local.setPrefs({ appearance: option.id });
        ctx.applyPrefs();
        ctx.refreshView();
      },
    }));
  }

  const canvasSelect = h('select', { class: 'select', attrs: { 'aria-label': 'Canvas' } });
  for (const option of CANVAS_OPTIONS) {
    const opt = h('option', { text: option.title, value: option.id });
    if (prefs.canvas === option.id) opt.selected = true;
    canvasSelect.appendChild(opt);
  }
  canvasSelect.addEventListener('change', () => {
    prefs.canvas = canvasSelect.value;
    ctx.local.setPrefs({ canvas: canvasSelect.value });
    ctx.applyPrefs();
    ctx.refreshView();
  });

  const sleepValue = h('span', { class: 'setting-value', text: player.sleepTimerText() || 'Off' });
  const sleepBtn = glassButton({
    label: player.sleepTimerText() || 'Off',
    iconName: 'moon',
    small: true,
    onClick: () => {
      const items = [];
      if (player.sleepTimerEnd) {
        items.push({ label: 'Cancel Sleep Timer', icon: 'x', action: () => player.cancelSleepTimer() });
        items.push({ divider: true });
      }
      for (const minutes of [5, 10, 15, 30, 45, 60]) {
        items.push({
          label: `${minutes} minutes`,
          action: () => {
            player.setSleepTimer(minutes);
            toast(`Sleep timer set for ${minutes} minutes`);
            sleepValue.textContent = player.sleepTimerText() || 'Off';
            sleepBtn.querySelector('.btn-label').textContent = player.sleepTimerText() || 'Off';
          },
        });
      }
      openMenu(sleepBtn, items);
    },
  });

  const volumeLabel = h('span', { class: 'setting-value', text: `${Math.round((player.volume || 0) * 100)}%` });
  const volumeRange = h('input', {
    attrs: { type: 'range', min: '0', max: '100', step: '1', value: String(Math.round((player.volume || 0) * 100)), 'aria-label': 'Volume' },
  });
  volumeRange.addEventListener('input', () => {
    const value = Number(volumeRange.value) / 100;
    player.setVolume(value);
    volumeLabel.textContent = `${volumeRange.value}%`;
  });

  const cacheBytes = localStorageBytes();

  const panels = [
    h('div', { class: 'panel panel-padded' },
      h('div', { class: 'app-badge-row' },
        brandMark(),
        h('div', {},
          h('div', { class: 'app-badge-name', text: 'Lilt' }),
          h('div', { class: 'app-badge-sub', text: 'A quiet player for your library' })
        )
      )
    ),
    h('div', { class: 'panel' },
      h('div', { class: 'panel-title' }, iconSpan('disc', 14), 'Appearance'),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Appearance' }),
        appearanceSeg
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Canvas' }),
        canvasSelect
      ),
      h('div', { class: 'panel-footer', text: 'Appearance follows Windows, or stays light or dark. Choose the canvas behind the whole app. Paper is the quiet option; Gradient and Aurora add a soft wash; Grain adds a fine film texture; White to Black and Ember fade from a bright top edge into black.' })
    ),
    h('div', { class: 'panel' },
      h('div', { class: 'panel-title' }, iconSpan('play', 13), 'Playback'),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-icon', html: icon('text-quote', 16) }),
        h('span', { class: 'setting-label', text: 'Automatic Lyrics' }),
        settingSwitch(ctx, prefs.automaticLyrics, (value) => {
          prefs.automaticLyrics = value;
          ctx.local.setPrefs({ automaticLyrics: value });
        }, 'Automatic Lyrics')
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-icon', html: icon('moon', 16) }),
        h('span', { class: 'setting-label', text: 'Sleep Timer' }),
        sleepValue,
        sleepBtn
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-icon', html: icon('volume', 16) }),
        h('span', { class: 'setting-label', text: 'Volume' }),
        h('div', { class: 'range-row' }, volumeRange, volumeLabel)
      ),
      h('div', { class: 'panel-footer', text: 'Automatic Lyrics finds the best timed match whenever a song starts; manual picks are never replaced. The sleep timer fades the music out and pauses.' })
    ),
    h('div', { class: 'panel' },
      h('div', { class: 'panel-title' }, iconSpan('headphones', 14), 'Not on desktop'),
      h('div', { class: 'panel-padded desktop-note' },
        h('div', { class: 'desktop-note-item' }, iconSpan('headphones', 15), h('span', { text: 'AirPods and AirPlay output picker — use the Windows sound settings instead.' })),
        h('div', { class: 'desktop-note-item' }, iconSpan('waveform', 15), h('span', { text: 'Shazam song identify — Lilt API v1 does not provide it for desktop.' })),
        h('div', { class: 'desktop-note-item' }, iconSpan('download', 15), h('span', { text: 'Offline downloads — streamed tracks need a connection on desktop.' })),
        h('div', { class: 'desktop-note-item' }, iconSpan('lock', 15), h('span', { text: 'Animated Apple Music artwork, home screen widgets and Google sign-in are iOS only.' }))
      )
    ),
    h('div', { class: 'panel' },
      h('div', { class: 'panel-title' }, iconSpan('key', 14), 'Lilt API account'),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Connected app' }),
        h('span', { class: 'setting-value', text: appInfo?.name || 'Lilt' })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Key ID' }),
        h('span', { class: 'setting-value', style: { fontFamily: 'var(--font-mono)', fontSize: '12px' }, text: appInfo?.keyId || '—' })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Key storage' }),
        h('span', { class: 'setting-value', text: `Encrypted · ${backend}` })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Local cache' }),
        h('span', { class: 'setting-value', text: bytesText(cacheBytes) })
      ),
      h('div', { class: 'panel-footer' },
        glassButton({
          label: 'Disconnect',
          iconName: 'trash',
          onClick: async () => {
            const ok = await confirmDialog({
              title: 'Disconnect this PC?',
              message: 'Lilt removes the saved app key from this PC. Your library, playlists and catalog stay on the server.',
              confirmLabel: 'Disconnect',
              danger: true,
            });
            if (ok) ctx.disconnect();
          },
        })
      )
    ),
    h('div', { class: 'panel' },
      h('div', { class: 'panel-title' }, iconSpan('info', 14), 'About'),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Version' }),
        h('span', { class: 'setting-value', text: '1.0.0' })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'API' }),
        h('span', { class: 'setting-value', style: { fontFamily: 'var(--font-mono)', fontSize: '11.5px' }, text: ctx.api.base })
      ),
      ctx.appRuntime?.electron
        ? h('div', { class: 'setting-row' },
          h('span', { class: 'setting-label', text: 'Runtime' }),
          h('span', { class: 'setting-value', text: `Electron ${ctx.appRuntime.electron} · Chromium ${ctx.appRuntime.chrome}` })
        )
        : null,
      h('div', { class: 'panel-footer', text: 'Lilt is a quiet player for your own library. Artwork is the only colour.' })
    ),
  ];

  return h('div', { class: 'page settings-page' },
    backHeader(ctx, 'Settings'),
    panels
  );
}

export function renderProfile(ctx) {
  const { store, appInfo, secretStatus } = ctx;
  const stats = store.state.stats || {};
  const name = appInfo?.name || 'Lilt listener';
  const initial = (name.trim()[0] || 'L').toUpperCase();
  const scopes = Array.isArray(appInfo?.scopes) && appInfo.scopes.length > 0 ? appInfo.scopes.join(', ') : '—';

  return h('div', { class: 'page settings-page' },
    backHeader(ctx, 'Profile'),
    h('div', { class: 'profile-card' },
      h('div', { class: 'avatar profile-avatar', text: initial }),
      h('div', { style: { minWidth: '0' } },
        h('div', { class: 'profile-name', text: name }),
        h('div', { class: 'profile-sub', text: `Connected to Lilt API v1 · ${appInfo?.keyId ? `key ${appInfo.keyId}` : 'app key'}` }),
        h('div', { class: 'profile-note', text: 'Your library, playlists and listens live on the Lilt API.' })
      )
    ),
    h('section', { class: 'section' },
      h('div', { class: 'section-head' }, h('h2', { class: 'section-title', text: 'Listening' })),
      h('div', { class: 'stat-row' },
        h('div', { class: 'stat-tile' }, h('div', { class: 'stat-value', text: String(stats.tracks ?? store.state.library.length) }), h('div', { class: 'stat-label', text: 'SONGS' })),
        h('div', { class: 'stat-tile' }, h('div', { class: 'stat-value', text: String(stats.playlists ?? store.state.playlists.length) }), h('div', { class: 'stat-label', text: 'PLAYLISTS' })),
        h('div', { class: 'stat-tile' }, h('div', { class: 'stat-value', text: String(stats.plays ?? 0) }), h('div', { class: 'stat-label', text: 'PLAYS' })),
        h('div', { class: 'stat-tile' }, h('div', { class: 'stat-value', text: String(stats.favorites ?? 0) }), h('div', { class: 'stat-label', text: 'FAVORITES' }))
      )
    ),
    h('div', { class: 'panel' },
      h('div', { class: 'panel-title' }, iconSpan('key', 14), 'Account'),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'App' }),
        h('span', { class: 'setting-value', text: name })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Scopes' }),
        h('span', { class: 'setting-value', text: scopes })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Rate limit' }),
        h('span', { class: 'setting-value', text: appInfo?.rateLimitPerMinute ? `${appInfo.rateLimitPerMinute} requests / min` : '—' })
      ),
      h('div', { class: 'setting-row' },
        h('span', { class: 'setting-label', text: 'Key storage' }),
        h('span', { class: 'setting-value', text: secretStatus?.available === false ? 'Not available' : 'Encrypted on this PC' })
      ),
      h('div', { class: 'panel-footer' },
        glassButton({
          label: 'Disconnect',
          iconName: 'trash',
          onClick: async () => {
            const ok = await confirmDialog({
              title: 'Disconnect this PC?',
              message: 'Lilt removes the saved app key from this PC.',
              confirmLabel: 'Disconnect',
              danger: true,
            });
            if (ok) ctx.disconnect();
          },
        })
      )
    ),
    h('div', { class: 'desktop-note', style: { padding: '0 4px' } },
      h('div', { class: 'desktop-note-item' }, iconSpan('lock', 14), h('span', { text: 'Your app key is encrypted with Electron safeStorage and stays on this PC. It is only sent to the Lilt API with your requests.' }))
    )
  );
}

// ---- Connect screen --------------------------------------------------------

export function renderConnect(ctx, initialMessage = '') {
  const input = h('input', {
    class: 'input',
    attrs: {
      type: 'password',
      id: 'app-key',
      placeholder: 'lk_…',
      autocomplete: 'off',
      spellcheck: 'false',
      'aria-label': 'Lilt app key',
    },
  });
  const errorEl = h('div', { class: 'form-error', text: initialMessage, attrs: { role: 'alert' } });
  const connectBtn = glassButton({ label: 'Connect', iconName: 'key', prominent: true });

  async function submit() {
    const key = input.value.trim();
    if (!key) {
      errorEl.textContent = 'Enter your Lilt app key.';
      input.focus();
      return;
    }
    connectBtn.disabled = true;
    const label = connectBtn.querySelector('.btn-label');
    if (label) label.textContent = 'Connecting…';
    errorEl.textContent = '';
    try {
      await ctx.connect(key);
    } catch (error) {
      errorEl.textContent = error?.message || 'Could not connect. Check the key and your connection.';
      connectBtn.disabled = false;
      if (label) label.textContent = 'Connect';
      input.focus();
      input.select();
    }
  }

  connectBtn.addEventListener('click', submit);
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') submit();
  });

  const secureNote = ctx.secretStatus?.available === false
    ? 'Secure key storage is not available on this PC, so Lilt cannot save the key.'
    : 'Your key is saved encrypted on this PC with Electron safeStorage (Windows DPAPI).';

  const card = h('div', { class: 'connect-card glass-panel' },
    h('div', { class: 'connect-brand' },
      brandMark(),
      h('div', {},
        h('div', { class: 'brand-name', text: 'Lilt' }),
        h('div', { class: 'brand-sub', text: 'DESKTOP' })
      )
    ),
    h('h1', { class: 'connect-title', text: 'Connect to Lilt' }),
    h('p', { class: 'connect-text', text: 'Type your Lilt app key to load your library, playlists, artists and the catalog. Lilt API v1 at lilt-api-girrfa-preview.freebuff.site.' }),
    h('div', { class: 'field' },
      h('label', { attrs: { for: 'app-key' }, text: 'Lilt app key' }),
      input
    ),
    errorEl,
    h('div', { class: 'connect-actions' }, connectBtn),
    h('div', { class: 'connect-lock' }, iconSpan('lock', 14), h('span', { text: secureNote }))
  );

  const root = h('div', { class: 'connect-screen' }, card);
  requestAnimationFrame(() => {
    if (document.activeElement !== input) input.focus();
  });
  return root;
}

// ---- Modals ----------------------------------------------------------------

export function openCreatePlaylistModal(ctx, { onCreated } = {}) {
  const nameInput = h('input', { class: 'input', attrs: { type: 'text', id: 'playlist-name', placeholder: 'Playlist name', maxlength: '120' } });
  const descInput = h('textarea', { class: 'textarea', attrs: { id: 'playlist-description', placeholder: 'Description (optional)', maxlength: '500' } });
  const errorEl = h('div', { class: 'form-error', attrs: { role: 'alert' } });
  let modal;
  let working = false;

  async function create() {
    if (working) return;
    const name = nameInput.value.trim();
    if (!name) {
      errorEl.textContent = 'Enter a playlist name.';
      nameInput.focus();
      return;
    }
    working = true;
    errorEl.textContent = '';
    try {
      const playlist = await ctx.store.createPlaylist({ name, description: descInput.value });
      modal?.close();
      toast('Playlist created', { kind: 'success' });
      onCreated?.(playlist);
    } catch (error) {
      errorEl.textContent = error?.message || 'The playlist could not be created.';
      working = false;
    }
  }

  const content = h('div', {},
    h('div', { class: 'modal-head' },
      h('h2', { class: 'modal-title', text: 'New Playlist' }),
      circleButton({ iconName: 'x', onClick: () => modal?.close(), label: 'Close' })
    ),
    h('div', { class: 'field' }, h('label', { attrs: { for: 'playlist-name' }, text: 'Name' }), nameInput),
    h('div', { class: 'field' }, h('label', { attrs: { for: 'playlist-description' }, text: 'Description' }), descInput),
    errorEl,
    h('div', { class: 'modal-actions' },
      glassButton({ label: 'Cancel', onClick: () => modal?.close() }),
      glassButton({ label: 'Create', iconName: 'plus', prominent: true, onClick: create })
    )
  );
  nameInput.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') create();
  });
  modal = openModal(content);
  requestAnimationFrame(() => nameInput.focus());
}

export function openRenamePlaylistModal(ctx, playlist) {
  const nameInput = h('input', { class: 'input', attrs: { type: 'text', id: 'playlist-rename', maxlength: '120' } });
  nameInput.value = playlist.name;
  const descInput = h('textarea', { class: 'textarea', attrs: { id: 'playlist-redescribe', maxlength: '500' } });
  descInput.value = playlist.description || '';
  const errorEl = h('div', { class: 'form-error', attrs: { role: 'alert' } });
  let modal;
  let working = false;

  async function save() {
    if (working) return;
    const name = nameInput.value.trim();
    if (!name) {
      errorEl.textContent = 'Enter a playlist name.';
      nameInput.focus();
      return;
    }
    working = true;
    errorEl.textContent = '';
    try {
      await ctx.store.updatePlaylist(playlist.id, { name, description: descInput.value.trim() });
      modal?.close();
      toast('Playlist updated', { kind: 'success' });
    } catch (error) {
      errorEl.textContent = error?.message || 'The playlist could not be updated.';
      working = false;
    }
  }

  const content = h('div', {},
    h('div', { class: 'modal-head' },
      h('h2', { class: 'modal-title', text: 'Edit Playlist' }),
      circleButton({ iconName: 'x', onClick: () => modal?.close(), label: 'Close' })
    ),
    h('div', { class: 'field' }, h('label', { attrs: { for: 'playlist-rename' }, text: 'Name' }), nameInput),
    h('div', { class: 'field' }, h('label', { attrs: { for: 'playlist-redescribe' }, text: 'Description' }), descInput),
    errorEl,
    h('div', { class: 'modal-actions' },
      glassButton({ label: 'Cancel', onClick: () => modal?.close() }),
      glassButton({ label: 'Save', iconName: 'check', prominent: true, onClick: save })
    )
  );
  modal = openModal(content);
  requestAnimationFrame(() => nameInput.focus());
}

export function openAddSongsModal(ctx, playlistId) {
  const searchInput = h('input', { class: 'input', attrs: { type: 'text', placeholder: 'Search songs, artists, albums', autocomplete: 'off', spellcheck: 'false' } });
  const list = h('div', { class: 'finder-list' });
  let modal;

  function paint() {
    const playlist = ctx.store.playlistById(playlistId);
    if (!playlist) {
      modal?.close();
      return;
    }
    const existing = new Set(playlist.items.map((item) => item.trackId));
    const tokens = searchTokens(searchInput.value);
    const available = ctx.store.state.library
      .filter((track) => !existing.has(track.trackId))
      .filter((track) => tokens.length === 0 || matchesQuery(tokens, [track.title, track.artist, track.album]))
      .slice(0, 60);

    mount(list);
    if (ctx.store.state.library.length === 0) {
      list.appendChild(h('div', { class: 'form-note', text: 'Your library is empty. Save songs from Search first.' }));
      return;
    }
    if (available.length === 0) {
      list.appendChild(h('div', { class: 'form-note', text: tokens.length > 0 ? 'No songs match that search.' : 'Every library song is already in this playlist.' }));
      return;
    }
    for (const track of available) {
      const addBtn = glassButton({
        label: 'Add',
        iconName: 'plus',
        small: true,
        onClick: async () => {
          try {
            await ctx.store.addToPlaylist(playlistId, [track.trackId]);
            toast(`Added “${track.title}”`, { kind: 'success' });
            paint();
          } catch (error) {
            toast(error?.message || 'Could not add the song.', { kind: 'error' });
          }
        },
      });
      list.appendChild(h('div', { class: 'finder-result' },
        cover({ title: track.title, artist: track.artist, artworkURL: track.artworkURL, radius: 7, letterSize: 16, seed: track.title + track.artist }),
        h('div', { style: { flex: '1', minWidth: '0' } },
          h('div', { class: 'finder-result-title', text: track.title }),
          h('div', { class: 'finder-result-sub', text: detailSubtitle(track) })
        ),
        h('span', { class: 'track-duration', text: formatLongTime(track.duration) }),
        addBtn
      ));
    }
  }

  searchInput.addEventListener('input', paint);
  const content = h('div', {},
    h('div', { class: 'modal-head' },
      h('h2', { class: 'modal-title', text: 'Add Songs' }),
      circleButton({ iconName: 'x', onClick: () => modal?.close(), label: 'Close' })
    ),
    h('div', { class: 'field' }, searchInput),
    list,
    h('div', { class: 'modal-actions' }, glassButton({ label: 'Done', prominent: true, onClick: () => modal?.close() }))
  );
  modal = openModal(content, { className: 'is-wide' });
  paint();
  requestAnimationFrame(() => searchInput.focus());
}
