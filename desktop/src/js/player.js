// Playback engine. One HTMLAudioElement, one requestAnimationFrame loop that
// runs only while audio is playing and reads the audio clock. Lyrics, karaoke
// word fill and the progress ring subscribe to that single loop.

import { Emitter } from './emitter.js';
import { clamp } from './settle.js';

export class Player extends Emitter {
  constructor({ api, local, audio, raf, caf, now } = {}) {
    super();
    this.api = api;
    this.local = local;
    this.audio = audio || new Audio();
    this.raf = raf || ((cb) => requestAnimationFrame(cb));
    this.caf = caf || ((id) => cancelAnimationFrame(id));
    this.now = now || (() => performance.now());

    this.current = null;
    this.queue = [];
    this.isPlaying = false;
    this.isLoadingStream = false;
    this.duration = 0;
    this.time = 0;
    this.error = null;
    this.isShuffled = false;
    this.repeatMode = 'off'; // off | all | one
    this.history = [];
    this.shuffleBag = [];
    this.sleepTimerEnd = null;
    this.volume = local?.getPrefs().volume ?? 0.9;

    this._frame = null;
    this._frameSubs = new Set();
    this._loadSerial = 0;
    this._retriedStream = false;
    this._retryingStream = false;
    this._hls = null;
    this._hlsUrl = null;
    this._sleepTimeout = null;
    this._sleepFade = null;
    this._lastProgressAt = 0;
    this._progressTimer = null;
    this._suppressPauseSave = false;

    this.audio.preload = 'auto';
    try {
      this.audio.volume = clamp(this.volume, 0, 1);
    } catch {
      // Ignore audio volume failures in headless test environments.
    }
    this._bindAudio();
  }

  _bindAudio() {
    const audio = this.audio;
    audio.addEventListener('play', () => {
      this.isPlaying = true;
      this._startLoop();
      this.emit('state');
    });
    audio.addEventListener('playing', () => {
      this.isPlaying = true;
      this.isLoadingStream = false;
      this.error = null;
      this._startLoop();
      this.emit('state');
    });
    audio.addEventListener('pause', () => {
      this.isPlaying = false;
      this._stopLoop();
      if (!this._suppressPauseSave) this._saveProgress();
      this.emit('state');
    });
    audio.addEventListener('waiting', () => {
      this.emit('state');
    });
    audio.addEventListener('canplay', () => {
      this.isLoadingStream = false;
      this.emit('state');
    });
    audio.addEventListener('timeupdate', () => {
      if (!this.isPlaying) {
        this.time = Number(this.audio.currentTime) || 0;
        this.emit('time');
      } else {
        this.time = Number(this.audio.currentTime) || 0;
      }
      const now = this.now();
      if (this.isPlaying && now - this._lastProgressAt > 10000) {
        this._lastProgressAt = now;
        this._saveProgress();
      }
    });
    audio.addEventListener('durationchange', () => {
      const value = Number(this.audio.duration);
      if (Number.isFinite(value) && value > 0) {
        this.duration = value;
      }
      this.emit('duration');
    });
    audio.addEventListener('loadedmetadata', () => {
      const value = Number(this.audio.duration);
      if (Number.isFinite(value) && value > 0) {
        this.duration = value;
      }
      this.emit('duration');
    });
    audio.addEventListener('seeked', () => {
      this.time = Number(this.audio.currentTime) || 0;
      this.emit('time');
      this.emit('seek');
    });
    audio.addEventListener('ended', () => {
      this._handleEnded();
    });
    audio.addEventListener('error', () => {
      this._handleAudioError();
    });
  }

  // ---- Single animation frame loop (only while playing) -------------------

  _startLoop() {
    if (this._frame !== null) return;
    const tick = () => {
      this._frame = this.raf(tick);
      const t = Number(this.audio.currentTime);
      if (Number.isFinite(t)) this.time = t;
      for (const callback of this._frameSubs) {
        try {
          callback(this.time, this);
        } catch (error) {
          console.error('Frame subscriber failed', error);
        }
      }
    };
    this._frame = this.raf(tick);
  }

  _stopLoop() {
    if (this._frame === null) return;
    this.caf(this._frame);
    this._frame = null;
  }

  /** Subscribe to the shared audio-clock loop. Returns an unsubscribe function. */
  onFrame(callback) {
    this._frameSubs.add(callback);
    return () => this._frameSubs.delete(callback);
  }

  /** True when the loop is currently running (used by the tests). */
  get loopRunning() {
    return this._frame !== null;
  }

