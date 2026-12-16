#!/usr/bin/env node
// Regenerates filters.svg from the filter templates in glass.js.
// Usage: node sync-filters.mjs          (writes filters.svg)
//        node sync-filters.mjs --check  (exit 1 when filters.svg is out of date)
import { createRequire } from 'node:module';
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const here = dirname(fileURLToPath(import.meta.url));
const Glass = require(join(here, 'glass.js'));

const target = join(here, 'filters.svg');
const svg = Glass.filtersSvg();

if (process.argv.includes('--check')) {
  const current = existsSync(target) ? readFileSync(target, 'utf8') : '';
  if (current !== svg) {
    console.error('filters.svg is out of date. Run: node desktop/glass-lab/sync-filters.mjs');
    process.exit(1);
  }
  console.log('filters.svg matches glass.js');
} else {
  writeFileSync(target, svg);
  console.log('filters.svg written (' + Glass.filterIds.join(', ') + ')');
}
