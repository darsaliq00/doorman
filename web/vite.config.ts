import { defineConfig, type Plugin } from 'vite';
import preact from '@preact/preset-vite';
import { mockApi } from './mock/api.ts';

// The page's security policy. Only in the build: the dev server injects
// inline scripts that it would block.
const CSP = [
  "default-src 'self'",
  "connect-src 'self'",
  "img-src 'self' data:",
  "style-src 'self'",
  "font-src 'self'",
  "base-uri 'none'",
  "form-action 'self'",
  "object-src 'none'",
].join('; ');

function csp(): Plugin {
  return {
    name: 'doorman-csp',
    apply: 'build',
    transformIndexHtml: (html) =>
      html.replace('<meta charset="utf-8">', `<meta charset="utf-8">\n    <meta http-equiv="Content-Security-Policy" content="${CSP}">`),
  };
}

export default defineConfig({
  // Served by the router at /doorman/ (see router/doorman/web.sh).
  base: '/doorman/',
  plugins: [preact(), csp(), mockApi()],
  build: {
    outDir: '../router/doorman/www',
    emptyOutDir: true,
    // Fonts and icons stay files: the page's policy blocks nothing inline,
    // and the router serves files fine.
    assetsInlineLimit: 0,
    modulePreload: { polyfill: false },
    target: 'es2020',
  },
});