  /** Audio clock for lyric timing. */
  liveTime() {
    if (this.isPlaying) {
      const t = Number(this.audio.currentTime);
      if (Number.isFinite(t)) return Math.max(0, t);
    }
    return Math.max(0, this.time);
  }

  // ---- Playback control ---------------------------------------------------

  async play(track, queue = null) {
    if (!track) return;
    if (Array.isArray(queue) && queue.length > 0) {
      this.queue = queue.some((item) => item.trackId === track.trackId) ? [...queue] : [track, ...queue];
    } else if (!this.queue.some((item) => item.trackId === track.trackId)) {
      this.queue = [track];
    }
    this._resetShuffleBag();

    if (this.current && this.current.trackId === track.trackId) {
      if (!this.isPlaying) this.resume();
      return;
    }

    this.current = { ...track };
    this.time = 0;
    this.duration = Number(track.duration) || 0;
    this.error = null;
    this.isLoadingStream = false;
    this._retriedStream = false;
    this.emit('track', this.current);
    this.emit('state');
    this.emit('trackStarted', this.current);
    await this._loadCurrent();
  }

  async _loadCurrent() {
    const track = this.current;
    if (!track) return;
    const serial = ++this._loadSerial;
    this._retriedStream = false;
    this.isLoadingStream = true;
    this.error = null;
    this.emit('state');
    const startedAt = this.now();
    this._destroyHls();
    try {
      const stream = await this._resolveStream(track);
      if (serial !== this._loadSerial || this.current?.trackId !== track.trackId) return;
      this._playStream(stream, startedAt);
    } catch (error) {
      if (serial !== this._loadSerial) return;
      this.isLoadingStream = false;
      this.isPlaying = false;
      this._stopLoop();
      const reason = error?.message || 'The stream link could not be made.';
      this.error = `Couldn’t play “${track.title}”. ${reason}`;
      this.emit('state');
      this.emit('error', this.error);
    }
  }

  async _resolveStream(track) {
    if (this.api && typeof this.api.resolveStream === 'function') {
      const stream = await this.api.resolveStream(track);
      if (stream && typeof stream === 'object') {
        if (typeof stream.url !== 'string' || !stream.url) {
          throw new Error('The stream link could not be made.');
        }
        return {
          url: stream.url,
          isHLS: stream.isHLS === true,
          codec: stream.codec || '',
          mimeType: stream.mimeType || '',
          source: stream.source || '',
        };
      }
      if (typeof stream === 'string' && stream) return { url: stream, isHLS: false };
    }
    const url = await this.api.resolvePlayUrl(track.trackId);
    return { url, isHLS: false };
  }

  _canUseHls() {
    return Boolean(globalThis.Hls && typeof globalThis.Hls.isSupported === 'function' && globalThis.Hls.isSupported());
  }

  _supportsNativeHls() {
    try {
      return typeof this.audio.canPlayType === 'function' && Boolean(this.audio.canPlayType('application/vnd.apple.mpegurl'));
    } catch {
      return false;
    }
  }

  _destroyHls() {
    if (this._hls) {
      const hls = this._hls;
      this._hls = null;
      this._hlsUrl = null;
      try {
        hls.destroy();
      } catch {
        // The instance may already be torn down.
      }
    }
    this._hlsUrl = null;
  }

  _playStream(stream, startedAt) {
    if (!stream || !stream.url) throw new Error('The stream link could not be made.');
    if (stream.isHLS) {
      if (this._canUseHls()) {
        this._startHls(stream.url, startedAt);
        return;
      }
      if (this._supportsNativeHls()) {
        this._playUrl(stream.url, startedAt);
        return;
      }
      throw new Error('This song streams in HLS, which this window cannot play.');
    }
    this._playUrl(stream.url, startedAt);
  }

  _startHls(url, startedAt) {
    const Hls = globalThis.Hls;
    this._destroyHls();
    const hls = new Hls({ enableWorker: false, lowLatencyMode: false });
    this._hls = hls;
    this._hlsUrl = url;
    this.isLoadingStream = true;
    hls.on(Hls.Events.MEDIA_ATTACHED, () => {
      if (this._hls !== hls) return;
      hls.loadSource(url);
    });
    hls.on(Hls.Events.MANIFEST_PARSED, () => {
      if (this._hls !== hls) return;
      this.isLoadingStream = true;
      this._pendingLoadStartedAt = startedAt;
      const promise = this.audio.play();
      if (promise && typeof promise.catch === 'function') {
        promise.catch((error) => this._handlePlayRejection(error));
      }
    });
    hls.on(Hls.Events.ERROR, (_event, data) => {
      if (this._hls !== hls) return;
      if (data && data.fatal) {
        this._handleStreamFailure();
      }
    });
    try {
      hls.attachMedia(this.audio);
    } catch (error) {
      this._hls = null;
      try {
        hls.destroy();
      } catch {
        // Ignore.
      }
      throw error;
    }
  }

