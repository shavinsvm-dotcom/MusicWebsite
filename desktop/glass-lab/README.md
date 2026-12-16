# Lilt Glass Lab — Apple-style liquid glass for desktop Chromium

A self-contained glass kit for the desktop app (Electron / Chromium). It bends the live page behind each glass element with an SVG `feDisplacementMap`, adds a crisp specular rim from `feSpecularLighting`, and keeps the body clear and nearly untinted, like Apple's Liquid Glass.

Everything lives in `desktop/glass-lab/`. No dependencies, no build step, no network access at runtime.

| File | Purpose |
| --- | --- |
| `filters.svg` | The six canonical filter definitions (`lg-clear`, `lg-frosted`, `lg-lens`, `lg-pill`, `lg-circle`, `lg-chroma`). Generated from `glass.js`. |
| `glass.js` | Drop-in runtime: support check, one filter clone per element, displacement and bevel map generator, per-element ResizeObserver, map cache. Exposes `window.Glass`. |
| `glass.css` | Drop-in styles: `.glass` plus one class per preset, gradient rim, top gloss, fine grain, CSS fallback. |
| `index.html` | Lab page: moving scene, six materials, controls, sample Lilt player bar and lyric panel, live diagnostics, A/B refraction toggle. |
| `sync-filters.mjs` | Regenerates `filters.svg` from `glass.js` (`node sync-filters.mjs`, add `--check` to verify). |

---

## 1. Filter ids and presets

| Preset | Filter id | Class | Displacement `scale` / `bezel` | Primitives | Look |
| --- | --- | --- | --- | --- | --- |
| clear | `lg-clear` | `.glass--clear` | 40 / 28 px | 7 | Clear panel: strong lens bend at the rim, clear centre, crisp top-left highlight. Panels, cards, toolbars. |
| frosted | `lg-frosted` | `.glass--frosted` | 24 / 24 px | 8 | 14 px blur inside the filter plus a soft rim bend. Lyrics, menus, dense text. |
| lens | `lg-lens` | `.glass--lens` | 44 / 26 px | 7 | Strongest bevel highlight. Buttons, toggles, play/pause. |
| pill | `lg-pill` | `.glass--pill` | 42 / 28 px | 7 | Capsule with full-round ends. Top bar, segmented thumb, player bar. |
| circle | `lg-circle` | `.glass--circle` | 42 / 28 px | 7 | Round button (`aspect-ratio: 1`). Transport controls, switch thumb. |
| chroma | `lg-chroma` | `.glass--chroma` | 42 / 28 px, chroma 0.16 | 14 | Three displacement passes (R ×1.16, G ×1.0, B ×0.84) for a red/blue fringe at the rim, plus a tighter highlight. |

