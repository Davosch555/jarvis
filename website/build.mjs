// Renders the static site from one template and one copy file. Plain Node, no dependencies.
//   node website/build.mjs
// Writes: index.html (English, x-default), de/index.html (German), sitemap.xml, robots.txt,
// site.webmanifest and vercel.json (whose CSP carries the hash of the one inline script).
// The generated files are committed, so the folder deploys as is, with no build step.

import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { copy, ORIGIN, REPO, DOWNLOAD, LICENSE_URL, VERSION } from './src/copy.mjs';

const root = dirname(fileURLToPath(import.meta.url));
const template = readFileSync(join(root, 'src/template.html'), 'utf8');
const LANGS = ['en', 'de'];
const url = (lang) => ORIGIN + copy[lang].path;

// The only inline script: marks JS as available and, on a first visit to "/" by a German-speaking
// browser that never chose a language, moves it to /de/. Nobody who chose a language is redirected.
const headScript =
  "(function(){var d=document.documentElement;d.classList.add('js');try{if(location.pathname==='/'&&!localStorage.getItem('jarvis-lang')&&/^de\\b/i.test(navigator.language||'')){location.replace('/de/'+location.hash)}}catch(e){}})();";
const scriptHash = 'sha256-' + createHash('sha256').update(headScript, 'utf8').digest('base64');

const esc = (s) =>
  String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
// JSON that is safe inside a <script> element.
const json = (o, pretty) => JSON.stringify(o, null, pretty ? 2 : 0).replace(/</g, '\\u003c');

function langSwitch(lang) {
  const t = copy[lang];
  const link = (l, label) =>
    `<a href="${copy[l].path}" hreflang="${l}" lang="${l}" data-lang="${l}"${l === lang ? ' aria-current="true"' : ''}>${label}</a>`;
  return `<div class="lang" role="group" aria-label="${esc(t['nav.lang'])}">${link('en', 'EN')}${link('de', 'DE')}</div>`;
}

function faqHtml(lang) {
  return copy[lang].faq
    .map(
      ([q, a]) =>
        `<details class="qa"><summary>${esc(q)}<span class="qa-i" aria-hidden="true"></span></summary><p>${esc(a)}</p></details>`
    )
    .join('\n      ');
}

// Static version of the demo conversation, so the stage reads without JS (script.js rebuilds it).
function chatHtml(lang) {
  const m = copy[lang].mock;
  const segs = (arr) => arr.map(([t, b]) => (b ? `<strong>${esc(t)}</strong>` : esc(t))).join('');
  let html = `<div class="m-user"><div class="gc bubble">${esc(m.q)}</div></div><div class="m-ai">`;
  let inList = false;
  for (const b of m.answer) {
    if (b.li && !inList) { html += '<ul>'; inList = true; }
    if (!b.li && inList) { html += '</ul>'; inList = false; }
    html += b.li ? `<li>${segs(b.li)}</li>` : `<p>${segs(b.p)}</p>`;
  }
  return html + (inList ? '</ul>' : '') + '</div>';
}

function ldApp(lang) {
  const t = copy[lang];
  return {
    '@context': 'https://schema.org',
    '@type': 'SoftwareApplication',
    name: 'Jarvis',
    description: t['ld.desc'],
    url: url(lang),
    inLanguage: lang,
    operatingSystem: 'macOS 14 or later',
    applicationCategory: 'ProductivityApplication',
    softwareVersion: VERSION,
    downloadUrl: DOWNLOAD,
    license: LICENSE_URL,
    image: ORIGIN + '/assets/app-icon.png',
    isAccessibleForFree: true,
    offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
    author: { '@type': 'Organization', name: 'Jarvis contributors', url: REPO },
    sameAs: [REPO],
  };
}

