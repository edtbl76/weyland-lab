// GENERATED from golden-paths-shared/frontend/smoke/fixture-api.mjs by scripts/sync-golden-shared.sh: edit the source, not this copy.
// The smoke's stand-in for the deep-contract backend (B269): serves the recorded CONTRACT FIXTURE
// (contract/items.json) on a port, so a frontend's /items routes render real recorded answers in its smoke Job. Node's
// standard library only. Never a backend test: it answers what the fixture recorded.
//
//   node smoke/fixture-api.mjs <port>
import { createServer } from 'node:http';
import { readFileSync } from 'node:fs';

const fixture = JSON.parse(readFileSync(new URL('../contract/items.json', import.meta.url), 'utf8'));
const port = Number(process.argv[2] ?? 9099);

function send(res, name) {
  const r = fixture.responses[name];
  res.writeHead(r.status, { 'content-type': 'application/json', 'x-request-id': `fixture-${name}` });
  res.end(JSON.stringify(r.body));
}

createServer((req, res) => {
  const path = (req.url ?? '/').split('?')[0];
  if (path === '/ready') {
    res.end('{"status":"ready"}');
    return undefined;
  }
  if (req.method === 'POST' && path === '/items') {
    let body = '';
    req.on('data', (chunk) => (body += chunk));
    req.on('end', () => {
      let name = '';
      try {
        name = JSON.parse(body).name ?? '';
      } catch {
        name = '';
      }
      send(res, name ? 'create' : 'invalid_body');
    });
    return undefined;
  }
  if (req.method === 'GET' && path === '/items') return send(res, 'list');
  if (req.method === 'GET' && path === '/items/1') return send(res, 'item');
  return send(res, 'not_found');
}).listen(port, '127.0.0.1', () => console.log(`fixture-api: the contract fixture on :${port}`));
