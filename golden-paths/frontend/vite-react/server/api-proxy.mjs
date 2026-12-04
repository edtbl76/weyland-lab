// GENERATED from golden-paths-shared/frontend/server/api-proxy.mjs by scripts/sync-golden-shared.sh: edit the source, not this copy.
// The /api proxy for the SPA servers (B269): the browser calls its own origin, `/api/items...`, and this forwards to
// the deep-contract service at GOLDEN_API_URL (`/items...`), so the page needs no CORS and no build-time backend URL.
// A missing or unreachable backend answers the v2 error envelope, so the page shows an error state, never a raw page.
// Node's standard library only.
//
//   import { proxyApi } from './server/api-proxy.mjs';
//   if (await proxyApi(req, res)) return;          // first in the request handler
const FORWARDED = ['content-type', 'x-request-id', 'accept'];

function envelope(res, status, code, message) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify({ error: { code, message, request_id: '' } }));
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

/** Handles /api and /api/... (true), or leaves the request alone (false). */
export async function proxyApi(req, res, base = process.env.GOLDEN_API_URL ?? '') {
  const url = req.url ?? '/';
  if (url !== '/api' && !url.startsWith('/api/') && !url.startsWith('/api?')) return false;
  if (!base) {
    envelope(res, 503, 'no_backend', 'GOLDEN_API_URL is not set: this frontend has no items service to call');
    return true;
  }
  const headers = {};
  for (const name of FORWARDED) if (req.headers[name]) headers[name] = req.headers[name];
  try {
    const answer = await fetch(base.replace(/\/$/, '') + url.slice('/api'.length), {
      method: req.method,
      headers,
      body: req.method === 'GET' || req.method === 'HEAD' ? undefined : await readBody(req),
    });
    const out = {};
    for (const name of ['content-type', 'x-request-id']) if (answer.headers.get(name)) out[name] = answer.headers.get(name);
    res.writeHead(answer.status, out);
    res.end(Buffer.from(await answer.arrayBuffer()));
  } catch (e) {
    envelope(res, 502, 'unavailable', `the items service did not answer (${e.cause?.code ?? e.message})`);
  }
  return true;
}
