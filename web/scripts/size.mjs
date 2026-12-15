// Fails the build when the web app grows past its budget (it lives on the
// router's flash). Sizes are gzipped, which is close to what the flash's
// compressed file system stores.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, extname } from 'node:path';
import { gzipSync } from 'node:zlib';

const OUT = new URL('../../router/doorman/www/', import.meta.url);
const BUDGET = { js: 80, css: 15, woff2: 55, other: 10 }; // KB, gzipped

const total = { js: 0, css: 0, woff2: 0, other: 0 };
function walk(dir) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) { walk(p); continue; }
    const kind = { '.js': 'js', '.css': 'css', '.woff2': 'woff2' }[extname(p)] ?? 'other';
    total[kind] += gzipSync(readFileSync(p)).length;
  }
}
walk(OUT.pathname.replace(/^\/([A-Za-z]:)/, '$1'));

let over = false;
for (const [k, v] of Object.entries(total)) {
  const kb = v / 1024;
  const bad = kb > BUDGET[k];
  over ||= bad;
  console.log(`${k.padEnd(6)} ${kb.toFixed(1).padStart(6)} KB  (budget ${BUDGET[k]} KB)${bad ? '  OVER' : ''}`);
}
const sum = Object.values(total).reduce((a, b) => a + b, 0) / 1024;
console.log(`total  ${sum.toFixed(1).padStart(6)} KB`);
if (over) process.exit(1);
