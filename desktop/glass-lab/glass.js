/*!
 * glass.js — Lilt glass-lab kit v1.0.0
 *
 * Apple-style liquid glass for Chromium (Electron): SVG backdrop filters with
 * a generated displacement map, bevel bump map and feSpecularLighting pass.
 * No dependencies. Pairs with glass.css and filters.svg.
 *
 * Public API (window.Glass, also usable via require() in Node for sync-filters.mjs):
 *   Glass.init(root?)                 mount every [data-glass] and .glass element
 *   Glass.mount(el, presetOrOptions?) mount one element, returns a controller
 *   Glass.refresh(el?)                re-measure and rebuild maps (all elements if omitted)
 *   Glass.destroy(el)                 remove filter, observer and inline styles
 *   Glass.generateMap(opts)           canvas with the R=X / G=Y displacement map
 *   Glass.generateBumpMap(opts)       canvas with the alpha bevel height map for feSpecularLighting
 *   Glass.generateMaps(opts)          { map, bump } PNG data URLs plus metrics
 *   Glass.filtersSvg()                full filters.svg document as a string
 *   Glass.stats()                     counters for the lab / performance checks
 *   Glass.supported                   true when SVG url() filters run in backdrop-filter
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.Glass = factory();
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  var SVG_NS = 'http://www.w3.org/2000/svg';
  var DEFS_ID = 'glass-lab-defs';
  var VERSION = '1.0.0';

  // Map bitmaps are capped so a large panel never allocates a huge PNG.
  var MAX_MAP_PIXELS = 700000;
  var CACHE_LIMIT = 80;

  // 1x1 neutral-grey PNG (R=G=B=128, A=255): zero displacement until a real map arrives.
  var NEUTRAL_MAP = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNoaGj4DwAFhAKAjM1mJgAAAABJRU5ErkJggg==';
  // 1x1 transparent PNG: zero-height bump map, so no specular highlight until a real map arrives.
  var EMPTY_BUMP = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNoaGhgAAAEhQGBROiCrwAAAABJRU5ErkJggg==';

  // Shared light directions for the feSpecularLighting pass.
  // 0deg = +X (right), 90deg = +Y (down). 225deg = light from the top-left.
  // Elevations are low (grazing light): a flat surface reflects almost nothing,
  // so the highlight appears only on the tilted bevel that faces the light.
  // A steep light adds a uniform white haze over the whole pane (the milky look).
  var LIGHT = { keyAzimuth: 225, keyElevation: 22, bounceAzimuth: 45, bounceElevation: 8 };

  /*
   * Presets. Geometry values are in CSS pixels of the element:
   *   scale      max displacement at the rim = scale * 127/255 (about scale / 2)
   *   bezel      depth of the refracting rim band from the edge inward
   *   curvature  falloff exponent: higher = bend is tighter to the edge
   *   chroma     0 = single displacement pass; >0 = three-pass RGB fringe
   *   blur / saturate / brightness  run INSIDE the SVG filter (feGaussianBlur, feColorMatrix).
   *              Chromium drops the url(#filter) when blur()/saturate() sit next to it in
   *              backdrop-filter, so the CSS only ever says url("#id").
   *   spec       feSpecularLighting constants: surfaceScale = bevel height in px,
   *              constant = highlight strength, exponent = highlight tightness
   */
  var PRESETS = {
    clear: {
      id: 'lg-clear',
      label: 'Clear glass panel',
      scale: 40, bezel: 28, curvature: 1.95, chroma: 0,
      blur: 0.3, saturate: 1.55, brightness: 1.06,
      spec: { surfaceScale: 9, constant: 1.5, exponent: 40 }
    },
    frosted: {
      id: 'lg-frosted',
      label: 'Frosted glass',
      scale: 24, bezel: 24, curvature: 1.95, chroma: 0,
      blur: 14, saturate: 1.65, brightness: 1.07,
      spec: { surfaceScale: 7, constant: 1.3, exponent: 34 }
    },
    lens: {
      id: 'lg-lens',
      label: 'Interactive lens (button / toggle)',
      scale: 44, bezel: 26, curvature: 2.15, chroma: 0,
      blur: 0.2, saturate: 1.55, brightness: 1.07,
      spec: { surfaceScale: 10, constant: 1.7, exponent: 42 }
    },
    pill: {
      id: 'lg-pill',
      label: 'Pill / capsule',
      scale: 42, bezel: 28, curvature: 2.05, chroma: 0,
      blur: 0.25, saturate: 1.55, brightness: 1.06,
      spec: { surfaceScale: 9.5, constant: 1.6, exponent: 40 }
    },
    circle: {
      id: 'lg-circle',
      label: 'Circular button',
      scale: 42, bezel: 28, curvature: 2.2, chroma: 0,
      blur: 0.2, saturate: 1.55, brightness: 1.06,
      spec: { surfaceScale: 10, constant: 1.6, exponent: 42 }
    },
    chroma: {
      id: 'lg-chroma',
      label: 'Chromatic edge highlight',
      scale: 42, bezel: 28, curvature: 2.15, chroma: 0.16,
      blur: 0.25, saturate: 1.6, brightness: 1.06,
      spec: { surfaceScale: 10.5, constant: 1.8, exponent: 46 }
    }
  };

  var PRESET_NAMES = Object.keys(PRESETS);
  var PRESET_ALIASES = {
    clear: 'clear', panel: 'clear',
    frosted: 'frosted', frost: 'frosted',
    lens: 'lens', button: 'lens', toggle: 'lens',
    pill: 'pill', capsule: 'pill',
    circle: 'circle', round: 'circle',
    chroma: 'chroma', chromatic: 'chroma'
  };
  var CLASS_PRESETS = ['clear', 'frosted', 'lens', 'pill', 'circle', 'chroma'];

  var mounted = [];
  var uid = 0;
  var cache = new Map();
  var cacheKeys = [];
  var counters = { rebuilds: 0, relayouts: 0, lastMapMs: 0, lastRelayoutMs: 0, mapGenerations: 0 };

  function clamp(v, lo, hi) { return v < lo ? lo : v > hi ? hi : v; }
  function fmt(n) { return String(Math.round(n * 1000) / 1000); }
  function now() {
    return (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
  }
  function setAttr(node, name, value) {
    value = String(value);
    if (node && node.getAttribute(name) !== value) node.setAttribute(name, value);
  }

  /* ------------------------------------------------------------------------ *
   * 1. Displacement map and bevel bump map (2D canvas, any size / radius)
   * ------------------------------------------------------------------------ */

  /*
   * Signed-distance field of a rounded rectangle, sampled per map pixel.
   * Inside the bezel band (distance to the edge < bezel) the map stores the
   * outward edge normal scaled by (1 - t)^curvature, encoded around mid-grey:
   *   R = 128 + nx * mag * 127   (feDisplacementMap X channel)
   *   G = 128 + ny * mag * 127   (feDisplacementMap Y channel)
   *   B = 128, A = 255
   * feDisplacementMap then samples at x + scale*(R/255 - 0.5): positive nx at
   * the right rim reads further right, i.e. from outside the element, which
   * pulls the surroundings into the rim like a real lens. The flat centre is
   * neutral grey (no movement).
   *
   * The bump map has the same shape: A = sqrt(1 - (1 - t)^2) * 255 inside the
   * bezel and 255 in the flat centre, 0 outside. feSpecularLighting reads the
   * alpha channel as height.
   */
  function renderMaps(w, h, radius, bezel, curvature, scale) {
    if (typeof document === 'undefined') return null;
    w = Math.max(1, Math.round(w));
    h = Math.max(1, Math.round(h));
    var W = Math.max(1, Math.round(w * scale));
    var H = Math.max(1, Math.round(h * scale));
    var mapCanvas = document.createElement('canvas');
    var bumpCanvas = document.createElement('canvas');
    mapCanvas.width = W; mapCanvas.height = H;
    bumpCanvas.width = W; bumpCanvas.height = H;
    var mctx = mapCanvas.getContext('2d');
    var bctx = bumpCanvas.getContext('2d');
    if (!mctx || !bctx) return null;
    var mImg = mctx.createImageData(W, H);
    var bImg = bctx.createImageData(W, H);
    var m = mImg.data, b = bImg.data;

    var hw = W / 2, hh = H / 2;
    var R = clamp(radius * scale, 0, Math.min(hw, hh));
    var B = clamp(bezel * scale, 1, Math.min(hw, hh));
    var ix = hw - R, iy = hh - R;
    var x, y, i;

    for (y = 0; y < H; y++) {
      var py = y + 0.5 - hh;
      var qy = (py < 0 ? -py : py) - iy;
      var sy = py < 0 ? -1 : 1;
      for (x = 0; x < W; x++) {
        var px = x + 0.5 - hw;
        var qx = (px < 0 ? -px : px) - ix;
        var sx = px < 0 ? -1 : 1;
        i = (y * W + x) * 4;

        var nx, ny, sd;
        if (qx > 0 && qy > 0) {            // rounded corner: radial normal
          var gl = Math.sqrt(qx * qx + qy * qy);
          nx = sx * qx / gl; ny = sy * qy / gl;
          sd = gl - R;
        } else if (qx > qy) {              // nearest edge is vertical
          nx = sx; ny = 0; sd = qx - R;
        } else {                           // nearest edge is horizontal
          nx = 0; ny = sy; sd = qy - R;
        }

        if (sd > 0) {                      // outside the glass shape
          m[i] = 128; m[i + 1] = 128; m[i + 2] = 128; m[i + 3] = 255;
          b[i] = 128; b[i + 1] = 128; b[i + 2] = 128; b[i + 3] = 0;
          continue;
        }
        var t = -sd / B;
        if (t >= 1) {                      // flat centre: neutral map, full bevel height
          m[i] = 128; m[i + 1] = 128; m[i + 2] = 128; m[i + 3] = 255;
          b[i] = 128; b[i + 1] = 128; b[i + 2] = 128; b[i + 3] = 255;
          continue;
        }
        // t: 0 at the rim, 1 where the flat centre starts
        var mag = Math.pow(1 - t, curvature);
        m[i] = 128 + nx * mag * 127;
        m[i + 1] = 128 + ny * mag * 127;
        m[i + 2] = 128;
        m[i + 3] = 255;

        var u = 1 - t;
        b[i] = 128; b[i + 1] = 128; b[i + 2] = 128;
        b[i + 3] = 255 * Math.sqrt(1 - u * u);
      }
    }
    mctx.putImageData(mImg, 0, 0);
    bctx.putImageData(bImg, 0, 0);
    return {
      mapCanvas: mapCanvas,
      bumpCanvas: bumpCanvas,
      width: w, height: h,
      mapWidth: W, mapHeight: H,
      radius: R / scale, bezel: B / scale, mapScale: scale
    };
  }

  function readOptions(options) {
    options = options || {};
    var w = Math.max(1, Math.round(options.width == null ? 200 : options.width));
    var h = Math.max(1, Math.round(options.height == null ? 100 : options.height));
    var radius = options.radius == null ? Math.min(w, h) * 0.22 : +options.radius;
    var bezel = options.bezel == null ? 24 : +options.bezel;
    var curvature = options.curvature == null ? 2.2 : +options.curvature;
    var scale = options.scale == null ? (options.dpr || 1) : +options.scale;
    return { w: w, h: h, radius: radius, bezel: bezel, curvature: curvature, scale: scale };
  }

  /** Displacement-map canvas (R = X offset, G = Y offset around grey 128). */
  function generateMap(options) {
    var o = readOptions(options);
    var r = renderMaps(o.w, o.h, o.radius, o.bezel, o.curvature, o.scale);
    return r ? r.mapCanvas : null;
  }

  /** Bevel height-map canvas (alpha = height, read by feSpecularLighting). */
  function generateBumpMap(options) {
    var o = readOptions(options);
    var r = renderMaps(o.w, o.h, o.radius, o.bezel, o.curvature, o.scale);
    return r ? r.bumpCanvas : null;
  }

  /** Both maps as PNG data URLs, ready for feImage href. */
  function generateMaps(options) {
    var o = readOptions(options);
    var r = renderMaps(o.w, o.h, o.radius, o.bezel, o.curvature, o.scale);
    if (!r) return null;
    return {
      map: r.mapCanvas.toDataURL('image/png'),
      bump: r.bumpCanvas.toDataURL('image/png'),
      width: r.width, height: r.height, mapWidth: r.mapWidth, mapHeight: r.mapHeight,
      radius: r.radius, bezel: r.bezel, mapScale: r.mapScale
    };
  }

  function mapScaleFor(w, h, dpr) {
    return Math.min(dpr || 1, Math.max(0.5, Math.sqrt(MAX_MAP_PIXELS / (w * h))));
  }

  function cachedMaps(w, h, radius, preset, scale) {
    var key = [w, h, fmt(radius), fmt(preset.bezel), fmt(preset.curvature), fmt(scale)].join('|');
    if (cache.has(key)) {
      var hit = cache.get(key);
      hit.cached = true;
      return hit;
    }
    var t0 = now();
    var r = renderMaps(w, h, radius, preset.bezel, preset.curvature, scale);
    if (!r) return null;
    var out = {
      map: r.mapCanvas.toDataURL('image/png'),
      bump: r.bumpCanvas.toDataURL('image/png'),
      width: r.width, height: r.height, mapWidth: r.mapWidth, mapHeight: r.mapHeight,
      radius: r.radius, bezel: r.bezel, mapScale: r.mapScale,
      ms: now() - t0, cached: false
    };
    counters.mapGenerations++;
    cache.set(key, out);
    cacheKeys.push(key);
    while (cacheKeys.length > CACHE_LIMIT) cache.delete(cacheKeys.shift());
    return out;
  }

  /* ------------------------------------------------------------------------ *
   * 2. Filter markup (single source of truth; filters.svg is generated from it)
   * ------------------------------------------------------------------------ */

  /* Saturation and brightness in one feColorMatrix (replaces feColorMatrix saturate + feComponentTransfer). */
  function gradeMatrix(saturate, brightness) {
    var s = saturate == null ? 1 : saturate;
    var k = brightness == null ? 1 : brightness;
    var r = 0.213, g = 0.715, b = 0.072;
    var m = [
      k * (r + s * (1 - r)), k * (g - s * g), k * (b - s * b), 0, 0,
      k * (r - s * r), k * (g + s * (1 - g)), k * (b - s * b), 0, 0,
      k * (r - s * r), k * (g - s * g), k * (b + s * (1 - b)), 0, 0,
      0, 0, 0, 1, 0
    ];
    return m.map(function (v) { return String(Math.round(v * 10000) / 10000); }).join(' ');
  }

  function primitivesMarkup(t, o) {
    var s = t.scale;
    var c = t.chroma || 0;
    var sp = t.spec || {};
    var L = [];
    var img = function (role, href, result) {
      return '<feImage data-lg="' + role + '" x="' + o.x + '" y="' + o.y + '" width="' + o.width + '" height="' + o.height +
        '" preserveAspectRatio="none" href="' + href + '" result="' + result + '"/>';
    };
    var disp = function (role, scale, result) {
      return '<feDisplacementMap in="SourceGraphic" in2="map" data-lg="' + role + '" scale="' + fmt(scale) +
        '" xChannelSelector="R" yChannelSelector="G" result="' + result + '"/>';
    };

    L.push(img('map', o.mapHref, 'map'));
    if (c > 0) {
      // Three displacement passes at slightly different strengths, one per channel.
      // Red bends most, blue least; the flat centre agrees in all three, so the
      // fringe only appears where the glass actually bends the backdrop.
      L.push(disp('scaleR', s * (1 + c), 'bentR'));
      L.push(disp('scale', s, 'bentG'));
      L.push(disp('scaleB', s * (1 - c), 'bentB'));
      L.push('<feColorMatrix in="bentR" type="matrix" values="1 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0" result="onlyR"/>');
      L.push('<feColorMatrix in="bentG" type="matrix" values="0 0 0 0 0  0 1 0 0 0  0 0 0 0 0  0 0 0 1 0" result="onlyG"/>');
      L.push('<feColorMatrix in="bentB" type="matrix" values="0 0 0 0 0  0 0 0 0 0  0 0 1 0 0  0 0 0 1 0" result="onlyB"/>');
      L.push('<feComposite in="onlyR" in2="onlyG" operator="arithmetic" k1="0" k2="1" k3="1" k4="0" result="rg"/>');
      L.push('<feComposite in="rg" in2="onlyB" operator="arithmetic" k1="0" k2="1" k3="1" k4="0" result="bent"/>');
    } else {
      L.push(disp('scale', s, 'bent'));
    }
    // Softening (frosted look) stays inside the filter: blurring after url() in CSS drops the filter.
    var soft = 'bent';
    if ((t.blur || 0) >= 0.5) {
      L.push('<feGaussianBlur in="bent" stdDeviation="' + fmt(t.blur) + '" result="soft"/>');
      soft = 'soft';
    }
    // Bevel specular: grazing key light top-left + grazing cool bounce bottom-right.
    // Flat glass reflects almost nothing, so only the tilted rim lights up.
    L.push(img('bump', o.bumpHref, 'bump'));
    L.push('<feSpecularLighting in="bump" surfaceScale="' + fmt(sp.surfaceScale) + '" specularConstant="' + fmt(sp.constant) +
      '" specularExponent="' + fmt(sp.exponent) + '" lighting-color="#ffffff" result="spec">' +
      '<feDistantLight azimuth="' + LIGHT.keyAzimuth + '" elevation="' + LIGHT.keyElevation + '"/>' +
      '<feDistantLight azimuth="' + LIGHT.bounceAzimuth + '" elevation="' + LIGHT.bounceElevation + '"/></feSpecularLighting>');
    L.push('<feComposite in="spec" in2="' + soft + '" operator="in" result="specMasked"/>');
    L.push('<feBlend in="' + soft + '" in2="specMasked" mode="screen" result="lit"/>');
    // Colour grade: richer colours and a small lift, like light through clear glass.
    L.push('<feColorMatrix in="lit" type="matrix" values="' + gradeMatrix(t.saturate, t.brightness) + '"/>');
    return L.join('\n');
  }

  function filterAttrs(id) {
    return 'id="' + id + '" x="0" y="0" width="1" height="1" filterUnits="objectBoundingBox" primitiveUnits="userSpaceOnUse" color-interpolation-filters="sRGB"';
  }

  /** Full filters.svg document, built from the same templates the runtime uses. */
  function filtersSvg() {
    var out = '<?xml version="1.0" encoding="UTF-8"?>\n';
    out += '<!--\n  filters.svg - canonical filter definitions for the Lilt glass-lab kit.\n';
    out += '  Generated from glass.js by `node sync-filters.mjs`. Do not edit by hand.\n';
    out += '  glass.js mounts the same six filters per element (ids lg-<preset>-<n>), fills\n';
    out += '  in the element-sized map and bump images, and sets the scale per element.\n';
    out += '  Used alone, the 1x1 placeholders are neutral: no displacement, no specular.\n-->\n';
    out += '<svg xmlns="' + SVG_NS + '" width="0" height="0" aria-hidden="true" style="position:absolute;width:0;height:0;overflow:hidden">\n';
    out += '  <defs>\n';
    PRESET_NAMES.forEach(function (name) {
      var t = PRESETS[name];
      out += '    <filter ' + filterAttrs(t.id) + '>\n';
      out += primitivesMarkup(t, { x: '0', y: '0', width: '100%', height: '100%', mapHref: NEUTRAL_MAP, bumpHref: EMPTY_BUMP }).split('\n').map(function (line) {
        return '      ' + line;
      }).join('\n');
      out += '\n    </filter>\n';
    });
    out += '  </defs>\n</svg>\n';
    return out;
  }

  /* ------------------------------------------------------------------------ *
   * 3. Runtime: support check, defs injection, mounting, resize handling
   * ------------------------------------------------------------------------ */

  function readConfig() {
    var c = { auto: true, forceFallback: false, forceSvgBackdrop: false };
    if (typeof window !== 'undefined' && window.GlassConfig) {
      Object.keys(c).forEach(function (k) {
        if (window.GlassConfig[k] !== undefined) c[k] = window.GlassConfig[k];
      });
    }
    return c;
  }

  /*
   * Chromium is the only engine that runs SVG filters referenced with url()
   * inside backdrop-filter (Chrome, Edge, Opera, Electron). Safari parses the
   * declaration but drops it; Firefox does not support it. Those engines get
   * the CSS frosted fallback instead of a broken glass layer.
   */
  function detectSvgBackdrop(cfg) {
    if (cfg.forceSvgBackdrop) return true;
    if (cfg.forceFallback) return false;
    if (typeof window === 'undefined' || typeof document === 'undefined') return false;
    if (window.matchMedia && window.matchMedia('(prefers-reduced-transparency: reduce)').matches) return false;
    var brands = (navigator.userAgentData && navigator.userAgentData.brands) || [];
    var ua = navigator.userAgent || '';
    var isChromium = brands.length
      ? brands.some(function (b) { return /Chromium|Google Chrome|Microsoft Edge|Opera|Brave/i.test(b.brand); })
      : /(Chrome|Chromium|HeadlessChrome|Edg|OPR)\//.test(ua) && !/Firefox\//.test(ua);
    if (!isChromium) return false;
    if (window.CSS && CSS.supports && !CSS.supports('backdrop-filter', 'url("#lg-probe")')) return false;
    return true;
  }

  function ensureDefs() {
    var svg = document.getElementById(DEFS_ID);
    if (svg) return svg.querySelector('defs');
    svg = document.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('id', DEFS_ID);
    svg.setAttribute('aria-hidden', 'true');
    svg.setAttribute('focusable', 'false');
    svg.setAttribute('width', '0');
    svg.setAttribute('height', '0');
    // Never display:none: Chromium does not resolve filters inside a removed subtree.
    svg.setAttribute('style', 'position:absolute;width:0;height:0;overflow:hidden;pointer-events:none');
    var defs = document.createElementNS(SVG_NS, 'defs');
    svg.appendChild(defs);
    (document.body || document.documentElement).appendChild(svg);
    return defs;
  }

  function createFilterEl(preset, filterId) {
    var filter = document.createElementNS(SVG_NS, 'filter');
    filter.setAttribute('id', filterId);
    filter.setAttribute('x', '0');
    filter.setAttribute('y', '0');
    filter.setAttribute('width', '1');
    filter.setAttribute('height', '1');
    filter.setAttribute('filterUnits', 'objectBoundingBox');
    filter.setAttribute('primitiveUnits', 'userSpaceOnUse');
    filter.setAttribute('color-interpolation-filters', 'sRGB');
    filter.innerHTML = primitivesMarkup(preset, { x: '0', y: '0', width: '100%', height: '100%', mapHref: NEUTRAL_MAP, bumpHref: EMPTY_BUMP });
    return filter;
  }

  function resolvePreset(el, explicit) {
    var name = explicit || (el.getAttribute ? el.getAttribute('data-glass') : '');
    var key = name ? PRESET_ALIASES[String(name).toLowerCase()] : '';
    if (!key && el.classList) {
      for (var i = 0; i < CLASS_PRESETS.length; i++) {
        if (el.classList.contains('glass--' + CLASS_PRESETS[i])) { key = CLASS_PRESETS[i]; break; }
      }
    }
    return PRESETS[key] ? key : 'clear';
  }

  function readRadius(el, w, h) {
    var cs = window.getComputedStyle(el);
    var raw = cs.borderTopLeftRadius || cs.borderRadius || '0';
    var first = String(raw).trim().split(/\s+/)[0] || '0';
    var r = parseFloat(first) || 0;
    if (first.indexOf('%') !== -1) r = (r / 100) * Math.min(w, h);
    return clamp(r, 0, Math.min(w, h) / 2);
  }

  function schedule(ctrl) {
    if (ctrl._queued) return;
    ctrl._queued = true;
    var raf = window.requestAnimationFrame || function (fn) { return setTimeout(fn, 16); };
    raf(function () {
      ctrl._queued = false;
      ctrl.refresh(false);
    });
  }

  function useFallback(el, ctrl) {
    el.classList.remove('glass--live');
    el.classList.add('glass--fallback');
    el.setAttribute('data-glass-mode', 'fallback');
    if (ctrl) ctrl.mode = 'fallback';
  }

  /**
   * Mount one element. The filter preset comes from the `data-glass` attribute
   * or the `glass--<preset>` class. Without Chromium SVG backdrop support the
   * element gets the CSS fallback (frosted blur, rim, grain) and no maps.
   */
  function mount(el, options) {
    if (!el) return null;
    if (el.__glass) return el.__glass;
    if (typeof document === 'undefined') return null;

    var cfg = readConfig();
    var opts = typeof options === 'string' ? { preset: options } : (options || {});
    var presetName = resolvePreset(el, opts.preset);
    var preset = PRESETS[presetName];

    var ctrl = {
      el: el,
      preset: presetName,
      filterId: null,
      mode: 'fallback',
      state: {},
      stats: { rebuilds: 0, relayouts: 0, mapMs: 0, relayoutMs: 0, mapWidth: 0, mapHeight: 0, width: 0, height: 0 },
      refresh: function () { return false; },
      destroy: function () {}
    };
    el.__glass = ctrl;
    el.setAttribute('data-glass-preset', presetName);

    if (!detectSvgBackdrop(cfg)) {
      useFallback(el, ctrl);
      mounted.push(ctrl);
      return ctrl;
    }

    try {
      ctrl.refs = null;
      var defs = ensureDefs();
      ctrl.filterId = preset.id + '-' + (++uid);
      var filter = createFilterEl(preset, ctrl.filterId);
      defs.appendChild(filter);
      ctrl.filter = filter;
      ctrl.refs = {
        map: filter.querySelector('[data-lg="map"]'),
        bump: filter.querySelector('[data-lg="bump"]'),
        scales: Array.prototype.slice.call(filter.querySelectorAll('feDisplacementMap'))
      };

      ctrl.refresh = function (force) {
        var w = el.offsetWidth, h = el.offsetHeight;
        if (!w || !h) return false;
        var shortSide = Math.min(w, h);
        var radius = readRadius(el, w, h);
        // Small controls get a shallower bezel and a shorter throw, so the two
        // opposite rims never sample across each other.
        var bezel = Math.min(preset.bezel, shortSide * 0.45);
        var scale = Math.max(4, Math.min(preset.scale, shortSide * 0.85));
        var mapScale = mapScaleFor(w, h, window.devicePixelRatio || 1);
        var key = w + 'x' + h + '@' + fmt(radius) + ':' + fmt(mapScale) + ':' + fmt(scale) + ':' + fmt(bezel);
        if (!force && key === ctrl.state.key) return false;

        var maps = cachedMaps(w, h, radius, { bezel: bezel, curvature: preset.curvature }, mapScale);
        if (!maps) return false;
        var t0 = now();

        // Only write attributes that changed: an unchanged write still
        // invalidates the filter and re-filters the backdrop in Chromium.
        setAttr(ctrl.refs.map, 'width', w);
        setAttr(ctrl.refs.map, 'height', h);
        setAttr(ctrl.refs.map, 'href', maps.map);
        setAttr(ctrl.refs.bump, 'width', w);
        setAttr(ctrl.refs.bump, 'height', h);
        setAttr(ctrl.refs.bump, 'href', maps.bump);
        for (var i = 0; i < ctrl.refs.scales.length; i++) {
          var node = ctrl.refs.scales[i];
          var role = node.getAttribute('data-lg');
          var s = scale;
          if (role === 'scaleR') s = scale * (1 + (preset.chroma || 0));
          else if (role === 'scaleB') s = scale * (1 - (preset.chroma || 0));
          setAttr(node, 'scale', fmt(s));
        }

        if (!ctrl.styleValue) {
          // ONLY the url(). Chrome drops the SVG filter when blur()/saturate() follow it.
          ctrl.styleValue = 'url("#' + ctrl.filterId + '")';
          el.style.setProperty('-webkit-backdrop-filter', ctrl.styleValue);
          el.style.setProperty('backdrop-filter', ctrl.styleValue);
        }

        ctrl.state = { key: key, width: w, height: h, radius: radius, bezel: bezel, scale: scale, mapScale: mapScale };
        ctrl.mode = 'svg';
        el.classList.remove('glass--fallback');
        el.classList.add('glass--live');
        el.setAttribute('data-glass-mode', 'svg');
        el.setAttribute('data-glass-ready', 'true');
        el.setAttribute('data-glass-filter', ctrl.filterId);

        var relayoutMs = now() - t0;
        ctrl.stats.relayouts++;
        ctrl.stats.relayoutMs = Math.round(relayoutMs * 100) / 100;
        ctrl.stats.width = w; ctrl.stats.height = h;
        ctrl.stats.mapWidth = maps.mapWidth; ctrl.stats.mapHeight = maps.mapHeight;
        counters.relayouts++;
        counters.lastRelayoutMs = ctrl.stats.relayoutMs;
        if (!maps.cached) {
          ctrl.stats.rebuilds++;
          ctrl.stats.mapMs = Math.round(maps.ms * 100) / 100;
          counters.rebuilds++;
          counters.lastMapMs = ctrl.stats.mapMs;
        }
        return true;
      };

      ctrl.destroy = function () {
        if (ctrl.ro) { ctrl.ro.disconnect(); ctrl.ro = null; }
        if (ctrl.filter && ctrl.filter.parentNode) ctrl.filter.parentNode.removeChild(ctrl.filter);
        el.style.removeProperty('-webkit-backdrop-filter');
        el.style.removeProperty('backdrop-filter');
        el.classList.remove('glass--live', 'glass--fallback');
        ['data-glass-ready', 'data-glass-filter', 'data-glass-mode', 'data-glass-preset'].forEach(function (a) { el.removeAttribute(a); });
        el.__glass = null;
        var idx = mounted.indexOf(ctrl);
        if (idx !== -1) mounted.splice(idx, 1);
      };

      mounted.push(ctrl);
      ctrl.refresh(true);

      if (typeof ResizeObserver !== 'undefined') {
        ctrl.ro = new ResizeObserver(function () { schedule(ctrl); });
        ctrl.ro.observe(el);
      }
      if (!ctrl.ro) {
        // Very old Chromium without ResizeObserver: fall back to window resize only.
        ctrl.refresh(false);
      }
    } catch (err) {
      if (ctrl.filter && ctrl.filter.parentNode) ctrl.filter.parentNode.removeChild(ctrl.filter);
      if (ctrl.el && ctrl.el.style) {
        ctrl.el.style.removeProperty('-webkit-backdrop-filter');
        ctrl.el.style.removeProperty('backdrop-filter');
      }
      useFallback(el, ctrl);
    }
    return ctrl;
  }

  /** Mount every [data-glass] and .glass element under root (document by default). */
  function init(root) {
    if (typeof document === 'undefined') return [];
    root = root || document;
    Glass.supported = detectSvgBackdrop(readConfig());
    var nodes = root.querySelectorAll ? root.querySelectorAll('[data-glass], .glass') : [];
    var out = [];
    for (var i = 0; i < nodes.length; i++) {
      if (nodes[i].__glass) continue;
      var ctrl = mount(nodes[i]);
      if (ctrl) out.push(ctrl);
    }
    return out;
  }

  function refresh(el) {
    if (typeof document === 'undefined') return;
    if (el) {
      var c = el.__glass;
      if (c && c.refresh) c.refresh(true);
      return;
    }
    mounted.slice().forEach(function (c) { if (c.refresh) c.refresh(true); });
  }

  function destroy(el) {
    var c = el && el.__glass;
    if (c && c.destroy) c.destroy();
  }

  function stats() {
    return {
      version: VERSION,
      supported: Glass.supported,
      mounted: mounted.length,
      live: mounted.filter(function (c) { return c.mode === 'svg'; }).length,
      fallback: mounted.filter(function (c) { return c.mode === 'fallback'; }).length,
      rebuilds: counters.rebuilds,
      relayouts: counters.relayouts,
      lastMapMs: counters.lastMapMs,
      lastRelayoutMs: counters.lastRelayoutMs,
      mapGenerations: counters.mapGenerations,
      cacheEntries: cache.size
    };
  }

  var Glass = {
    version: VERSION,
    presets: PRESETS,
    presetNames: PRESET_NAMES,
    filterIds: PRESET_NAMES.map(function (n) { return PRESETS[n].id; }),
    supported: false,
    init: init,
    mount: mount,
    get: function (el) { return (el && el.__glass) || null; },
    refresh: refresh,
    destroy: destroy,
    generateMap: generateMap,
    generateBumpMap: generateBumpMap,
    generateMaps: generateMaps,
    filtersSvg: filtersSvg,
    stats: stats
  };

  if (typeof window !== 'undefined' && typeof document !== 'undefined') {
    Glass.supported = detectSvgBackdrop(readConfig());
    window.addEventListener('resize', function () { refresh(); });
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', function () {
        if (readConfig().auto) init();
      });
    } else {
      setTimeout(function () { if (readConfig().auto) init(); }, 0);
    }
  }

  return Glass;
});
