// Small inline icon set (stroke icons unless noted). Keeps the app offline and
// consistent with the SF Symbols look of the iOS app.

const FILLED = new Set(['play', 'pause', 'prev', 'next', 'prev-end', 'next-end', 'heart-fill', 'dot', 'shuffle-fill', 'star-fill']);

const PATHS = {
  sparkles: '<path d="M12 3l1.7 4.6L18 9.3l-4.3 1.7L12 15.6l-1.7-4.6L6 9.3l4.3-1.7L12 3z"/><path d="M19 14l.9 2.4L22 17.3l-2.1.9L19 20.6l-.9-2.4L16 17.3l2.1-.9L19 14z"/><path d="M5 14.5l.7 1.8L7.5 17l-1.8.7L5 19.5l-.7-1.8L2.5 17l1.8-.7L5 14.5z"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="M20 20l-3.6-3.6"/>',
  library: '<path d="M4 5.5h10.5v13H4z"/><path d="M14.5 8l3.6-1 2.4 12-3.6.8"/><path d="M7 9h4.5M7 12h4.5"/>',
  playlist: '<path d="M4 6h11M4 10.5h11M4 15h7"/><path d="M18 11v7.2a2 2 0 1 1-1.5-1.94"/><circle cx="16.5" cy="18" r="1.6"/>',
  mic: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21M8.5 21h7"/>',
  queue: '<path d="M4 6.5h16M4 12h10M4 17.5h10"/><path d="M17.5 14.5l3.5 2-3.5 2v-4z"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .34 1.87l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.7 1.7 0 0 0-1.87-.34 1.7 1.7 0 0 0-1.03 1.56V21a2 2 0 1 1-4 0v-.09a1.7 1.7 0 0 0-1.11-1.56 1.7 1.7 0 0 0-1.87.34l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06A1.7 1.7 0 0 0 4.6 15a1.7 1.7 0 0 0-1.56-1.03H3a2 2 0 1 1 0-4h.09A1.7 1.7 0 0 0 4.6 8.9a1.7 1.7 0 0 0-.34-1.87l-.06-.06A2 2 0 1 1 7.03 4.14l.06.06a1.7 1.7 0 0 0 1.87.34h.08A1.7 1.7 0 0 0 10 3.02V3a2 2 0 1 1 4 0v.09a1.7 1.7 0 0 0 1.03 1.56 1.7 1.7 0 0 0 1.87-.34l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.7 1.7 0 0 0-.34 1.87v.08c.23.63.82 1.05 1.5 1.05H21a2 2 0 1 1 0 4h-.09a1.7 1.7 0 0 0-1.51 1.03z"/>',
  'chevron-left': '<path d="M14.5 5.5L8 12l6.5 6.5"/>',
  'chevron-right': '<path d="M9.5 5.5L16 12l-6.5 6.5"/>',
  'chevron-down': '<path d="M5.5 9.5L12 16l6.5-6.5"/>',
  'chevron-up': '<path d="M5.5 14.5L12 8l6.5 6.5"/>',
  play: '<path d="M7 4.8v14.4c0 .8.9 1.3 1.6.8l10.6-7.2c.6-.4.6-1.3 0-1.7L8.6 4c-.7-.5-1.6 0-1.6.8z"/>',
  pause: '<rect x="6.5" y="4.5" width="4" height="15" rx="1.2"/><rect x="13.5" y="4.5" width="4" height="15" rx="1.2"/>',
  prev: '<path d="M6 5h2.2v14H6z"/><path d="M19 5.6v12.8c0 .8-.9 1.3-1.6.8L8.8 13c-.6-.4-.6-1.3 0-1.7l8.6-6.3c.7-.5 1.6 0 1.6.6z"/>',
  next: '<path d="M15.8 5H18v14h-2.2z"/><path d="M5 5.6v12.8c0 .8.9 1.3 1.6.8l8.6-5.9c.6-.4.6-1.3 0-1.7L6.6 5c-.7-.5-1.6 0-1.6.6z"/>',
  shuffle: '<path d="M3.5 7h3.2c1.4 0 2.7.7 3.5 1.9l3.6 6.2c.8 1.2 2.1 1.9 3.5 1.9h3.2"/><path d="M17.5 4.5L20.5 7l-3 2.5M17.5 14.5l3 2.5-3 2.5"/><path d="M3.5 17h3.2c1 0 1.9-.4 2.6-1M14.2 8.6c.7-.9 1.7-1.6 2.9-1.6h3.4"/>',
  repeat: '<path d="M4 11.5V10a3.5 3.5 0 0 1 3.5-3.5h12"/><path d="M17 3.5l3 3-3 3"/><path d="M20 12.5V14a3.5 3.5 0 0 1-3.5 3.5h-12"/><path d="M7 20.5l-3-3 3-3"/>',
  repeat1: '<path d="M4 11.5V10a3.5 3.5 0 0 1 3.5-3.5h12"/><path d="M17 3.5l3 3-3 3"/><path d="M20 12.5V14a3.5 3.5 0 0 1-3.5 3.5h-12"/><path d="M7 20.5l-3-3 3-3"/><path d="M11.5 10.5l1.5-1v5"/>',
  heart: '<path d="M12 20s-7.5-4.6-7.5-10.2A4.3 4.3 0 0 1 12 7.3a4.3 4.3 0 0 1 7.5 2.5C19.5 15.4 12 20 12 20z"/>',
  'heart-fill': '<path d="M12 20.3s-7.9-4.8-7.9-10.7A4.6 4.6 0 0 1 12 6.5a4.6 4.6 0 0 1 7.9 3.1c0 5.9-7.9 10.7-7.9 10.7z"/>',
  quote: '<path d="M5 6.5h5v5H7.5c0 1.7 1 2.8 2.5 3.2v1.8C6.5 16 5 13.9 5 10.8V6.5zM14 6.5h5v5h-2.5c0 1.7 1 2.8 2.5 3.2v1.8c-3.5-.5-5-2.6-5-5.7V6.5z"/>',
  globe: '<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5c2.4 2.3 3.6 5.1 3.6 8.5s-1.2 6.2-3.6 8.5c-2.4-2.3-3.6-5.1-3.6-8.5s1.2-6.2 3.6-8.5z"/>',
  timer: '<circle cx="12" cy="13.5" r="7.5"/><path d="M12 9.5v4l2.5 1.5M9.5 3h5M12 3v3M18.5 6.5l1.5 1.5"/>',
  follow: '<path d="M12 3.5l6 2v5.2c0 4-2.5 7.4-6 9.3-3.5-1.9-6-5.3-6-9.3V5.5l6-2z"/><circle cx="12" cy="11" r="2.2" fill="currentColor" stroke="none"/>',
  'follow-off': '<path d="M12 3.5l6 2v5.2c0 4-2.5 7.4-6 9.3-3.5-1.9-6-5.3-6-9.3V5.5l6-2z"/><path d="M5 19L19 5"/>',
  'location-on': '<path d="M12 21s6-5.3 6-10a6 6 0 1 0-12 0c0 4.7 6 10 6 10z"/><circle cx="12" cy="11" r="2.2"/>',
  'location-off': '<path d="M12 21s6-5.3 6-10a6 6 0 0 0-9.6-4.8M6.5 8.5A6 6 0 0 0 6 11c0 4.7 6 10 6 10"/><path d="M4 4l16 16"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  more: '<circle cx="5" cy="12" r="1.6" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.6" fill="currentColor" stroke="none"/><circle cx="19" cy="12" r="1.6" fill="currentColor" stroke="none"/>',
  x: '<path d="M6 6l12 12M18 6L6 18"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  'check-circle': '<circle cx="12" cy="12" r="8.5"/><path d="M8 12.3l2.7 2.7L16 9.5"/>',
  trash: '<path d="M4.5 7h15M9.5 7V4.5h5V7M6.5 7l.8 12.2c.1.7.7 1.3 1.4 1.3h6.6c.7 0 1.3-.6 1.4-1.3L17.5 7M10 11v5.5M14 11v5.5"/>',
  download: '<path d="M12 3.5v11M7.5 10.5L12 15l4.5-4.5M5 19.5h14"/>',
  'wifi-off': '<path d="M3 8.5c2.4-2 5.5-3.2 9-3.2 1.2 0 2.4.2 3.5.5M6.5 12c1.2-1 2.7-1.6 4.3-1.8M10 15.5c.9-.6 2-.7 3-.2"/><circle cx="12" cy="19" r="1" fill="currentColor" stroke="none"/><path d="M3.5 3.5l17 17"/>',
  music: '<path d="M9 18V6.5l10-2v11"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="16.5" cy="15.5" r="2.5"/>',
  disc: '<circle cx="12" cy="12" r="8.5"/><circle cx="12" cy="12" r="2.2"/>',
  lock: '<rect x="5.5" y="10.5" width="13" height="9.5" rx="2"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5"/>',
  waveform: '<path d="M4 10v4M8 7.5v9M12 4.5v15M16 8v8M20 10.5v3"/>',
  'arrow-up': '<path d="M12 19V5M6.5 10.5L12 5l5.5 5.5"/>',
  'arrow-down': '<path d="M12 5v14M6.5 13.5L12 19l5.5-5.5"/>',
  refresh: '<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3M19.5 4.5v4.2h-4.2"/>',
  moon: '<path d="M19.5 14.5A8 8 0 0 1 9.5 4.5a8 8 0 1 0 10 10z"/>',
  key: '<circle cx="8" cy="15.5" r="4"/><path d="M11 12.5L19.5 4M16 7.5l2.5 2.5M13.5 10l2 2"/>',
  external: '<path d="M13 5h6v6M19 5l-8.5 8.5M10 6.5H6.5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h9a2 2 0 0 0 2-2V14"/>',
  volume: '<path d="M4 9.5h3l4.5-3.5v12L7 14.5H4v-5zM15 9.2a4 4 0 0 1 0 5.6M17.8 6.6a7.6 7.6 0 0 1 0 10.8"/>',
  playall: '<path d="M5 4.8v14.4c0 .8.9 1.3 1.6.8l10.6-7.2c.6-.4.6-1.3 0-1.7L6.6 4c-.7-.5-1.6 0-1.6.8z"/>',
  sort: '<path d="M8 4v16M4.5 7.5L8 4l3.5 3.5M16 20V4M12.5 16.5L16 20l3.5-3.5"/>',
  'text-quote': '<path d="M5 6h14M5 10.5h14M5 15h9M5 19h6"/>',
  headphones: '<path d="M4.5 14v-2a7.5 7.5 0 0 1 15 0v2"/><rect x="3.5" y="13.5" width="4" height="6" rx="1.6"/><rect x="16.5" y="13.5" width="4" height="6" rx="1.6"/>',
  info: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5.5"/><circle cx="12" cy="7.8" r="1" fill="currentColor" stroke="none"/>',
  logo: '<path d="M5 17.5c2.2-3.4 4.5-5.1 6.8-5.1 2 0 3.3 1.5 5.2 1.5 1 0 1.8-.4 2.5-1.2" /><path d="M5 13c2.2-3.4 4.5-5.1 6.8-5.1 2 0 3.3 1.5 5.2 1.5 1 0 1.8-.4 2.5-1.2"/><circle cx="17" cy="17.5" r="1.4" fill="currentColor" stroke="none"/>',
  dot: '<circle cx="12" cy="12" r="4" fill="currentColor" stroke="none"/>',
};

export function icon(name, size = 18, className = '') {
  const key = PATHS[name] ? name : 'music';
  const filled = FILLED.has(key);
  const body = PATHS[key];
  const fill = filled ? 'currentColor' : 'none';
  const stroke = filled ? 'none' : 'currentColor';
  return `<svg class="icon ${className}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="${fill}" stroke="${stroke}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">${body}</svg>`;
}
