# Lilt Desktop

Lilt for Windows, built with Electron. It is the same app as the iOS Lilt in `ios/MOTIF`: home, search, library, playlists, artists, albums, queue, the now playing bar, the full-screen song view and the full lyrics view with the Liner-style animation (active line pops and settles, background lines at 0.75 scale and 0.30 opacity, word glow while filling, spring scroll, smooth word fill).

No account, server or API key is needed. Lilt gets its catalog and audio from public sources, the same way the iOS providers and Liner do.

## Requirements

- Windows 10 or 11, 64-bit, with an internet connection.
- Node.js 20 LTS or newer (https://nodejs.org). `npm` comes with it.

## Install and start

Open a terminal in this `desktop` folder and run:

```
npm install
npm start
```

Or double-click `Lilt Desktop.cmd` in this folder. It runs `npm install` the first time and then starts the app. Lilt opens straight to the For You page. There is no Connect screen.

## What it uses

- Search and catalog: YouTube Music (InnerTube) is the primary catalog; SoundCloud adds its own songs, artists and playlists. Results are merged with the same ranking rules as the iOS app (`SearchMerge.swift`, `SearchText.swift`), and the requests run in the Electron main process (`desktop/lib/`).
- Playback: stream URLs are resolved in the main process with the same provider profiles as the iOS app (YouTube Music: VISIONOS, ANDROID_VR, WEB_REMIX; SoundCloud: public web-player API).
  - If the track's own source is blocked or fails, Lilt asks the recording matcher (`TrackMatching.swift` port) for a confident match in the other source and plays that automatically. Two sources never bounce between each other.
  - SoundCloud often returns HLS audio. A small loopback proxy on `127.0.0.1` adds CORS headers and rewrites the playlist, and the bundled `hls.js` (`src/vendor/hls.min.js`) plays it.
  - If both sources fail, the error is shown on screen in plain words, for example: `Couldn’t play “…” . YouTube Music could not play it: … No matching recording was found on SoundCloud.`
- Lyrics: LRCLIB, with word-synced `lyricsfile` lyrics preferred, the same as the iOS app. Requests go through the Electron main process.
- Local data: your library, playlists, recent plays, progress, preferences, cached lyrics, timing offsets and play counts are stored on this PC. Nothing is sent to a Lilt server.

## Glass

The glass set is built in `desktop/src/glass/` (`filters.svg`, `glass.css`, `index.js`). It is a separate module: `mountGlass()` injects the SVG filters (`#lilt-glass-lens`, `#lilt-glass-refract`, `#lilt-glass-frost`, `#lilt-glass-edge`) and the CSS classes (`.glass`, `.glass-pill`, `.glass-circle`, `.glass-bar`, `.glass-panel`, `.glass-chip`). `desktop/glass-lab/` belongs to the glass tuning work and is not part of the app.

## Not on desktop

These iOS features are hidden or disabled on desktop, not faked:

- AirPods and headphone controls, Shazam, downloads and offline files, widgets, podcasts and new releases, Google sign-in, crossfade, equalizer, automix, animated covers.

## Tests

```
npm test
```

The tests cover the text matcher, recording matcher, search merge, provider parsing, stream resolver and fallback, HLS proxy rewrite, local API, lyric parsing (LRC and word-synced lyricsfile YAML), the LRCLIB lookup rules, the lyric settle math, library grouping and search, the store and the player loop (one `requestAnimationFrame` loop, only while playing).

## Files

- `main.js`: Electron main process (window, `app://lilt/` protocol, catalog IPC, lyrics/network bridge, loopback HLS proxy).
- `preload.js`: safe bridge (`window.lilt`).
- `lib/`: catalog, providers, matching, resolver and HLS proxy (CommonJS, used by `main.js`).
- `src/index.html`, `src/styles.css`: shell and theme.
- `src/glass/`: SVG-filter glass module.
- `src/js/`: app code (local API, store, player, lyrics, views, karaoke view, mini player).
- `src/vendor/hls.min.js`: bundled hls.js 1.7.5 for SoundCloud HLS playback.
- `test/`: unit tests.
