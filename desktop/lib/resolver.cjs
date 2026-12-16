'use strict';

// Stream resolver ported from ios/MOTIF/ProviderResolver.swift. Resolves the
// track's own provider first; if that provider is blocked, refuses the track
// or fails, it asks the recording matcher for a confident match in the merged
// catalog and plays that from the other source (one hop only).

const { findCatalogMatch, artistNames } = require('./trackMatching.cjs');
const { ProviderError } = require('./youtubeProvider.cjs');

function trackKey(track) {
  return String(track?.providerTrackID || track?.trackId || track?.id || '').trim();
}

function sourceOf(track) {
  const source = String(track?.source || '').toLowerCase();
  if (source === 'soundcloud' || source === 'youtube') return source;
  const key = trackKey(track);
  if (key.startsWith('sc:')) return 'soundcloud';
  if (key.startsWith('yt:')) return 'youtube';
  return '';
}

function withProxy(stream, hlsProxy) {
  if (!stream || !stream.isHLS || !hlsProxy) return stream;
  const playlistURL = stream.hlsPlaylistUrl || stream.url;
  if (!playlistURL || typeof hlsProxy.playlistURL !== 'function') return stream;
  return { ...stream, url: hlsProxy.playlistURL(playlistURL), hlsPlaylistUrl: playlistURL };
}

function readableReason(error) {
  const message = String(error?.message || error || '').replace(/^Error invoking remote method '[^']+':\s*(Error:\s*)?/, '').trim();
  return message || 'The source did not return a stream.';
}

function createResolver({ catalog, youtube, soundcloud, hlsProxy = null } = {}) {
  async function resolveDirect(track) {
    const source = sourceOf(track);
    if (source === 'soundcloud') {
      return withProxy(await soundcloud.streamForTrack(track), hlsProxy);
    }
    if (source === 'youtube') {
      return withProxy(await youtube.streamForTrack(track), hlsProxy);
    }
    throw new ProviderError('This track has no playable source.', 'unsupported');
  }

  async function resolveStream(track) {
    if (!track || !String(track.title || '').trim()) {
      throw new ProviderError('No track was selected.', 'notFound');
    }
    const ownSource = sourceOf(track);
    try {
      return await resolveDirect(track);
    } catch (ownError) {
      const ownReason = readableReason(ownError);
      const ownLabel = ownSource === 'soundcloud' ? 'SoundCloud' : ownSource === 'youtube' ? 'YouTube Music' : 'The source';
      const otherLabel = ownSource === 'soundcloud' ? 'YouTube Music' : 'SoundCloud';

      const otherSource = ownSource === 'soundcloud' ? 'youtube' : ownSource === 'youtube' ? 'soundcloud' : null;
      let match = null;
      try {
        match = await findCatalogMatch({
          title: track.title,
          artist: track.artist,
          duration: track.duration,
          search: async (query) => {
            if (otherSource && typeof catalog.searchSource === 'function') {
              return catalog.searchSource(otherSource, query);
            }
            const results = await catalog.search(query);
            const tracks = Array.isArray(results?.tracks) ? results.tracks : [];
            return otherSource ? tracks.filter((item) => sourceOf(item) === otherSource) : tracks;
          },
        });
      } catch {
        match = null;
      }
      if (match && ownSource && sourceOf(match) === ownSource) match = null;

      if (!match || trackKey(match) === trackKey(track)) {
        const error = new ProviderError(
          `Couldn’t play “${track.title}”. ${ownLabel} could not play it: ${ownReason} No matching recording was found on ${otherLabel}.`,
          ownError?.code || 'unavailable',
        );
        error.attempts = [{ source: ownSource || 'unknown', message: ownReason }];
        throw error;
      }

      try {
        const fallback = await resolveDirect(match);
        const matchedArtists = artistNames(match.artist);
        return {
          ...fallback,
          matchedTrack: match,
          requestedTrackId: track.trackId || trackKey(track),
          fallback: {
            from: ownSource || 'unknown',
            to: sourceOf(match) || fallback.source,
            reason: ownReason,
            originalArtist: matchedArtists.length > 0 ? match.artist : match.artist,
          },
        };
      } catch (fallbackError) {
        const fallbackReason = readableReason(fallbackError);
        const error = new ProviderError(
          `Couldn’t play “${track.title}”. ${ownLabel} could not play it: ${ownReason} ${otherLabel} could not play the matched track either: ${fallbackReason}`,
          ownError?.code || fallbackError?.code || 'unavailable',
        );
        error.attempts = [
          { source: ownSource || 'unknown', message: ownReason },
          { source: sourceOf(match) || 'other', message: fallbackReason },
        ];
        throw error;
      }
    }
  }

  return { resolveStream };
}

module.exports = {
  createResolver,
  sourceOf,
  trackKey,
  readableReason,
};
