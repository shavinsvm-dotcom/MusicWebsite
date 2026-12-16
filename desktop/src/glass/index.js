// Lilt desktop glass module.
// Mounts the SVG filter set from ./filters.svg into the document once. Swap
// this folder (or point mountGlass at the glass-lab files) to change the kit.

const FALLBACK_SVG = `
<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0" aria-hidden="true" focusable="false">
  <defs>
    <filter id="lilt-glass-lens" x="-12%" y="-12%" width="124%" height="124%" color-interpolation-filters="sRGB">
      <feTurbulence type="fractalNoise" baseFrequency="0.010 0.018" numOctaves="2" seed="7" result="noise" />
      <feDisplacementMap in="SourceGraphic" in2="noise" scale="12" xChannelSelector="R" yChannelSelector="G" result="bent" />
      <feGaussianBlur in="bent" stdDeviation="0.35" />
    </filter>
    <filter id="lilt-glass-refract" x="-12%" y="-16%" width="124%" height="132%" color-interpolation-filters="sRGB">
      <feTurbulence type="fractalNoise" baseFrequency="0.006 0.014" numOctaves="2" seed="3" result="noise" />
      <feDisplacementMap in="SourceGraphic" in2="noise" scale="20" xChannelSelector="R" yChannelSelector="G" result="bent" />
      <feGaussianBlur in="bent" stdDeviation="0.4" />
    </filter>
    <filter id="lilt-glass-frost" x="-10%" y="-10%" width="120%" height="120%" color-interpolation-filters="sRGB">
      <feGaussianBlur in="SourceGraphic" stdDeviation="0.6" />
    </filter>
    <filter id="lilt-glass-edge" x="-20%" y="-20%" width="140%" height="140%" color-interpolation-filters="sRGB">
      <feGaussianBlur in="SourceAlpha" stdDeviation="1.2" result="blur" />
      <feSpecularLighting in="blur" surfaceScale="2" specularConstant="0.75" specularExponent="22" lighting-color="#ffffff" result="spec">
        <feDistantLight azimuth="225" elevation="58" />
      </feSpecularLighting>
      <feComposite in="spec" in2="SourceAlpha" operator="in" result="rim" />
      <feComposite in="SourceGraphic" in2="rim" operator="arithmetic" k1="0" k2="1" k3="1" k4="0" />
    </filter>
  </defs>
</svg>`;

export const GLASS_FILTER_IDS = [
  'lilt-glass-lens',
  'lilt-glass-refract',
  'lilt-glass-frost',
  'lilt-glass-edge',
];

/** Load the SVG filter source. Kept separate so the filter file can be swapped. */
export async function loadGlassFilters() {
  try {
    const url = new URL('./filters.svg', import.meta.url);
    const response = await fetch(url);
    if (response.ok) {
      const text = await response.text();
      if (text.includes('<filter')) return text;
    }
  } catch {
    // Fall through to the bundled copy below.
  }
  return FALLBACK_SVG;
}

/** Inject the filter defs once so every CSS `url(#lilt-glass-*)` resolves. */
export async function mountGlass(doc = document) {
  if (doc.getElementById('lilt-glass-defs')) return;
  const svg = await loadGlassFilters();
  const host = doc.createElement('div');
  host.id = 'lilt-glass-defs';
  host.setAttribute('aria-hidden', 'true');
  host.style.cssText = 'position:absolute;width:0;height:0;overflow:hidden;pointer-events:none;';
  host.innerHTML = svg;
  doc.body.prepend(host);
}
