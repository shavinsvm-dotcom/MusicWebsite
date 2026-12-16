'use strict';

// Tiny loopback HTTP proxy for SoundCloud HLS. The m3u8 playlist is fetched
// and rewritten so every segment and init map points back at this server,
// which forwards Range requests and adds CORS headers. Chromium refuses the
// SoundCloud segment responses directly (they lack Access-Control-Allow-Origin).

const http = require('node:http');
const { SAFARI_UA } = require('./soundcloudProvider.cjs');

const ALLOWED_SUFFIXES = ['soundcloud.com', 'soundcloud.cloud', 'sndcdn.com'];

function isAllowedTarget(value) {
  let url;
  try {
    url = value instanceof URL ? value : new URL(String(value));
  } catch {
    return false;
  }
  if (url.protocol !== 'https:') return false;
  const host = url.hostname.toLowerCase();
  return ALLOWED_SUFFIXES.some((suffix) => host === suffix || host.endsWith(`.${suffix}`));
}

function rewritePlaylist(text, playlistURL, baseURL) {
  const segmentURL = (raw) => {
    let absolute;
    try {
      absolute = new URL(raw, playlistURL).toString();
    } catch {
      return raw;
    }
    return `${baseURL}/sc/seg?u=${encodeURIComponent(absolute)}`;
  };
  return String(text)
    .split(/\r?\n/)
    .map((line) => {
      const trimmed = line.trim();
      if (!trimmed) return line;
      if (trimmed.startsWith('#')) {
        return trimmed.replace(/URI="([^"]+)"/g, (_match, uri) => `URI="${segmentURL(uri)}"`);
      }
      return segmentURL(trimmed);
    })
    .join('\n');
}

function corsHeaders(extra = {}) {
  return {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
    'Access-Control-Allow-Headers': 'Range, Content-Type, Accept, Origin',
    'Access-Control-Expose-Headers': 'Content-Length, Content-Range, Accept-Ranges, Content-Type',
    'Cache-Control': 'no-store',
    ...extra,
  };
}

function createHlsProxy({ fetchImpl = globalThis.fetch, timeoutMs = 20000 } = {}) {
  let server = null;
  let baseURL = null;

  async function fetchWithTimeout(url, options = {}, ms = timeoutMs) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), ms);
    try {
      return await fetchImpl(url, { ...options, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  async function handlePlaylist(req, res, target) {
    let upstream;
    try {
      upstream = await fetchWithTimeout(target.toString(), {
        headers: { 'User-Agent': SAFARI_UA, Accept: '*/*' },
      });
    } catch (error) {
      const message = error?.name === 'AbortError' ? 'The playlist request timed out.' : 'SoundCloud could not be reached.';
      res.writeHead(502, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end(message);
      return;
    }
    if (!upstream.ok) {
      res.writeHead(upstream.status === 404 ? 404 : 502, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end(`SoundCloud returned HTTP ${upstream.status}.`);
      return;
    }
    const body = await upstream.text();
    const rewritten = rewritePlaylist(body, target.toString(), baseURL);
    res.writeHead(200, corsHeaders({
      'Content-Type': 'application/vnd.apple.mpegurl',
      'Content-Length': Buffer.byteLength(rewritten, 'utf8'),
    }));
    res.end(rewritten);
  }

  async function handleSegment(req, res, target) {
    const headers = { 'User-Agent': SAFARI_UA, Accept: '*/*' };
    if (typeof req.headers.range === 'string') headers.Range = req.headers.range;
    let upstream;
    try {
      upstream = await fetchWithTimeout(target.toString(), { headers });
    } catch (error) {
      const message = error?.name === 'AbortError' ? 'The audio request timed out.' : 'SoundCloud could not be reached.';
      res.writeHead(502, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end(message);
      return;
    }
    if (!upstream.ok) {
      res.writeHead(upstream.status, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end(`SoundCloud returned HTTP ${upstream.status}.`);
      return;
    }
    const buffer = Buffer.from(await upstream.arrayBuffer());
    const outHeaders = corsHeaders({
      'Content-Type': upstream.headers.get('content-type') || 'audio/mp4',
      'Content-Length': String(buffer.length),
      'Accept-Ranges': 'bytes',
    });
    const contentRange = upstream.headers.get('content-range');
    if (contentRange) outHeaders['Content-Range'] = contentRange;
    res.writeHead(upstream.status === 206 ? 206 : 200, outHeaders);
    res.end(buffer);
  }

  async function handleRequest(req, res) {
    if (req.method === 'OPTIONS') {
      res.writeHead(204, corsHeaders());
      res.end();
      return;
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      res.writeHead(405, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end('Method not allowed.');
      return;
    }
    if (!baseURL) {
      res.writeHead(503, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end('The stream proxy is not ready.');
      return;
    }
    let requestURL;
    try {
      requestURL = new URL(req.url || '/', baseURL);
    } catch {
      res.writeHead(400, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end('Bad request.');
      return;
    }
    const targetRaw = requestURL.searchParams.get('u');
    let target = null;
    try {
      target = targetRaw ? new URL(targetRaw) : null;
    } catch {
      target = null;
    }
    if (!target || !isAllowedTarget(target)) {
      res.writeHead(400, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
      res.end('That stream address is not allowed.');
      return;
    }
    if (requestURL.pathname === '/sc/playlist') {
      await handlePlaylist(req, res, target);
      return;
    }
    if (requestURL.pathname === '/sc/seg') {
      await handleSegment(req, res, target);
      return;
    }
    res.writeHead(404, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
    res.end('Not found.');
  }

  function start() {
    if (baseURL) return Promise.resolve(baseURL);
    return new Promise((resolve, reject) => {
      server = http.createServer((req, res) => {
        handleRequest(req, res).catch(() => {
          if (!res.headersSent) {
            res.writeHead(500, corsHeaders({ 'Content-Type': 'text/plain; charset=utf-8' }));
          }
          try {
            res.end('The stream proxy failed.');
          } catch {
            // Ignore.
          }
        });
      });
      server.once('error', (error) => {
        server = null;
        baseURL = null;
        reject(error);
      });
      server.listen(0, '127.0.0.1', () => {
        const address = server.address();
        if (!address || typeof address === 'string') {
          server = null;
          reject(new Error('The stream proxy did not get a port.'));
          return;
        }
        baseURL = `http://127.0.0.1:${address.port}`;
        resolve(baseURL);
      });
    });
  }

  function close() {
    if (!server) return Promise.resolve();
    const current = server;
    server = null;
    baseURL = null;
    return new Promise((resolve) => {
      current.close(() => resolve());
      if (typeof current.closeAllConnections === 'function') {
        try {
          current.closeAllConnections();
        } catch {
          // Ignore.
        }
      }
    });
  }

  return {
    start,
    close,
    get baseURL() {
      return baseURL;
    },
    playlistURL(playlistURL) {
      if (!baseURL) return playlistURL;
      return `${baseURL}/sc/playlist?u=${encodeURIComponent(playlistURL)}`;
    },
  };
}

module.exports = {
  createHlsProxy,
  rewritePlaylist,
  isAllowedTarget,
  corsHeaders,
};