function ldFaq(lang) {
  return {
    '@context': 'https://schema.org',
    '@type': 'FAQPage',
    inLanguage: lang,
    mainEntity: copy[lang].faq.map(([q, a]) => ({
      '@type': 'Question',
      name: q,
      acceptedAnswer: { '@type': 'Answer', text: a },
    })),
  };
}

function render(lang) {
  const t = copy[lang];
  const other = lang === 'en' ? 'de' : 'en';
  const vars = {
    lang,
    path: t.path,
    url: url(lang),
    urlEn: url('en'),
    urlDe: url('de'),
    origin: ORIGIN,
    ogLocale: t.ogLocale,
    ogLocaleAlt: copy[other].ogLocale,
    download: DOWNLOAD,
    repo: REPO,
    license: LICENSE_URL,
  };
  const raw = {
    headScript,
    ldApp: json(ldApp(lang), true),
    ldFaq: json(ldFaq(lang), true),
    langSwitch: langSwitch(lang),
    faqHtml: faqHtml(lang),
    mockJson: json(t.mock),
    chatHtml: chatHtml(lang),
    phReply: esc(t.mock.ph.reply),
  };
  const missing = new Set();
  const out = template
    .replace(/\{\{\{([\w.]+)\}\}\}/g, (_, k) => {
      const v = k in raw ? raw[k] : t[k];
      if (v === undefined) missing.add(k);
      return v ?? '';
    })
    .replace(/\{\{([\w.]+)\}\}/g, (_, k) => {
      const v = k in vars ? vars[k] : t[k];
      if (v === undefined || typeof v !== 'string') missing.add(k);
      return esc(v ?? '');
    });
  if (missing.size) throw new Error(`[${lang}] missing copy: ${[...missing].join(', ')}`);
  return out;
}

const write = (rel, text) => {
  const file = join(root, rel);
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, text);
  console.log('wrote', rel);
};

write('index.html', render('en'));
write('de/index.html', render('de'));

write(
  'sitemap.xml',
  `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">
${LANGS.map(
  (l) => `  <url>
    <loc>${url(l)}</loc>
    <xhtml:link rel="alternate" hreflang="en" href="${url('en')}"/>
    <xhtml:link rel="alternate" hreflang="de" href="${url('de')}"/>
    <xhtml:link rel="alternate" hreflang="x-default" href="${url('en')}"/>
  </url>`
).join('\n')}
</urlset>
`
);

write('robots.txt', `User-agent: *\nAllow: /\n\nSitemap: ${ORIGIN}/sitemap.xml\n`);

write(
  'site.webmanifest',
  json(
    {
      name: 'Jarvis',
      short_name: 'Jarvis',
      description: copy.en['meta.desc'],
      start_url: '/',
      display: 'browser',
      background_color: '#08090a',
      theme_color: '#08090a',
      icons: [
        { src: '/assets/apple-touch-icon.png', sizes: '180x180', type: 'image/png' },
        { src: '/assets/favicon-512.png', sizes: '512x512', type: 'image/png' },
      ],
    },
    true
  ) + '\n'
);

const csp = [
  "default-src 'self'",
  `script-src 'self' '${scriptHash}'`,
  "style-src 'self'",
  "img-src 'self'",
  "font-src 'self'",
  "connect-src 'self'",
  "manifest-src 'self'",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'none'",
  "frame-ancestors 'none'",
].join('; ');

write(
  'vercel.json',
  json(
    {
      cleanUrls: true,
      trailingSlash: true,
      headers: [
        {
          source: '/(.*)',
          headers: [
            { key: 'Content-Security-Policy', value: csp },
            { key: 'X-Content-Type-Options', value: 'nosniff' },
            { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
            { key: 'X-Frame-Options', value: 'DENY' },
            { key: 'Permissions-Policy', value: 'camera=(), microphone=(), geolocation=()' },
          ],
        },
        {
          source: '/assets/(.*)',
          headers: [{ key: 'Cache-Control', value: 'public, max-age=604800' }],
        },
      ],
    },
    true
  ) + '\n'
);
