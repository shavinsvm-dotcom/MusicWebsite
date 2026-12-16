'use strict';

// YouTube stream resolver ported from ios/MOTIF/YouTubeProvider.swift (Liner's
// InnerTube playback strategy: VISIONOS, ANDROID_VR, then WEB_REMIX, with a
// visitor-id refresh when YouTube asks for a bot check).

const SAFARI_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';
const VISIONOS_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
const ANDROID_VR_UA = 'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';

const PROFILES = [
  {
    name: 'VISIONOS',
    version: '1.02',
    clientID: '101',
    origin: 'https://www.youtube.com',
    userAgent: VISIONOS_UA,
    context: { osName: 'visionOS', osVersion: '26.5.23O471', deviceMake: 'Apple', deviceModel: 'RealityDevice17,1' },
  },
  {
    name: 'ANDROID_VR',
    version: '1.65.10',
    clientID: '28',
    origin: 'https://www.youtube.com',
    userAgent: ANDROID_VR_UA,
    context: { osName: 'Android', osVersion: '12L', deviceMake: 'Oculus', deviceModel: 'Quest 3', androidSdkVersion: 32 },
  },
  {
    name: 'WEB_REMIX',
    version: '1.20260911.08.00',
    clientID: '67',
    origin: 'https://music.youtube.com',
    userAgent: SAFARI_UA,
    context: {},
  },
];

class ProviderError extends Error {
  constructor(message, code = 'unavailable') {
    super(message);
    this.name = 'ProviderError';
    this.code = code;
  }
}

function intValue(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value);
  if (typeof value === 'string' && /^-?\d+$/.test(value)) return Number(value);
  return null;
}

function expiryFrom(url) {
  try {
    const value = new URL(url).searchParams.get('expire');
    const seconds = Number(value);
    if (Number.isFinite(seconds) && seconds > 0) return new Date(seconds * 1000).toISOString();
  } catch {
    // Ignore unreadable URLs.
  }
  return null;
}

function validatePlayability(response) {
  const status = response && typeof response === 'object' ? response.playabilityStatus : null;
  if (!status || typeof status !== 'object') return;
  if (status.status === 'OK') return;
  const reason = status.reason || 'YouTube refused playback.';
  throw new ProviderError(String(reason), 'unavailable');
}

function bestAudioFormat(response) {
  const streaming = response && response.streamingData;
  const formats = streaming && Array.isArray(streaming.adaptiveFormats) ? streaming.adaptiveFormats : [];
  const audio = formats.filter((format) => {
    const mime = String(format?.mimeType || '');
    return mime.startsWith('audio/mp4') && !mime.includes('video');
  });
  return audio.find((format) => intValue(format.itag) === 140)
    || audio.find((format) => intValue(format.itag) === 139)
    || audio[0]
    || null;
}