  _playUrl(url, startedAt) {
    this._destroyHls();
    const audio = this.audio;
    audio.src = url;
    this.isLoadingStream = true;
    this._pendingLoadStartedAt = startedAt;
    const promise = audio.play();
    if (promise && typeof promise.catch === 'function') {
      promise.catch((error) => this._handlePlayRejection(error));
    }
  }

  _handlePlayRejection(error) {
    // AbortError happens when a newer track replaces this one; it is not a
    // failure the listener needs to see.
    if (error && error.name === 'AbortError') return;
    if (!this.error && this.current) {
      this.isLoadingStream = false;
      this.isPlaying = false;
      this._stopLoop();
      this.error = `Couldn’t play “${this.current.title}”. The audio could not start. Tap play to try again.`;
      this.emit('state');
      this.emit('error', this.error);
    }
  }

  async _handleStreamFailure() {
    const track = this.current;
    if (!track) return;
    if (this._retryingStream) return;
    const serial = this._loadSerial;
    this._destroyHls();
    if (!this._retriedStream) {
      // A stream link can expire or the source can fail mid-song; resolve one
      // fresh stream (with its own source fallback) before showing an error.
      this._retriedStream = true;
      this._retryingStream = true;
      this.error = null;
      try {
        const stream = await this._resolveStream(track);
        if (serial !== this._loadSerial || this.current?.trackId !== track.trackId) return;
        this._playStream(stream, this.now());
        return;
      } catch {
        // Fall through to the readable error.
      } finally {
        this._retryingStream = false;
      }
    }
    if (serial !== this._loadSerial || this.current?.trackId !== track.trackId) return;
    this.isLoadingStream = false;
    this.isPlaying = false;
    this._stopLoop();
    const code = Number(this.audio.error?.code) || 0;
    const detail = code === 2
      ? 'The network stream was interrupted.'
      : code === 3
        ? 'The audio data could not be decoded.'
        : code === 4
          ? 'This track is not available to stream right now.'
          : 'The stream could not be played.';
    this.error = `Couldn’t play “${track.title}”. ${detail}`;
    this.emit('state');
    this.emit('error', this.error);
  }

  async _handleAudioError() {
    await this._handleStreamFailure();
  }

  async toggle() {
    if (!this.current) {
      if (this.queue.length > 0) await this.play(this.queue[0], this.queue);
      return;
    }
    if (this.isPlaying) this.pause();
    else this.resume();
  }

  pause() {
    this._suppressPauseSave = true;
    try {
      this.audio.pause();
    } finally {
      this._suppressPauseSave = false;
    }
    this.isPlaying = false;
    this._stopLoop();
    this._saveProgress();
    this.emit('state');
  }

  async resume() {
    if (!this.current) {
      if (this.queue.length > 0) await this.play(this.queue[0], this.queue);
      return;
    }
    if (!this.audio.src || this.error) {
      await this._loadCurrent();
      return;
    }
    this.error = null;
    try {
      await this.audio.play();
    } catch (error) {
      if (error && error.name === 'AbortError') return;
      this.error = `Couldn’t play “${this.current.title}”. Tap play to try again.`;
      this.emit('state');
    }
  }

  seek(seconds) {
    if (!this.current) return;
    const max = this.duration > 0 ? this.duration : Number(this.audio.duration) || 0;
    const target = clamp(Number(seconds) || 0, 0, max > 0 ? max : 0);
    try {
      this.audio.currentTime = target;
    } catch {
      // The stream may not be seekable yet.
    }
    this.time = target;
    this.emit('time');
    if (!this.isPlaying) this._saveProgress();
  }

  // ---- Queue --------------------------------------------------------------

  currentIndex() {
    if (!this.current) return -1;
    return this.queue.findIndex((track) => track.trackId === this.current.trackId);
  }

  upNextTracks() {
    if (!this.current) return [];
    if (this.isShuffled) {
      return this.shuffleBag
        .map((id) => this.queue.find((track) => track.trackId === id))
        .filter(Boolean);
    }
    const index = this.currentIndex();
    if (index < 0) return [];
    return this.queue.slice(index + 1);
  }

