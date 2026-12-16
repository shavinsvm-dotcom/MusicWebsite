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
  }

  play() {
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
  const pending = new Map();
  return {
    raf(callback) {
      const id = nextId++;
      pending.set(id, callback);
      return id;
    },
    caf(id) {
      pending.delete(id);
    },
    step() {
      const entries = [...pending.entries()];
      pending.clear();
      for (const [, callback] of entries) callback();
    },
    get size() {
      return pending.size;
    },
  };
}

function makePlayer({ resolvePlayUrl } = {}) {
  const audio = new FakeAudio();
  const frames = fakeRaf();
  const local = createLocal();
  const calls = [];
  const api = {
    async resolvePlayUrl(trackId) {
      calls.push(trackId);
      if (resolvePlayUrl) return resolvePlayUrl(trackId, calls.length);
      return `https://stream.test/${trackId}.m3u8`;
    },
  };
  const player = new Player({ api, local, audio, raf: frames.raf, caf: frames.caf, now: () => 1000 });
  return { player, audio, frames, local, calls };
}

const TRACK_A = { trackId: 'a', title: 'Song A', artist: 'Artist', duration: 200 };
const TRACK_B = { trackId: 'b', title: 'Song B', artist: 'Artist', duration: 180 };
const TRACK_C = { trackId: 'c', title: 'Song C', artist: 'Artist', duration: 160 };

test('single animation frame loop runs only while playing', async () => {
  const { player, audio, frames } = makePlayer();
  const seen = [];
  player.onFrame((time) => seen.push(time));

  assert.equal(player.loopRunning, false);
  assert.equal(frames.size, 0);

  await player.play(TRACK_A, [TRACK_A, TRACK_B]);
  assert.equal(player.isPlaying, true);
  assert.equal(player.loopRunning, true);
  assert.equal(frames.size, 1, 'one frame callback is scheduled');

  audio.currentTime = 12.5;
  frames.step();
  assert.deepEqual(seen, [12.5]);
  assert.equal(frames.size, 1, 'still exactly one frame callback after a tick');

  audio.currentTime = 13;
  frames.step();
  assert.deepEqual(seen, [12.5, 13]);

  player.pause();
  assert.equal(player.isPlaying, false);
  assert.equal(player.loopRunning, false);
  assert.equal(frames.size, 0);

  frames.step();
  assert.deepEqual(seen, [12.5, 13], 'no frames run while paused');
});

test('play resolves a fresh /play link and emits trackStarted', async () => {
  const { player, calls } = makePlayer();
  const started = [];
  player.on('trackStarted', (track) => started.push(track.trackId));
  await player.play(TRACK_A, [TRACK_A, TRACK_B]);
  assert.deepEqual(calls, ['a']);
  assert.deepEqual(started, ['a']);
  assert.equal(player.current.title, 'Song A');
  assert.equal(player.queue.length, 2);
});

test('stream link failure keeps a readable error on the player', async () => {
  const { player, frames } = makePlayer({
    resolvePlayUrl: async () => {
      throw new Error('This track is not available to stream.');
    },
  });
  const errors = [];
  player.on('error', (message) => errors.push(message));
  await player.play(TRACK_A);
  assert.equal(player.isPlaying, false);
  assert.equal(player.loopRunning, false);
  assert.equal(frames.size, 0);
  assert.match(player.error, /Couldn’t play “Song A”\./);
  assert.match(player.error, /This track is not available to stream\./);
  assert.equal(errors.length, 1);
  assert.equal(errors[0], player.error);
});

test('audio error retries the stream link once, then shows the reason', async () => {
  let fail = false;
  const { player, audio, calls } = makePlayer({
    resolvePlayUrl: async (trackId, count) => {
      if (fail) throw new Error('expired');
      return `https://stream.test/${trackId}.m3u8?try=${count}`;
    },
  });
  const errors = [];
  player.on('error', (message) => errors.push(message));
  await player.play(TRACK_A);
  assert.equal(calls.length, 1);

  // First audio error: mint a new link and try again.
  audio.error = { code: 4 };
  audio.dispatchEvent(new Event('error'));
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(calls.length, 2);
  assert.equal(player.error, null);
  assert.equal(errors.length, 0);

  // Second audio error: stop and explain.
  audio.error = { code: 4 };
  audio.dispatchEvent(new Event('error'));
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(player.isPlaying, false);
  assert.match(player.error, /Couldn’t play “Song A”\. This track is not available to stream right now\./);
  assert.equal(errors.length, 1);
});

test('next, previous, repeat and queue edits', async () => {
  const { player } = makePlayer();
  await player.play(TRACK_A, [TRACK_A, TRACK_B, TRACK_C]);
  assert.deepEqual(player.upNextTracks().map((track) => track.trackId), ['b', 'c']);

  await player.next(true);
  assert.equal(player.current.trackId, 'b');

  player.repeatMode = 'one';
  await player.next(false);
  assert.equal(player.current.trackId, 'b', 'repeat one keeps the same track on natural end');

  player.repeatMode = 'off';
  player.playNext(TRACK_A);
  assert.deepEqual(player.queue.map((track) => track.trackId), ['b', 'a', 'c']);
  assert.deepEqual(player.upNextTracks().map((track) => track.trackId), ['a', 'c']);

  player.addToQueue({ trackId: 'd', title: 'Song D', artist: 'Artist', duration: 100 });
  assert.deepEqual(player.queue.map((track) => track.trackId), ['b', 'a', 'c', 'd']);

  player.removeFromQueue('c');
  assert.deepEqual(player.queue.map((track) => track.trackId), ['b', 'a', 'd']);

  player.moveUpNext(1, 0);
  assert.deepEqual(player.upNextTracks().map((track) => track.trackId), ['d', 'a']);

  player.clearUpNext();
  assert.deepEqual(player.queue.map((track) => track.trackId), ['b']);

  await player.previous();
  assert.equal(player.current.trackId, 'b');
});

test('progress events fire on pause and reset clears playback', async () => {
  const { player, audio, frames } = makePlayer();
  const progress = [];
  player.on('progress', (value) => progress.push(value));
  await player.play(TRACK_A);
  audio.currentTime = 42;
  player.pause();
  assert.equal(progress.length, 1);
  assert.equal(progress[0].trackId, 'a');
  assert.equal(progress[0].position, 42);
  assert.equal(progress[0].duration, 200);

  player.reset();
  assert.equal(player.current, null);
  assert.equal(player.queue.length, 0);
  assert.equal(player.loopRunning, false);
  assert.equal(frames.size, 0);
});
