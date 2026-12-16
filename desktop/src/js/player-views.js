// Player chrome: the floating mini player bar, the full-screen Now Playing
// view, and the Up Next queue drawer.

import { h, mount, iconSpan, cover, circleButton, glassButton, openMenu, toast } from './dom.js';
import { icon } from './icons.js';
import { formatLongTime, clamp } from './settle.js';

function artworkStyle(url) {
  if (!url) return {};
  return { backgroundImage: `url("${String(url).replace(/"/g, '\\"')}")` };
}

// ---- Mini player bar -------------------------------------------------------

export function createMiniPlayer(ctx) {
  const root = h('div', { class: 'mini-player-wrap' });
  const bar = h('div', { class: 'mini-player glass-bar' });
  root.appendChild(bar);
  root.hidden = true;

  let artEl = null;
  let ringEl = null;
  let titleEl = null;
  let artistEl = null;
  let playBtn = null;
  let errorEl = null;
  let shownTrackId = null;

  function build(track) {
    mount(bar);
    artEl = h('div', { class: 'mini-art' },
      cover({ title: track.title, artist: track.artist, artworkURL: track.artworkURL, radius: 11, letterSize: 16 })
    );
    ringEl = h('div', { class: 'progress-ring' });
    artEl.appendChild(ringEl);
    titleEl = h('div', { class: 'mini-title', text: track.title });
    artistEl = h('div', { class: 'mini-artist', text: track.artist || 'Unknown artist' });
    errorEl = h('div', { class: 'mini-error' });

    const main = h('button', {
      class: 'mini-main',
      attrs: { type: 'button', 'aria-label': 'Open player', title: 'Open player' },
      onClick: () => ctx.openNowPlaying(),
    },
    artEl,
    h('div', { class: 'mini-text' }, titleEl, artistEl),
    errorEl);

    playBtn = circleButton({
      iconName: ctx.player.isPlaying ? 'pause' : 'play',
      label: ctx.player.isPlaying ? 'Pause' : 'Play',
      size: 38,
      className: 'is-play',
      onClick: (event) => {
        event.stopPropagation();
        ctx.player.toggle();
      },
    });

    const controls = h('div', { class: 'mini-controls' },
      circleButton({
        iconName: 'prev',
        label: 'Previous',
        size: 32,
        onClick: (event) => {
          event.stopPropagation();
          ctx.player.previous();
        },
      }),
      playBtn,
      circleButton({
        iconName: 'next',
        label: 'Next',
        size: 32,
        onClick: (event) => {
          event.stopPropagation();
          ctx.player.next(true);
        },
      }),
      circleButton({
        iconName: 'quote',
        label: 'Lyrics',
        size: 32,
        onClick: (event) => {
          event.stopPropagation();
          ctx.openLyrics();
        },
      }),
      circleButton({
        iconName: 'queue',
        label: 'Up Next',
        size: 32,
        onClick: (event) => {
          event.stopPropagation();
          ctx.toggleQueue();
        },
      })
    );

    bar.append(main, controls);
    shownTrackId = track.trackId;
  }

  function update() {
    const player = ctx.player;
    const track = player.current;
    if (!track) {
      root.hidden = true;
      shownTrackId = null;
      return;
    }
    root.hidden = false;
    if (track.trackId !== shownTrackId) build(track);
    titleEl.textContent = track.title;
    artistEl.textContent = track.artist || 'Unknown artist';
    playBtn.innerHTML = '';
    playBtn.appendChild(iconSpan(player.isPlaying ? 'pause' : 'play', 17));
    playBtn.setAttribute('aria-label', player.isPlaying ? 'Pause' : 'Play');
    if (player.error) {
      errorEl.textContent = player.error;
      errorEl.title = player.error;
    } else {
      errorEl.textContent = '';
      errorEl.removeAttribute('title');
    }
    updateRing(player.liveTime(), player);
  }

  let lastRing = -1;
  function updateRing(time, player) {
    if (!ringEl) return;
    const duration = player.duration || Number(player.current?.duration) || 0;
    const fraction = duration > 0 ? clamp(time / duration, 0, 1) : 0;
    if (Math.abs(fraction - lastRing) > 0.001) {
      lastRing = fraction;
      ringEl.style.setProperty('--progress', fraction.toFixed(4));
    }
  }

  const offFrame = ctx.player.onFrame((time, player) => {
    if (!root.hidden) updateRing(time, player);
  });
  const offState = ctx.player.on('state', update);
  const offTrack = ctx.player.on('track', update);
  const offTime = ctx.player.on('time', () => updateRing(ctx.player.liveTime(), ctx.player));
  const offDuration = ctx.player.on('duration', () => updateRing(ctx.player.liveTime(), ctx.player));

  update();

  return {
    element: root,
    update,
    destroy() {
      offFrame();
      offState();
      offTrack();
      offTime();
      offDuration();
    },
  };
}

