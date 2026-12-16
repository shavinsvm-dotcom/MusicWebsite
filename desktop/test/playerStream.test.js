import test from 'node:test';
import assert from 'node:assert/strict';

import { Player } from '../src/js/player.js';
import { createLocal } from '../src/js/local.js';

class FakeAudio extends EventTarget {
  constructor() {
    super();
    this.currentTime = 0;
    this.duration = 200;
    this.src = '';
    this.volume = 1;
    this.error = null;
    this.paused = true;
    this.playCalls = 0;
  }

  play() {
    this.playCalls += 1;
    this.paused = false;
    this.dispatchEvent(new Event('play'));
    return Promise.resolve();
  }

  pause() {
    this.paused = true;
    this.dispatchEvent(new Event('pause'));
  }

  removeAttribute(name) {
    if (name === 'src') this.src = '';
  }

  load() {}
}

function fakeRaf() {
  let nextId = 1;
  const ids = new Set();
  return {
    raf: () => {
      const id = nextId++;
      ids.add(id);
      return id;
    },
    caf: (id) => ids.delete(id),
  };
}

const TRACK_HLS = {
  trackId: 'yt:fa5IWHDbftI',
  source: 'youtube',
  providerTrackID: 'yt:fa5IWHDbftI',
  title: 'Song HLS',
  artist: 'Artist',
  duration: 200,
};

const PROXY_URL = 'http://127.0.0.1:5555/sc/playlist?u=encoded';

function makePlayer(resolveStream) {
  const audio = new FakeAudio();
  const frames = fakeRaf();
  const local = createLocal();
  const calls = [];
  const api = {
    async resolveStream(track) {
      calls.push(track);
      return resolveStream(track, calls.length);
    },
  };
  const player = new Player({ api, local, audio, raf: frames.raf, caf: frames.caf, now: () => 1000 });
  return { player, audio, calls };
}

const tick = () => new Promise((resolve) => setTimeout(resolve, 0));

test('progressive streams play directly in the audio element', async () => {
  const { player, audio, calls } = makePlayer(async () => ({
    url: 'https://cdn.example/song.mp3',
    isHLS: false,
    codec: 'mp3',
    mimeType: 'audio/mpeg',
  }));
  await player.play(TRACK_HLS);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].trackId, TRACK_HLS.trackId);
  assert.equal(audio.src, 'https://cdn.example/song.mp3');
  assert.equal(player.isPlaying, true);
  assert.equal(player.error, null);
});

test('HLS streams play through hls.js and retry once on a fatal error', async () => {
  const previous = globalThis.Hls;
  class FakeHls {
    static instances = [];
    static isSupported() {
      return true;
    }
    static Events = {
      MEDIA_ATTACHED: 'hlsMediaAttached',
      MANIFEST_PARSED: 'hlsManifestParsed',
      ERROR: 'hlsError',
    }
    constructor(config) {
      this.config = config;
      this.handlers = {};
      this.attached = null;
      this.loaded = null;
      this.destroyed = false;
      FakeHls.instances.push(this);
    }
    on(event, callback) {
      this.handlers[event] = callback;
    }
    attachMedia(audio) {
      this.attached = audio;
      this.handlers[FakeHls.Events.MEDIA_ATTACHED]?.();
    }
    loadSource(url) {
      this.loaded = url;
      this.handlers[FakeHls.Events.MANIFEST_PARSED]?.();
    }
    destroy() {
      this.destroyed = true;
    }
    emit(event, data) {
      this.handlers[event]?.(event, data);
    }
  }
  FakeHls.instances = [];
  globalThis.Hls = FakeHls;
  try {
    const { player, audio, calls } = makePlayer(async () => ({
      url: PROXY_URL,
      isHLS: true,
      codec: 'aac',
      mimeType: 'audio/mp4',
    }));
    const errors = [];
    player.on('error', (message) => errors.push(message));
    await player.play(TRACK_HLS);

    assert.equal(calls.length, 1);
    assert.equal(FakeHls.instances.length, 1);
    const first = FakeHls.instances[0];
    assert.equal(first.config.enableWorker, false);
    assert.equal(first.attached, audio);
    assert.equal(first.loaded, PROXY_URL);
    assert.equal(player.isPlaying, true);
    assert.equal(player.error, null);

    // Fatal HLS error: resolve a fresh stream once and start a new instance.
    first.emit(FakeHls.Events.ERROR, { fatal: true });
    await tick();
    await tick();
    assert.equal(first.destroyed, true);
    assert.equal(calls.length, 2);
    assert.equal(FakeHls.instances.length, 2);
    const second = FakeHls.instances[1];
    assert.equal(second.loaded, PROXY_URL);
    assert.equal(player.error, null);
    assert.equal(player.isPlaying, true);

    // A second fatal error stops playback and shows a readable message.
    second.emit(FakeHls.Events.ERROR, { fatal: true });
    await tick();
    await tick();
    assert.equal(calls.length, 2);
    assert.equal(player.isPlaying, false);
    assert.match(player.error, /^Couldn’t play “Song HLS”\./);
    assert.equal(errors.length, 1);
    assert.equal(errors[0], player.error);
    assert.equal(player._hls, null);

    // Non-fatal errors are ignored.
    player.reset();
    assert.equal(second.destroyed, true);
  } finally {
    if (previous === undefined) delete globalThis.Hls;
    else globalThis.Hls = previous;
  }
});