function createSession({ fetchImpl = globalThis.fetch, timeoutMs = 25000 } = {}) {
  let cachedVisitor = null;
  let visitorFetchedAt = 0;
  let visitorFailedAt = 0;
  let pendingVisitor = null;

  async function fetchWithTimeout(url, options = {}, ms = timeoutMs) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), ms);
    try {
      return await fetchImpl(url, { ...options, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  async function fetchVisitorToken() {
    async function get(url, ms) {
      try {
        const response = await fetchWithTimeout(url, {
          headers: { 'User-Agent': SAFARI_UA, 'Accept-Language': 'en-US,en;q=0.9' },
        }, ms);
        if (!response.ok) return null;
        return await response.text();
      } catch {
        return null;
      }
    }
    const [script, home] = await Promise.all([
      get('https://www.youtube.com/sw.js_data', 3000),
      get('https://www.youtube.com/', 4000),
    ]);
    for (const text of [script, home]) {
      if (!text) continue;
      const token = text.match(/Cg[s-v][A-Za-z0-9_-]{20,}/);
      if (token) return token[0];
      const quoted = text.match(/"VISITOR_DATA":"([^"]+)"/);
      if (quoted) return quoted[1];
    }
    return '';
  }

  async function visitorData() {
    if (cachedVisitor && Date.now() - visitorFetchedAt < 5.5 * 3600 * 1000) return cachedVisitor;
    if (pendingVisitor) return pendingVisitor;
    if (visitorFailedAt && Date.now() - visitorFailedAt < 300 * 1000) return cachedVisitor || '';
    pendingVisitor = fetchVisitorToken().then((value) => {
      pendingVisitor = null;
      if (value) {
        cachedVisitor = value;
        visitorFetchedAt = Date.now();
        visitorFailedAt = 0;
      } else {
        visitorFailedAt = Date.now();
      }
      return value || cachedVisitor || '';
    });
    return pendingVisitor;
  }

  function resetVisitor() {
    cachedVisitor = null;
    visitorFetchedAt = 0;
    visitorFailedAt = 0;
  }

  function needsFreshVisitor(response) {
    const status = response && response.playabilityStatus;
    if (!status || status.status === 'OK') return false;
    const reason = String(status.reason || '').toLowerCase();
    return reason.includes('bot') || reason.includes('sign in');
  }

  async function playerResponse(id, profile) {
    const url = `${profile.origin}/youtubei/v1/player?prettyPrint=false`;
    const visitor = await visitorData();
    const client = {
      clientName: profile.name,
      clientVersion: profile.version,
      hl: 'en',
      gl: 'US',
      userAgent: profile.userAgent,
      ...profile.context,
    };
    if (visitor) client.visitorData = visitor;
    const body = {
      videoId: id,
      contentCheckOk: true,
      racyCheckOk: true,
      context: { client, user: { lockedSafetyMode: false } },
    };
    const headers = {
      'Content-Type': 'application/json',
      Accept: 'application/json',
      'X-YouTube-Client-Name': profile.clientID,
      'X-YouTube-Client-Version': profile.version,
      'X-Origin': profile.origin,
      'User-Agent': profile.userAgent,
    };
    if (visitor) headers['X-Goog-Visitor-Id'] = visitor;

    let response;
    try {
      response = await fetchWithTimeout(url, { method: 'POST', headers, body: JSON.stringify(body) });
    } catch (error) {
      throw new ProviderError('YouTube could not be reached. Check your connection.', 'requestFailed');
    }
    if (!response.ok) {
      throw new ProviderError(`YouTube ${profile.name} returned HTTP ${response.status}.`, 'unavailable');
    }
    let parsed;
    try {
      parsed = await response.json();
    } catch {
      throw new ProviderError('YouTube returned an unreadable response.', 'badResponse');
    }
    if (!parsed || typeof parsed !== 'object') {
      throw new ProviderError('YouTube returned an unreadable response.', 'badResponse');
    }
    return parsed;
  }

  async function playerResponseWithBotRetry(id, profile) {
    let response = await playerResponse(id, profile);
    if (needsFreshVisitor(response)) {
      resetVisitor();
      response = await playerResponse(id, profile);
    }
    return response;
  }

  async function assertReachable(url, contentLength) {
    const offset = (contentLength || 0) > 1048576 ? 1048576 : 0;
    let response;
    try {
      response = await fetchWithTimeout(url, {
        headers: {
          'User-Agent': SAFARI_UA,
          Range: `bytes=${offset}-${offset}`,
        },
      }, 12000);
    } catch {
      throw new ProviderError('YouTube refused the audio stream.', 'unavailable');
    }
    if (response.status !== 200 && response.status !== 206) {
      throw new ProviderError(`YouTube refused the audio stream (HTTP ${response.status}).`, 'unavailable');
    }
  }

  async function streamForTrack(track) {
    const providerID = String(track?.providerTrackID || track?.trackId || '');
    if (!providerID.startsWith('yt:')) {
      throw new ProviderError('The track could not be found.', 'notFound');
    }
    const id = providerID.slice(3);
    if (!/^[A-Za-z0-9_-]{11}$/.test(id)) {
      throw new ProviderError('The track could not be found.', 'notFound');
    }

    let lastError = null;
    for (const profile of PROFILES) {
      try {
        const response = await playerResponseWithBotRetry(id, profile);
        validatePlayability(response);
        const format = bestAudioFormat(response);
        if (!format) {
          throw new ProviderError(`${profile.name} returned no AAC audio for this track.`, 'unavailable');
        }
        const urlString = typeof format.url === 'string' ? format.url : '';
        if (!urlString) {
          if (format.signatureCipher) {
            throw new ProviderError('YouTube requires a browser session for this track.', 'youtubeExtractionUnavailable');
          }
          throw new ProviderError(`${profile.name} returned a protected stream URL.`, 'unavailable');
        }
        let streamURL;
        try {
          streamURL = new URL(urlString);
        } catch {
          throw new ProviderError(`${profile.name} returned a protected stream URL.`, 'unavailable');
        }
        const contentLength = intValue(format.contentLength);
        await assertReachable(streamURL.toString(), contentLength);
        return {
          url: streamURL.toString(),
          source: 'youtube',
          providerTrackID: `yt:${id}`,
          codec: 'aac',
          mimeType: 'audio/mp4',
          isHLS: false,
          expiresAt: expiryFrom(streamURL.toString()),
          contentLength,
        };
      } catch (error) {
        lastError = error instanceof ProviderError ? error : new ProviderError('YouTube is unavailable.', 'unavailable');
      }
    }
    throw lastError || new ProviderError('YouTube is unavailable.', 'unavailable');
  }

  return { streamForTrack, resetVisitor, visitorData };
}

module.exports = {
  PROFILES,
  ProviderError,
  validatePlayability,
  bestAudioFormat,
  expiryFrom,
  createSession,
  createYouTubeProvider: createSession,
};
