// GENERATED from golden-paths-shared/frontend/smoke/render.mjs by scripts/sync-golden-shared.sh: edit the source, not this copy.
// The SPA smoke's renderer (B269, owner: "jsdom render"): loads a route of the built app in jsdom, runs its bundle,
// and waits until the rendered page shows every expected text. The page's fetch goes over the real network to the
// frontend's own server (its /api proxy, then the contract fixture), so this is the shipped bundle rendering recorded
// data, not a test double.
//
// jsdom does not run <script type="module">, and Vite and Angular build ES modules, so module scripts are evaluated
// here with Node's vm.SourceTextModule inside jsdom's own script context (a loader fetches each chunk by URL, dynamic
// import() included). Needs `node --experimental-vm-modules`.
//
//   node --experimental-vm-modules smoke/render.mjs <url> <expected text>...
//   exit 0 every text rendered · 1 a text never appeared (the page text and any page errors are printed) · 2 usage
import vm from 'node:vm';
import { JSDOM, VirtualConsole } from 'jsdom';

const [url, ...expected] = process.argv.slice(2);
if (!url || expected.length === 0 || typeof vm.SourceTextModule !== 'function') {
  console.error('usage: node --experimental-vm-modules smoke/render.mjs <url> <expected text>...');
  process.exit(2);
}

const errors = [];
const virtualConsole = new VirtualConsole();
virtualConsole.on('jsdomError', (e) => errors.push(`jsdom: ${e.message}`));
virtualConsole.on('error', (...args) => errors.push(`console.error: ${args.map(String).join(' ')}`));

const page = await fetch(url);
if (!page.ok) {
  console.error(`render: ${url} answered ${page.status}`);
  process.exit(1);
}
const dom = new JSDOM(await page.text(), { url, runScripts: 'outside-only', pretendToBeVisual: true, virtualConsole });
const { window } = dom;
// the page's fetch: the real network, relative URLs resolved against the page
// (jsdom has no Request class: a request object is recognised by its url, never by instanceof). The page's init is
// rebuilt from Node's own pieces: Node's fetch rejects jsdom's AbortSignal (another realm's class; Angular's fetch
// backend always passes one), so the page's abort is forwarded to a Node AbortController, and browser-only fields
// (credentials, mode, referrer, ...) are dropped.
window.fetch = (input, init = {}) => {
  const target = new URL(typeof input === 'object' && input !== null && 'url' in input ? input.url : String(input), window.location.href);
  const abort = new AbortController();
  if (init.signal) {
    if (init.signal.aborted) abort.abort();
    else init.signal.addEventListener('abort', () => abort.abort());
  }
  const headers = init.headers && typeof init.headers[Symbol.iterator] === 'function' ? [...init.headers] : init.headers;
  return fetch(target, { method: init.method, headers, body: init.body, redirect: init.redirect, signal: abort.signal });
};
const context = dom.getInternalVMContext();

const modules = new Map();
async function load(specifier, referrer) {
  const href = new URL(specifier, referrer).href;
  if (!modules.has(href)) {
    const res = await fetch(href);
    if (!res.ok) throw new Error(`module ${href} answered ${res.status}`);
    modules.set(href, compile(await res.text(), href));
  }
  return modules.get(href);
}
function compile(source, href) {
  return new vm.SourceTextModule(source, {
    identifier: href,
    context,
    initializeImportMeta: (meta) => {
      meta.url = href;
    },
    importModuleDynamically: async (specifier) => run(await load(specifier, href)),
  });
}
async function run(mod) {
  if (mod.status === 'unlinked') await mod.link((specifier, referrer) => load(specifier, referrer.identifier));
  if (mod.status === 'linked') await mod.evaluate();
  return mod;
}

// A page's scripts resolve against its base URL, as in a browser: Angular's index.html sets <base href="/"> and loads
// "main-....js" relative to it, which against /items/1 itself would be /items/main-....js.
const base = window.document.baseURI;
try {
  for (const script of window.document.querySelectorAll('script')) { // a static NodeList: the page's scripts as served
    if (script.type === 'module') {
      await run(script.src ? await load(script.getAttribute('src'), base) : compile(script.textContent, `${url}#inline`));
    } else if (!script.type || script.type === 'text/javascript') {
      const source = script.src ? await (await fetch(new URL(script.getAttribute('src'), base))).text() : script.textContent;
      vm.runInContext(source, context, { filename: script.src || `${url}#inline` });
    }
  }
} catch (e) {
  errors.push(`script: ${e.stack ?? e}`);
}

const text = () => window.document.body?.textContent ?? '';
const deadline = Date.now() + 15000;
while (Date.now() < deadline && !expected.every((t) => text().includes(t))) {
  await new Promise((resolve) => setTimeout(resolve, 100));
}
const missing = expected.filter((t) => !text().includes(t));
window.close();
if (missing.length > 0) {
  console.error(`render: ${url} never showed ${missing.map((t) => JSON.stringify(t)).join(', ')}`);
  console.error(`page text: ${text().replace(/\s+/g, ' ').trim().slice(0, 400)}`);
  for (const e of errors) console.error(e);
  process.exit(1);
}
console.log(`render: ${url} showed ${expected.map((t) => JSON.stringify(t)).join(', ')}`);