Each `<filter>` has `filterUnits="objectBoundingBox"` (region = the element's border box), `primitiveUnits="userSpaceOnUse"` and `color-interpolation-filters="sRGB"`.

Filter chain, in order:

1. `feImage` – displacement map (PNG data URL, R = X, G = Y around grey 128).
2. `feDisplacementMap` – samples the backdrop around the rim (`xChannelSelector="R"`, `yChannelSelector="G"`). The chroma preset runs three of these and recombines one channel from each with `feColorMatrix` + `feComposite arithmetic`.
3. `feGaussianBlur` – only for the frosted preset (blur ≥ 0.5 px).
4. `feImage` – bevel height map (alpha = height).
5. `feSpecularLighting` – two grazing lights: key at azimuth 225°, elevation 22° (top-left) and a cool bounce at 45°, 8° (bottom-right). Flat glass reflects almost nothing, so only the tilted rim lights up.
6. `feComposite operator="in"` + `feBlend mode="screen"` – mask the highlight to the glass and screen it on top.
7. `feColorMatrix type="matrix"` – saturation × brightness in one pass (clear: 1.55 × 1.06).

`filters.svg` holds the same filters with 1×1 placeholder images (neutral grey = no bend, transparent = no highlight). It is valid on its own and is the reference copy. **glass.js never loads it at runtime**: it builds the same markup from the same templates, then clones one filter per element with a unique id (`lg-clear-1`, `lg-pill-2`, …) and fills in the element-sized maps. Run `node desktop/glass-lab/sync-filters.mjs` after you change filter templates in `glass.js`.

---

## 2. Using the kit (drop-in)

```html
<link rel="stylesheet" href="glass-lab/glass.css">

<div class="glass glass--clear" data-glass="clear">Clear panel</div>
<div class="glass glass--frosted" data-glass="frosted">Frosted card</div>
<button class="glass glass--lens glass-btn" data-glass="lens">Play</button>
<span class="glass glass--pill" data-glass="pill">Up Next</span>
<button class="glass glass--circle glass-btn" data-glass="circle" aria-label="Next">…</button>
<div class="glass glass--chroma" data-glass="chroma">Chromatic edge</div>

<script src="glass-lab/glass.js"></script>
```

`glass.js` runs `Glass.init()` by itself on `DOMContentLoaded` (set `window.GlassConfig = { auto: false }` before loading it to turn this off). `init()` is idempotent, so calling it again after a view renders is safe.

How the preset is chosen: `data-glass="<preset>"` first, then the `glass--<preset>` class, then `clear`. Aliases: `panel`→clear, `frost`→frosted, `button`/`toggle`→lens, `capsule`→pill, `round`→circle, `chromatic`→chroma. Because `data-glass` wins, `data-glass="chroma" class="glass glass--pill"` gives a chroma-filtered capsule.

The CSS classes set shape, tint, fallback blur and the rim. Put layout classes (`glass-btn`, your own padding/size) on the same element. Do not add `overflow: hidden` to `.glass`.

### JavaScript API

| Call | What it does |
| --- | --- |
| `Glass.init(root?)` | Mounts every `[data-glass]` and `.glass` under `root` (default: `document`). Returns controllers. |
| `Glass.mount(el, presetOrOptions?)` | Mounts one element. `preset` is a preset name or `{ preset: 'pill' }`. Returns a controller (`el`, `preset`, `filterId`, `mode`, `state`, `stats`, `refresh(force)`, `destroy()`). Use this for React/Vue nodes that appear after load. |
| `Glass.refresh(el?)` | Re-measures and rebuilds maps immediately (all mounted elements when `el` is omitted). |
| `Glass.destroy(el)` | Disconnects the observer, removes the filter and the inline `backdrop-filter`. |
| `Glass.generateMap({width, height, radius, bezel, curvature, scale})` | Returns a canvas with the R/G displacement map for any size and corner radius. |
| `Glass.generateBumpMap({…})` | Same shape, alpha = bevel height for `feSpecularLighting`. |
| `Glass.generateMaps({…})` | `{ map, bump }` PNG data URLs plus metrics. |
| `Glass.supported` | `true` when SVG filters in `backdrop-filter` are active in this engine. |
| `Glass.stats()` | Counters: mounted, live, fallback, rebuilds, relayouts, last map/relayout time. |
| `Glass.presets`, `Glass.filterIds` | Preset table and the six static filter ids. |

```js
// Dynamic node (React effect, Electron view mount)
const el = document.querySelector('.player-bar');
const ctrl = Glass.mount(el, 'pill');   // el already has class "glass glass--pill"
// later
ctrl.destroy();
```

What glass.js writes to an element when live:

- inline `-webkit-backdrop-filter` / `backdrop-filter: url("#lg-<preset>-<n>")` (nothing else in the value),
- `data-glass-mode="svg"`, `data-glass-ready="true"`, `data-glass-preset`, `data-glass-filter`,
- class `glass--live`.
- A hidden `<svg id="glass-lab-defs">` with one `<filter>` child is appended to `<body>` once (never `display: none`; Chromium does not resolve filters in a removed subtree).

On engines without support the element gets `data-glass-mode="fallback"` and class `glass--fallback`; the stylesheet then supplies `backdrop-filter: blur(...) saturate(...) brightness(...)` (frosted, no bend) plus the same rim and grain.

### Important: CSS must say only `url("#id")`

Tested in Chrome 158: `backdrop-filter: url("#f") blur(0.3px) saturate(1.4)` renders **only** the blur/saturation and silently drops the SVG filter. The element looked identical to the CSS fallback until every effect (blur, specular, saturation, brightness) was moved inside the SVG filter. So:

- Keep `backdrop-filter: url("#lg-…")` alone. Do not append `blur()`, `saturate()` or `brightness()` next to it.
- To change blur or colour, change the preset values in `glass.js` (and re-run `sync-filters.mjs`).

---

## 3. How the app should apply it

1. **Load once** in the renderer (or import the CSS in the bundle and copy `glass.js` next to it): `glass.css`, then `glass.js`. No fetch is used, so it works from `file://`, a custom Electron protocol and a dev server.
2. **Mark the glass elements.** Use the existing `.glass` elements and add `data-glass="<preset>"` plus `glass--<preset>`. The element that carries the class must be the rounded element itself (its border box is what gets bent and clipped).
3. **Call `Glass.init()`** after the first render, or `Glass.mount(el, preset)` for nodes added later. Call `Glass.destroy(el)` when a node with glass is unmounted (React effect cleanup). `ResizeObserver` handles later size changes.
4. **Keep the backdrop reachable.** Chromium bends the painted page behind the element. These CSS properties on `.glass` **or any ancestor** turn it into a backdrop root, and the glass then only sees itself (no bend, no blur of the page):
   - `filter`, `opacity < 1`, `mask`, `clip-path`, `backdrop-filter`, `mix-blend-mode` other than `normal`, `isolation: isolate`, `will-change` of any of those,
   - `transform` or `will-change: transform` on a wrapper (translate on the glass element itself is fine; animating its size or `scale` is expensive — see below).
   - Do not use `overflow: hidden` on the glass element (it clips the shadow; round the content instead).
5. **Do not nest glass inside glass** for important content. A child of a `backdrop-filter` element sees the parent, not the page. The lab's circular transport buttons inside the player bar still render, because they bend the bar's own painted backdrop, but their lens sees the bar, not the scene.
6. **Moving backgrounds.** The lab animates the scene behind the glass and the glass follows at full frame rate on the test machine. On integrated GPUs keep the animated area and the number of glass elements over it modest (see section 5).

### Resize and rebuild behaviour

- Each mounted element has its own `ResizeObserver`. A size change schedules one `requestAnimationFrame`, then re-measures `offsetWidth/offsetHeight`, the computed `border-top-left-radius` and `devicePixelRatio`.
- A map rebuild happens only when the rounded `width × height`, radius, bezel, scale or map resolution changes. Attribute writes are compared before writing, because writing an unchanged value re-filters the backdrop.
- Maps are cached in an LRU (80 entries) keyed by size, radius, bezel, curvature and pixel ratio. Returning to a previous size (window resize back, sidebar toggle) costs no map build.
- Small controls are clamped: `bezel ≤ 0.45 × short side`, `scale ≤ 0.85 × short side`, so opposite rims of a 32 px thumb never sample across each other. Corner radius is clamped to `min(w, h) / 2` (so `border-radius: 999px` works for pills).
- Map resolution is `min(dpr, √(700 000 / (w × h)))` (minimum 0.5), so a 1200 × 600 panel gets a 1183 × 592 map instead of a 2400 × 1200 one.
- For drag or slide animations, keep the element size fixed and move it with `transform: translate` or `top/left`; only the filter region moves, no map rebuild. Avoid animating width/height of glass elements every frame.
- A `window.resize` listener calls `refresh(false)` on all elements for DPR changes (window moved to another monitor); cached sizes stay free.

---

## 4. Map generator

`Glass.generateMaps({ width, height, radius, bezel, curvature, scale })` (and `generateMap` / `generateBumpMap` for raw canvases) works for any size and corner radius:

- For each pixel it takes the signed distance `d` to the rounded rectangle (`d < 0` inside) and the outward edge normal `(nx, ny)`.
- Inside the bezel (`t = clamp(-d / bezel, 0, 1)`): `mag = (1 - t)^curvature`, and the map stores `R = 128 + nx·mag·127`, `G = 128 + ny·mag·127`, `B = 128`, `A = 255`. Flat centre and outside pixels are neutral `128, 128`.
- `feDisplacementMap` samples at `x + scale·(R/255 − 0.5)`. With the outward normal the rim reads from *outside* the element, so the surroundings get pulled into the edge like a real lens (Chromium feeds pixels beyond the border box to a backdrop filter).
- The bump map uses the same geometry: `A = 255·√(1 − (1 − t)²)` inside the bezel, 255 in the flat centre, 0 outside.

Typical examples: `bezel` 24–28 px, `curvature` 1.95–2.2, `scale` 24–44. Larger `scale` = stronger bend, larger `curvature` = bend hugs the rim tighter.

---

## 5. Performance notes

Measured on 2026-12-16 in the cloud browser: **Chromium 158** (Chrome, Windows, ANGLE / D3D11 on Intel HD Graphics 630, 4 vCPUs, DPR 1). Numbers are indicative, not a benchmark.

| Work | Measured |
| --- | --- |
| Map build + PNG encode, 148 × 44 button @1x | 0.9 ms |
| Map build, 400 × 220 panel @1x / @2x | 2.3 ms / 11.9 ms |
| Map build, 900 × 94 player bar @2x | 31.3 ms |
| Map build, 1200 × 600 panel (auto-capped map) | 24.3 ms |
| Filter relayout (size/attribute writes only, cache hit) | 0.4–0.7 ms |
| Lab page, 21 glass elements over the animated scene | 61 fps steady state (other runs right after load: 26–28 fps; the cloud browser's frame pacing varies) |
| Lab page, backdrop static (scene animations paused) | 60.6 fps |

What mattered in practice:

- **Animated blurred layers are the first cost.** In the first lab draft four CSS `filter: blur(64px)` blobs animated over the whole scene and capped the frame rate at 8–24 fps *even with no glass at all*. Soft radial gradients (no CSS blur) fixed it. Prefer gradient blobs over animated `filter: blur()` layers behind glass.
- **Static backdrop = free.** When nothing behind the glass changes, the filter is not re-run (60 fps).
- **Primitive count.** `lg-clear`, `lg-lens`, `lg-pill`, `lg-circle` use 7 primitives; `lg-frosted` 8; `lg-chroma` 14 (three displacement passes). Use chroma on a few small accents, not on large panels.
- **Avoid rebuilding maps during motion.** Resize uses cached maps; dragging glass with a fixed size rebuilds nothing.
- **Do not animate `transform: scale()` on glass or a wrapper** (re-rasterises and can flash); translated layers reuse their pixels.
- Keep the number of glass elements over continuously moving content lower on weak GPUs; the 21-element lab page is a stress case.

---

## 6. What was tested, what works, what does not

Tested in the cloud Chromium browser (Chrome 158, Windows, real GPU through ANGLE/D3D11, DPR 1), served over HTTPS, plus Node 24 for `sync-filters.mjs --check` and static XML parse of `filters.svg`.

**Works:**

- All 21 glass elements on `index.html` mount live (`21 live / 0 fallback`), zero console errors. Each has `backdrop-filter: url("#lg-…")` computed (no other functions).
- Refraction is real: with the scene frozen, the "on" and "off" (CSS fallback) screenshots differ on 17.5 % of the clear panel's pixels (mean channel difference 6.6/255, max 108) and on 18.1 % of the circle button (mean 8.4, max 200). The difference sits on the bent rim; the flat centre is untouched. Before the `url()`-only fix, the two screenshots were pixel-identical (0 %), so no SVG filter was running. Straight bands bend at every rim.
- Specular rim yes; chromatic fringe yes: on a black/white stripe fixture, `lg-chroma` adds coloured pixels up to 255 channel spread near the rim (1.2 % of lit pixels); `lg-clear` has 0 % (max spread 28).
- Interactions: segmented glass thumb slides under the selected tab, switch thumb slides, Like toggles, play/pause pauses the lyric sweep and swaps the icons.
- Resize: at 1440 → 1180 px, 8 elements rebuilt maps (rebuilds 22 → 30); back to 1440 px, rebuilds stayed at 30 (all cache hits) while relayouts increased (66 → 87).
- Fallback: with `window.GlassConfig = { forceFallback: true }`, all 21 elements get `glass--fallback`, `data-glass-mode="fallback"`, computed `backdrop-filter: blur(14px) saturate(1.5) brightness(1.06)`, and no SVG filters are created.
- `filters.svg` parses as XML and matches `glass.js` (`sync-filters.mjs --check` passes).

**Chromium findings (Chrome 158):**

- `backdrop-filter: url(#f) blur(…) saturate(…)` drops the SVG filter and renders only the CSS functions. Use `url(#f)` alone; all effects live inside the filter.
- `feImage` with a PNG data-URL map works inside `backdrop-filter` in this version (displacement, specular, blend all run). Older reports of blank `feImage` in backdrop filters did not reproduce here; if a future Electron upgrade breaks it, the fallback is a filter built from `feTurbulence` / `feConvolveMatrix` primitives.
- Chromium provides backdrop pixels beyond the border box to the filter, so outward rim sampling works without dark edges.

**Does not work / not covered:**

- **Safari and Firefox**: SVG `url()` filters inside `backdrop-filter` are not applied (WebKit bug 245510; a WebKit fix was in review in July 2026). These engines get the CSS frosted fallback only. Not tested in this environment.
- **Electron binary**: not run here; Electron uses the same Chromium engine, so it should behave like Chrome 158. Verify once in the app.
- **DPR 2 screenshots**: the cloud browser ran at DPR 1. The generator supports DPR 2 (map capping and timing were measured), but the 2× look was not inspected.
- **Display-P3 screens**: Chromium converts coloured filter inputs to the display profile on P3 screens, which can twist coloured displacement maps. Grey and alpha are not affected. Test on a P3 Mac; if the bend looks skewed, rebuild the map as grey fields packed through alpha (see nordify/css-liquid-glass, "Why everything is grey"). Not implemented here.
- Static `filters.svg` on its own does nothing visible until maps are filled in; use `glass.js` (or copy the generated data-URL approach).

---

## 7. Lab page (`index.html`)

Open it through any static server (for example `python3 -m http.server 3000` inside `desktop/glass-lab/`). Sections:

- **Hero**: headline and three glass controls, one of which is the A/B switch **Refraction: on/off** (destroys and re-mounts every filter so you can compare with the CSS fallback).
- **Six materials**: clear, frosted, chroma tiles, and circle / pill / lens specimens over the moving scene.
- **Controls that respond**: segmented control with sliding glass pill, switch with glass thumb, Like and Play/Pause lens buttons.
- **Lilt player**: frosted "now playing" card, clear lyric panel with a karaoke sweep, capsule player bar with circular lens transport buttons.
- **How it runs / Live diagnostics**: engine, support, mounted count, maps generated / cached, last map build, last relayout, rolling frame rate.

The scene is a sibling behind the content (`position: fixed`), never an ancestor of glass: four gradient blobs, slow rotating light bands, drifting dots.

## 8. Tuning the look

- **Clearer / stronger bend**: raise `scale` (more displacement at the rim) or `bezel` (wider rim band) in `PRESETS` in `glass.js`; re-run `sync-filters.mjs`.
- **Stronger or tighter highlight**: raise `spec.constant` / `spec.exponent` or `spec.surfaceScale`. Do not raise the light `elevation` above ~30°: a steep light adds a white haze over the whole pane and loses the clear Apple look.
- **Frosted amount**: `blur` on the frosted preset (runs as `feGaussianBlur` inside the filter).
- **Rim and gloss**: `--glass-rim`, `--glass-sheen`, `--glass-tint`, `--glass-grain-opacity` custom properties in `glass.css`.
- **Colour fringe**: `chroma` (0.16 = ±16 % scale difference between red and blue passes).