test('reset destroys the active HLS instance', async () => {
  const previous = globalThis.Hls;
  class FakeHls {
    static instances = [];
    static isSupported() {
      return true;
    }
    static Events = { MEDIA_ATTACHED: 'a', MANIFEST_PARSED: 'b', ERROR: 'c' };
    constructor() {
      this.handlers = {};
      this.destroyed = false;
      FakeHls.instances.push(this);
    }
    on(event, callback) {
      this.handlers[event] = callback;
    }
    attachMedia() {
      this.handlers.a?.();
    }
    loadSource() {
      this.handlers.b?.();
    }
    destroy() {
      this.destroyed = true;
    }
  }
  FakeHls.instances = [];
  globalThis.Hls = FakeHls;
  try {
    const { player } = makePlayer(async () => ({ url: PROXY_URL, isHLS: true }));
    await player.play(TRACK_HLS);
    assert.equal(FakeHls.instances.length, 1);
    player.reset();
    assert.equal(FakeHls.instances[0].destroyed, true);
    assert.equal(player._hls, null);
  } finally {
    if (previous === undefined) delete globalThis.Hls;
    else globalThis.Hls = previous;
  }
});

test('HLS without hls.js or native support shows a readable error', async () => {
  const previous = globalThis.Hls;
  delete globalThis.Hls;
  try {
    const { player, audio } = makePlayer(async () => ({ url: PROXY_URL, isHLS: true }));
    const errors = [];
    player.on('error', (message) => errors.push(message));
    await player.play(TRACK_HLS);
    assert.equal(player.isPlaying, false);
    assert.equal(player.error, 'Couldn’t play “Song HLS”. This song streams in HLS, which this window cannot play.');
    assert.deepEqual(errors, [player.error]);
    assert.equal(audio.src, '');
  } finally {
    if (previous !== undefined) globalThis.Hls = previous;
  }
});

test('progressive audio errors still retry the resolver once, then explain', async () => {
  let fail = false;
  const { player, audio, calls } = makePlayer(async () => {
    if (fail) throw new Error('expired');
    return { url: 'https://cdn.example/song.mp3', isHLS: false };
  });
  await player.play(TRACK_HLS);
  assert.equal(calls.length, 1);
  audio.error = { code: 4 };
  audio.dispatchEvent(new Event('error'));
  await tick();
  await tick();
  assert.equal(calls.length, 2);
  assert.equal(player.error, null);
  fail = true;
  audio.error = { code: 4 };
  audio.dispatchEvent(new Event('error'));
  await tick();
  await tick();
  assert.equal(player.isPlaying, false);
  assert.match(player.error, /Couldn’t play “Song HLS”\. This track is not available to stream right now\./);
});