  _resetShuffleBag() {
    this.shuffleBag = this.queue
      .map((track) => track.trackId)
      .filter((id) => id !== this.current?.trackId);
    if (this.isShuffled) this._shuffle(this.shuffleBag);
  }

  _shuffle(array) {
    for (let i = array.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [array[i], array[j]] = [array[j], array[i]];
    }
    return array;
  }

  toggleShuffle() {
    this.isShuffled = !this.isShuffled;
    this._resetShuffleBag();
    this.emit('state');
  }

  cycleRepeat() {
    this.repeatMode = this.repeatMode === 'off' ? 'all' : this.repeatMode === 'all' ? 'one' : 'off';
    this.emit('state');
  }

  async next(manual = true) {
    if (!this.current) return;
    const queue = this.queue;
    if (queue.length === 0) return;
    this.history.push(this.current.trackId);

    if (this.repeatMode === 'one' && !manual) {
      this.seek(0);
      await this.resume();
      return;
    }

    let nextTrack = null;
    if (this.isShuffled) {
      while (this.shuffleBag.length > 0 && !nextTrack) {
        const id = this.shuffleBag.shift();
        nextTrack = queue.find((track) => track.trackId === id) || null;
      }
      if (!nextTrack && (this.repeatMode === 'all' || manual)) {
        this.shuffleBag = queue.map((track) => track.trackId).filter((id) => id !== this.current.trackId);
        this._shuffle(this.shuffleBag);
        const id = this.shuffleBag.shift();
        nextTrack = queue.find((track) => track.trackId === id) || null;
      }
      if (!nextTrack && this.repeatMode === 'off' && manual) {
        nextTrack = queue[0] || null;
      }
    } else {
      const index = this.currentIndex();
      const nextIndex = index + 1;
      if (nextIndex < queue.length) {
        nextTrack = queue[nextIndex];
      } else if (this.repeatMode === 'all' || manual) {
        nextTrack = queue[0];
      }
    }

    if (!nextTrack) {
      this.isPlaying = false;
      this._stopLoop();
      this.emit('state');
      return;
    }

    const wasPlaying = this.isPlaying;
    this.current = { ...nextTrack };
    this.time = 0;
    this.duration = Number(nextTrack.duration) || 0;
    this.error = null;
    this.emit('track', this.current);
    this.emit('state');
    this.emit('trackStarted', this.current);
    await this._loadCurrent();
    if (!wasPlaying && manual) this.pause();
  }

  async previous() {
    if (!this.current) return;
    if (this.time > 3) {
      this.seek(0);
      return;
    }
    const queue = this.queue;
    if (queue.length === 0) return;
    const index = this.currentIndex();
    const prevIndex = index > 0 ? index - 1 : (this.repeatMode === 'all' ? queue.length - 1 : 0);
    const target = queue[prevIndex] || queue[0];
    this.current = { ...target };
    this.time = 0;
    this.duration = Number(target.duration) || 0;
    this.error = null;
    this.emit('track', this.current);
    this.emit('state');
    this.emit('trackStarted', this.current);
    await this._loadCurrent();
  }

  playNext(track) {
    if (!track) return;
    if (!this.current) {
      this.play(track);
      return;
    }
    const queue = this.queue.filter((item) => item.trackId !== track.trackId);
    const index = queue.findIndex((item) => item.trackId === this.current.trackId);
    const insertAt = index >= 0 ? index + 1 : 0;
    queue.splice(insertAt, 0, track);
    this.queue = queue;
    this._resetShuffleBag();
    this.emit('state');
  }

  addToQueue(track) {
    if (!track) return;
    if (!this.current) {
      this.play(track);
      return;
    }
    if (this.queue.some((item) => item.trackId === track.trackId)) return;
    this.queue.push(track);
    if (this.isShuffled) this.shuffleBag.push(track.trackId);
    this.emit('state');
  }

  async jumpTo(track) {
    if (!track) return;
    const index = this.queue.findIndex((item) => item.trackId === track.trackId);
    if (index < 0) return;
    if (this.current?.trackId === track.trackId) {
      if (!this.isPlaying) this.resume();
      return;
    }
    this.history.push(this.current?.trackId || '');
    this.current = { ...this.queue[index] };
    this.time = 0;
    this.duration = Number(this.current.duration) || 0;
    this.error = null;
    this.emit('track', this.current);
    this.emit('state');
    this.emit('trackStarted', this.current);
    await this._loadCurrent();
  }