// ---- Now Playing -----------------------------------------------------------

export function openNowPlaying(ctx) {
  const root = h('div', { class: 'overlay now-playing on-dark', attrs: { role: 'dialog', 'aria-label': 'Now playing' } });
  let closed = false;
  const unsubs = [];

  const backdrop = h('div', { class: 'np-backdrop' });
  const scrim = h('div', { class: 'np-scrim' });
  const topbar = h('div', { class: 'np-topbar' });
  const artWrap = h('div', { class: 'np-art-wrap' });
  const content = h('div', { class: 'np-content' });
  const errorHost = h('div');

  let titleEl;
  let artistEl;
  let metaEl;
  let scrubber;
  let scrubInput;
  let scrubElapsed;
  let scrubRemaining;
  let controlsRow;
  let playBtn;
  let favoriteBtn;
  let shuffleBtn;
  let repeatBtn;
  let errorEl = null;
  let mountedTrackId = null;
  let scrubbing = false;

  function metadataText(track) {
    const album = track.album && !/^youtube music$/i.test(track.album) && !/^soundcloud$/i.test(track.album)
      ? track.album
      : 'Single';
    return track.year ? `${album} · ${track.year}` : album;
  }

  function menuItems(track) {
    const items = [];
    const favorite = ctx.store.isFavorite(track.trackId);
    items.push({
      label: favorite ? 'Remove favorite' : 'Favorite',
      icon: favorite ? 'heart-fill' : 'heart',
      action: () => ctx.store.toggleFavorite(track),
    });
    if (!ctx.store.isSaved(track.trackId)) {
      items.push({
        label: 'Save to library',
        icon: 'plus',
        action: () => ctx.store.saveTrack(track),
      });
    }
    if (ctx.store.state.playlists.length > 0) {
      items.push({ divider: true });
      for (const playlist of ctx.store.state.playlists.slice(0, 8)) {
        items.push({
          label: `Add to ${playlist.name}`,
          icon: 'playlist',
          action: () => ctx.store.addToPlaylist(playlist.id, [track.trackId]),
        });
      }
    }
    items.push({ divider: true });
    if (ctx.player.sleepTimerEnd) {
      items.push({
        label: 'Cancel Sleep Timer',
        icon: 'x',
        action: () => ctx.player.cancelSleepTimer(),
      });
    }
    for (const minutes of [15, 30, 45, 60]) {
      items.push({
        label: `Sleep Timer · ${minutes} min`,
        icon: 'moon',
        action: () => {
          ctx.player.setSleepTimer(minutes);
          toast(`Sleep timer set for ${minutes} minutes`);
        },
      });
    }
    return items;
  }

  function buildForTrack(track) {
    mountedTrackId = track.trackId;
    mount(topbar);
    mount(artWrap);
    mount(content);
    mount(errorHost);

    // Backdrop & artwork
    backdrop.classList.toggle('is-empty', !track.artworkURL);
    backdrop.style.backgroundImage = track.artworkURL ? artworkStyle(track.artworkURL).backgroundImage : '';
    artWrap.appendChild(cover({
      title: track.title,
      artist: track.artist,
      artworkURL: track.artworkURL,
      radius: 5,
      letterSize: 96,
      className: 'np-art',
    }));

    // Top bar
    const moreBtn = circleButton({
      iconName: 'more',
      label: 'More options',
      size: 40,
      onClick: () => openMenu(moreBtn, menuItems(track)),
    });
    const queueBtn = circleButton({
      iconName: 'queue',
      label: 'Up Next',
      size: 40,
      onClick: () => ctx.toggleQueue(),
    });
    topbar.append(
      circleButton({ iconName: 'chevron-down', label: 'Close player', size: 40, onClick: () => ctx.closeNowPlaying() }),
      h('div', { class: 'np-top-title', text: 'Now playing' }),
      queueBtn,
      moreBtn
    );

    // Text block
    titleEl = h('h1', { class: 'np-title', text: track.title });
    artistEl = h('div', { class: 'np-artist', text: track.artist || 'Unknown artist' });
    metaEl = h('div', { class: 'np-meta' }, iconSpan('disc', 12), h('span', { text: metadataText(track) }));

    const pills = h('div', { class: 'np-pills' },
      glassButton({
        label: 'Up Next',
        iconName: 'queue',
        small: true,
        className: 'glass-pill',
        onClick: () => ctx.toggleQueue(),
      }),
      glassButton({
        label: 'Lyrics',
        iconName: 'quote',
        small: true,
        className: 'glass-pill',
        onClick: () => ctx.openLyrics(track.trackId),
      })
    );

    // Scrubber
    scrubInput = h('input', {
      class: 'scrub',
      attrs: { type: 'range', min: '0', max: '1000', step: '1', value: '0', 'aria-label': 'Playback position' },
    });
    scrubElapsed = h('span', { text: '0:00' });
    scrubRemaining = h('span', { text: '0:00' });
    scrubInput.addEventListener('pointerdown', () => {
      scrubbing = true;
    });
    scrubInput.addEventListener('input', () => {
      const duration = ctx.player.duration || Number(ctx.player.current?.duration) || 0;
      const value = (Number(scrubInput.value) / 1000) * duration;
      updateScrubTimes(value, duration);
    });
    scrubInput.addEventListener('change', () => {
      const duration = ctx.player.duration || Number(ctx.player.current?.duration) || 0;
      const value = (Number(scrubInput.value) / 1000) * duration;
      ctx.player.seek(value);
      scrubbing = false;
    });
    scrubInput.addEventListener('pointerup', () => {
      scrubbing = false;
    });
    scrubber = h('div', { class: 'np-scrubber' },
      scrubInput,
      h('div', { class: 'scrub-times' }, scrubElapsed, scrubRemaining)
    );

    // Controls
    favoriteBtn = circleButton({
      iconName: ctx.store.isFavorite(track.trackId) ? 'heart-fill' : 'heart',
      label: ctx.store.isFavorite(track.trackId) ? 'Remove favorite' : 'Favorite',
      size: 44,
      className: ctx.store.isFavorite(track.trackId) ? 'is-active' : 'is-muted',
      onClick: async () => {
        try {
          await ctx.store.toggleFavorite(track);
          updateControls();
        } catch (error) {
          toast(error?.message || 'Could not update favorite.', { kind: 'error' });
        }
      },
    });
    shuffleBtn = circleButton({
      iconName: 'shuffle',
      label: ctx.player.isShuffled ? 'Turn shuffle off' : 'Shuffle',
      size: 44,
      className: ctx.player.isShuffled ? '' : 'is-muted',
      onClick: () => {
        ctx.player.toggleShuffle();
        updateControls();
      },
    });
    repeatBtn = circleButton({
      iconName: ctx.player.repeatMode === 'one' ? 'repeat1' : 'repeat',
      label: 'Repeat',
      size: 44,
      className: ctx.player.repeatMode === 'off' ? 'is-muted' : '',
      onClick: () => {
        ctx.player.cycleRepeat();
        updateControls();
      },
    });
    playBtn = circleButton({
      iconName: ctx.player.isPlaying ? 'pause' : 'play',
      label: ctx.player.isPlaying ? 'Pause' : 'Play',
      size: 68,
      className: 'is-play',
      onClick: () => {
        ctx.player.toggle();
        updateControls();
      },
    });
    controlsRow = h('div', { class: 'np-controls' },
      favoriteBtn,
      shuffleBtn,
      repeatBtn,
      h('div', { class: 'spacer' }),
      circleButton({ iconName: 'prev', label: 'Previous', size: 44, onClick: () => ctx.player.previous() }),
      playBtn,
      circleButton({ iconName: 'next', label: 'Next', size: 44, onClick: () => ctx.player.next(true) }),
      h('div', { class: 'spacer' })
    );

    content.append(titleEl, artistEl, metaEl, pills, scrubber, controlsRow);
    root.append(errorHost);
    updateAll();
  }

  function updateScrubTimes(position, duration) {
    if (!scrubElapsed || !scrubRemaining) return;
    scrubElapsed.textContent = formatLongTime(position);
    scrubRemaining.textContent = formatLongTime(Math.max(duration - position, 0));
  }

  function updateScrubber(force = false) {
    const player = ctx.player;
    const duration = player.duration || Number(player.current?.duration) || 0;
    const position = player.liveTime();
    if (scrubInput && (force || !scrubbing)) {
      const fraction = duration > 0 ? clamp(position / duration, 0, 1) : 0;
      scrubInput.value = String(Math.round(fraction * 1000));
      scrubInput.disabled = duration <= 0;
      scrubInput.style.setProperty('--scrub', fraction.toFixed(4));
      updateScrubTimes(position, duration);
    }
  }

  function updateControls() {
    const player = ctx.player;
    const track = player.current;
    if (!track || !playBtn) return;
    playBtn.innerHTML = '';
    playBtn.appendChild(iconSpan(player.isPlaying ? 'pause' : 'play', 27));
    playBtn.setAttribute('aria-label', player.isPlaying ? 'Pause' : 'Play');
    if (favoriteBtn) {
      const fav = ctx.store.isFavorite(track.trackId);
      favoriteBtn.innerHTML = '';
      favoriteBtn.appendChild(iconSpan(fav ? 'heart-fill' : 'heart', 19));
      favoriteBtn.className = `glass-circle is-interactive circle-btn glass-btn ${fav ? 'is-active' : 'is-muted'}`;
    }
    if (shuffleBtn) {
      shuffleBtn.className = `glass-circle is-interactive circle-btn glass-btn ${player.isShuffled ? '' : 'is-muted'}`;
    }
    if (repeatBtn) {
      repeatBtn.innerHTML = '';
      repeatBtn.appendChild(iconSpan(player.repeatMode === 'one' ? 'repeat1' : 'repeat', 19));
      repeatBtn.className = `glass-circle is-interactive circle-btn glass-btn ${player.repeatMode === 'off' ? 'is-muted' : ''}`;
    }
  }

  function updateError() {
    if (errorEl) {
      errorEl.remove();
      errorEl = null;
    }
    const message = ctx.player.error;
    if (!message) return;
    errorEl = h('div', { class: 'np-error glass-panel' },
      iconSpan('wifi-off', 18),
      h('div', { style: { flex: '1' } },
        h('strong', { text: 'Playback problem' }),
        h('span', { text: message })
      ),
      h('button', {
        attrs: { type: 'button', 'aria-label': 'Dismiss error' },
        html: icon('x', 16),
        onClick: () => {
          ctx.player.clearError();
          updateError();
        },
      })
    );
    errorHost.appendChild(errorEl);
  }

  function updateAll() {
    const player = ctx.player;
    const track = player.current;
    if (!track || closed) return;
    if (mountedTrackId !== track.trackId) {
      buildForTrack(track);
      return;
    }
    updateControls();
    updateScrubber(true);
    updateError();
  }

  // Build
  root.append(backdrop, scrim, topbar, artWrap, content);
  if (ctx.player.current) buildForTrack(ctx.player.current);
  else {
    mount(content, h('div', { class: 'loading-row', style: { color: '#fff' } }, 'Nothing playing'));
  }

  unsubs.push(ctx.player.on('state', updateAll));
  unsubs.push(ctx.player.on('track', () => {
    // Rebuild cleanly for a new song.
    mountedTrackId = null;
    updateAll();
  }));
  unsubs.push(ctx.player.on('duration', () => updateScrubber(true)));
  unsubs.push(ctx.player.on('time', () => updateScrubber()));
  unsubs.push(ctx.player.on('seek', () => updateScrubber(true)));
  unsubs.push(ctx.player.on('error', updateError));
  unsubs.push(ctx.player.onFrame((_time, player) => {
    if (!closed) {
      if (!scrubbing) updateScrubber();
      const track = player.current;
      if (track) {
        const fav = ctx.store.isFavorite(track.trackId);
        if (favoriteBtn) {
          const expected = fav ? 'heart-fill' : 'heart';
          if (!favoriteBtn.dataset.icon || favoriteBtn.dataset.icon !== expected) {
            favoriteBtn.dataset.icon = expected;
            favoriteBtn.innerHTML = '';
            favoriteBtn.appendChild(iconSpan(expected, 19));
          }
        }
      }
    }
  }));
  const offStore = ctx.store.on('change', () => {
    if (!closed) updateControls();
  });

  // Keyboard: Escape closes the top overlay handled by app.
  const api = {
    element: root,
    close() {
      if (closed) return;
      closed = true;
      for (const off of unsubs) off?.();
      offStore?.();
      root.remove();
    },
  };
  return api;
}

