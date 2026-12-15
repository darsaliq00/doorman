// Fails the build when the web app grows past its budget (it lives on the
// router's flash). Sizes are gzipped, which is close to what the flash's
// compressed file system stores.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, extname } from 'node:path';
import { gzipSync } from 'node:zlib';

const OUT = new URL('../../router/doorman/www/', import.meta.url);
// js: every script, fetched page by page as they're opened. first: what the
// first page needs (the entry script and what index.html preloads).
const BUDGET = { first: 60, js: 160, css: 15, woff2: 55, other: 10 }; // KB, gzipped

const total = { first: 0, js: 0, css: 0, woff2: 0, other: 0 };
function walk(dir) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) { walk(p); continue; }
    const kind = { '.js': 'js', '.css': 'css', '.woff2': 'woff2' }[extname(p)] ?? 'other';
    total[kind] += gzipSync(readFileSync(p)).length;
  }
}
const root = OUT.pathname.replace(/^\/([A-Za-z]:)/, '$1');
walk(root);
const html = readFileSync(join(root, 'index.html'), 'utf8');
for (const m of html.matchAll(/(?:src|href)="\/doorman\/(assets\/[^"]+\.js)"/g))
  total.first += gzipSync(readFileSync(join(root, m[1]))).length;

let over = false;
for (const [k, v] of Object.entries(total)) {
  const kb = v / 1024;
  const bad = kb > BUDGET[k];
  over ||= bad;
  console.log(`${k.padEnd(6)} ${kb.toFixed(1).padStart(6)} KB  (budget ${BUDGET[k]} KB)${bad ? '  OVER' : ''}`);
}
const sum = (total.js + total.css + total.woff2 + total.other) / 1024;
console.log(`total  ${sum.toFixed(1).padStart(6)} KB`);
if (over) process.exit(1);
