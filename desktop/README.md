# Lilt Desktop

Lilt for Windows, built with Electron. It is the same app as the iOS Lilt in `ios/MOTIF`: home, search, library, playlists, artists, albums, queue, the now playing bar, the full-screen song view and the full lyrics view with the Liner-style animation (active line pops and settles, background lines at 0.75 scale and 0.30 opacity, word glow while filling, spring scroll, smooth word fill).

## Requirements

- Windows 10 or 11, 64-bit, with an internet connection.
- Node.js 20 LTS or newer (https://nodejs.org). `npm` comes with it.
- Your Lilt app key (`lk_…`), made in the Lilt app.

## Install and start

Open a terminal in this `desktop` folder and run:

```
npm install
npm start
```

Or double-click `Lilt Desktop.cmd` in this folder. It runs `npm install` the first time and then starts the app.

On the first run, Lilt shows the Connect screen. Type your Lilt app key and press **Connect**. Lilt checks the key with the API, then saves it encrypted with Electron `safeStorage` (Windows DPAPI) in the app data folder (`%APPDATA%\Lilt\lilt-key.bin`). The key is never written in plain text. If encrypted storage is not available, Lilt does not save the key.

## What it uses

- Lilt API v1: `https://lilt-api-girrfa-preview.freebuff.site/v1`. All requests go through the Electron main process.
- Playback: `POST /v1/play` gives a short-lived stream link. If a link fails, Lilt asks for a fresh link once, then shows the error on screen.
- Lyrics: the Lilt API has no lyrics endpoint, so Lilt asks LRCLIB the same way the iOS app does (`LyricsService.swift`). Word-synced `lyricsfile` lyrics are preferred.
- Local data: preferences, cached library, lyrics, timing offsets and play counts are stored on this PC. The API stays the source of truth for library, playlists and progress.

## Glass

`desktop/glass-lab/` was not present when this app was styled, so the glass set is built in `desktop/src/glass/` (`filters.svg`, `glass.css`, `index.js`). It is a separate module: `mountGlass()` injects the SVG filters (`#lilt-glass-lens`, `#lilt-glass-refract`, `#lilt-glass-frost`, `#lilt-glass-edge`) and the CSS classes (`.glass`, `.glass-pill`, `.glass-circle`, `.glass-bar`, `.glass-panel`, `.glass-chip`). To swap in another kit later, replace those files and keep the class names.

## Not on desktop

These iOS features are hidden or disabled on desktop, not faked:

- AirPods and headphone controls, Shazam, downloads and offline files, widgets, podcasts and new releases, Google sign-in, crossfade, equalizer, automix, animated covers.

## Tests

```
npm test
```

The tests cover the API client, lyric parsing (LRC and word-synced lyricsfile YAML), the LRCLIB lookup rules, the lyric settle math, library grouping and search, the store and the player loop (one `requestAnimationFrame` loop, only while playing).

## Files

- `main.js`: Electron main process (window, `app://lilt/` protocol, key storage, network bridge).
- `preload.js`: safe bridge (`window.lilt`).
- `src/index.html`, `src/styles.css`: shell and theme.
- `src/glass/`: SVG-filter glass module.
- `src/js/`: app code (API, store, player, lyrics, views, karaoke view, mini player).
- `test/`: unit tests.