// ---- Queue drawer ----------------------------------------------------------

export function openQueueDrawer(ctx) {
  const root = h('div', { class: 'queue-root' });
  const backdrop = h('div', { class: 'queue-backdrop', onClick: () => close() });
  const drawer = h('aside', { class: 'queue-drawer', attrs: { role: 'dialog', 'aria-label': 'Up Next' } });
  root.append(backdrop, drawer);
  document.getElementById('overlays').appendChild(root);

  let closed = false;
  const unsubs = [];

  function render() {
    const player = ctx.player;
    const current = player.current;
    const upcoming = player.upNextTracks();

    const head = h('div', { class: 'queue-head' },
      h('h2', { class: 'queue-title', text: 'Up Next' }),
      h('div', { class: 'section-actions' },
        upcoming.length > 0
          ? glassButton({ label: 'Clear', small: true, onClick: () => player.clearUpNext() })
          : null,
        glassButton({ label: 'Done', small: true, onClick: () => close() })
      )
    );
    mount(drawer, head);

    const list = h('div', { class: 'queue-list' });

    if (current) {
      list.appendChild(h('div', { class: 'queue-section-label', text: 'Now Playing' }));
      list.appendChild(h('div', { class: 'queue-row is-current' },
        cover({ title: current.title, artist: current.artist, artworkURL: current.artworkURL, radius: 7, letterSize: 18, seed: current.title + current.artist }),
        h('div', { style: { flex: '1', minWidth: '0' } },
          h('div', { class: 'queue-row-title', text: current.title }),
          h('div', { class: 'queue-row-artist', text: current.artist || 'Unknown artist' })
        ),
        h('div', { class: 'playing-wave' + (player.isPlaying ? '' : ' is-paused') },
          h('span'), h('span'), h('span')
        ),
        h('span', { class: 'track-duration', text: formatLongTime(player.duration || current.duration) })
      ));
    }

    list.appendChild(h('div', { class: 'queue-section-label', text: 'Next Up' }));
    if (upcoming.length === 0) {
      list.appendChild(h('div', { class: 'queue-empty', text: 'Nothing queued. Add songs from any song’s menu.' }));
    } else {
      upcoming.forEach((track, index) => {
        list.appendChild(h('div', { class: 'queue-row' },
          cover({ title: track.title, artist: track.artist, artworkURL: track.artworkURL, radius: 7, letterSize: 18, seed: track.title + track.artist }),
          h('button', {
            class: 'queue-row-main',
            attrs: { type: 'button', title: 'Play this song now' },
            onClick: () => {
              player.jumpTo(track);
              close();
            },
          },
          h('div', { class: 'queue-row-title', text: track.title }),
          h('div', { class: 'queue-row-artist', text: track.artist || 'Unknown artist' })),
          h('div', { class: 'queue-row-actions' },
            h('button', {
              class: 'row-icon-btn',
              attrs: { type: 'button', 'aria-label': 'Move up', title: 'Move up' },
              disabled: index === 0,
              html: icon('arrow-up', 15),
              onClick: () => player.moveUpNext(index, index - 1),
            }),
            h('button', {
              class: 'row-icon-btn',
              attrs: { type: 'button', 'aria-label': 'Move down', title: 'Move down' },
              disabled: index === upcoming.length - 1,
              html: icon('arrow-down', 15),
              onClick: () => player.moveUpNext(index, index + 1),
            }),
            h('button', {
              class: 'row-icon-btn',
              attrs: { type: 'button', 'aria-label': 'Remove from queue', title: 'Remove from queue' },
              html: icon('x', 15),
              onClick: () => player.removeFromQueue(track.trackId),
            })
          ),
          h('span', { class: 'track-duration', text: formatLongTime(track.duration) })
        ));
      });
    }

    drawer.appendChild(list);
  }

  function close() {
    if (closed) return;
    closed = true;
    for (const off of unsubs) off?.();
    root.remove();
    ctx.onQueueClosed?.();
  }

  render();
  for (const event of ['state', 'track', 'duration']) {
    unsubs.push(ctx.player.on(event, render));
  }
  const onKey = (event) => {
    if (event.key === 'Escape') {
      event.stopPropagation();
      close();
    }
  };
  document.addEventListener('keydown', onKey, true);
  unsubs.push(() => document.removeEventListener('keydown', onKey, true));

  return { close, element: root };
}