  removeFromQueue(trackId) {
    if (this.current?.trackId === trackId) return;
    this.queue = this.queue.filter((track) => track.trackId !== trackId);
    this.shuffleBag = this.shuffleBag.filter((id) => id !== trackId);
    this.emit('state');
  }

  moveUpNext(fromIndex, toIndex) {
    if (!this.current) return;
    const index = this.currentIndex();
    if (index < 0) return;
    const upcoming = this.queue.slice(index + 1);
    if (fromIndex < 0 || fromIndex >= upcoming.length) return;
    const target = Math.max(0, Math.min(toIndex, upcoming.length - 1));
    const [moved] = upcoming.splice(fromIndex, 1);
    upcoming.splice(target, 0, moved);
    this.queue = [...this.queue.slice(0, index + 1), ...upcoming];
    this.shuffleBag = upcoming.map((track) => track.trackId);
    this.emit('state');
  }

  clearUpNext() {
    if (!this.current) return;
    this.queue = [this.current];
    this.shuffleBag = [];
    this.emit('state');
  }

  // ---- Volume, sleep timer, progress -------------------------------------

  setVolume(value) {
    this.volume = clamp(Number(value) || 0, 0, 1);
    try {
      this.audio.volume = this.volume;
    } catch {
      // Ignore.
    }
    this.local?.setPrefs({ volume: this.volume });
    this.emit('state');
  }

  setSleepTimer(minutes) {
    this.cancelSleepTimer();
    const value = Number(minutes) || 0;
    if (value <= 0) {
      this.emit('state');
      return;
    }
    const totalMs = value * 60 * 1000;
    const fadeMs = Math.min(10000, Math.max(1000, totalMs - 1000));
    this.sleepTimerEnd = Date.now() + totalMs;
    this._sleepTimeout = setTimeout(() => {
      const steps = 20;
      let step = 0;
      this._sleepFade = setInterval(() => {
        step += 1;
        try {
          this.audio.volume = clamp(1 - step / steps, 0, 1);
        } catch {
          // Ignore.
        }
        if (step >= steps) {
          clearInterval(this._sleepFade);
          this._sleepFade = null;
          this.pause();
          this.sleepTimerEnd = null;
          this.setVolume(this.volume);
          this.emit('state');
        }
      }, Math.max(30, fadeMs / steps));
    }, Math.max(0, totalMs - fadeMs));
    this.emit('state');
  }

  cancelSleepTimer() {
    if (this._sleepTimeout) clearTimeout(this._sleepTimeout);
    if (this._sleepFade) clearInterval(this._sleepFade);
    this._sleepTimeout = null;
    this._sleepFade = null;
    this.sleepTimerEnd = null;
    this.setVolume(this.volume);
    this.emit('state');
  }

  sleepTimerText() {
    if (!this.sleepTimerEnd) return null;
    const remaining = Math.max(0, this.sleepTimerEnd - Date.now());
    const minutes = Math.max(1, Math.ceil(remaining / 60000));
    return `${minutes} min`;
  }

  _saveProgress(completed = false) {
    if (!this.current) return;
    const position = Number(this.audio.currentTime) || this.time || 0;
    if (!completed && position < 1) return;
    this.emit('progress', {
      trackId: this.current.trackId,
      position,
      duration: this.duration || Number(this.audio.duration) || Number(this.current.duration) || 0,
      completed,
    });
  }

  _handleEnded() {
    this.isPlaying = false;
    this._stopLoop();
    this._saveProgress(true);
    this.emit('ended', this.current);
    if (this.repeatMode === 'one') {
      this.seek(0);
      this.resume();
      return;
    }
    this.next(false);
  }

  clearError() {
    this.error = null;
    this.emit('state');
  }

  reset() {
    this._loadSerial += 1;
    this._retryingStream = false;
    this._destroyHls();
    this.cancelSleepTimer();
    this._suppressPauseSave = true;
    try {
      this.audio.pause();
      this.audio.removeAttribute('src');
      this.audio.load();
    } catch {
      // Ignore.
    } finally {
      this._suppressPauseSave = false;
    }
    this._stopLoop();
    this.current = null;
    this.queue = [];
    this.isPlaying = false;
    this.isLoadingStream = false;
    this.time = 0;
    this.duration = 0;
    this.error = null;
    this.history = [];
    this.shuffleBag = [];
    this.emit('track', null);
    this.emit('state');
  }
}
