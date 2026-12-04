// GENERATED from golden-paths-shared/frontend/contract/fixture.ts by scripts/sync-golden-shared.sh: edit the source, not this copy.
// TEST SUPPORT (B269): a fetch that answers from the recorded CONTRACT FIXTURE (contract/items.json, recorded from the
// python/fastapi reference by scripts/record-frontend-contract-fixture.sh). It stands in for the backend in component
// tests: what the deep contract answers, never backend coverage.
import fixture from './items.json';
import type { Fetch } from './api';

type Recorded = { method: string; path: string; status: number; body: unknown };

/** The recorded answers, by name: list, list_empty, item, create, not_found, invalid_body, invalid_query, ... */
export const recorded = fixture.responses as Record<string, Recorded>;

export type FixtureOptions = {
  /** GET /items answers the recorded empty list. */
  empty?: boolean;
  /** GET /items answers this recorded error instead (e.g. 'not_found', 'invalid_query'). */
  failList?: string;
  /** Every call fails at the network, as if the service were down. */
  down?: boolean;
  /** Calls wait for this promise first (to observe a loading state). */
  hold?: Promise<void>;
};

export type FixtureFetch = Fetch & { calls: { url: string; method: string; body?: string }[] };

/** Each recorded body as the text a server sends; every answer parses it afresh, as a real response would (and so a
 *  test can never change what the next one reads). */
const bodyText = Object.fromEntries(Object.entries(recorded).map(([name, r]) => [name, JSON.stringify(r.body)]));

function answer(name: string) {
  const r = recorded[name];
  if (!r) throw new Error(`no recorded response named ${name}`);
  return { ok: r.status < 400, status: r.status, json: async () => JSON.parse(bodyText[name]) as unknown };
}

/** A Fetch over the fixture. Routes: GET <base>/items, GET <base>/items/1 (item), any other id (not_found), POST <base>/items
 *  (create, or invalid_body when the name is empty). Records every call. */
export function fixtureFetch(options: FixtureOptions = {}): FixtureFetch {
  const calls: FixtureFetch['calls'] = [];
  const fetchFn = (async (url, init) => {
    const method = init?.method ?? 'GET';
    calls.push({ url, method, body: init?.body });
    if (options.hold !== undefined) await options.hold;
    if (options.down) throw new TypeError('fetch failed');
    const path = url.replace(/^[a-z]+:\/\/[^/]+/, '').replace(/^\/api/, '').split('?')[0];
    if (method === 'POST' && path === '/items') {
      const body = JSON.parse(init?.body ?? '{}') as { name?: string };
      return answer(body.name ? 'create' : 'invalid_body');
    }
    if (path === '/items') return answer(options.failList ?? (options.empty ? 'list_empty' : 'list'));
    const id = /^\/items\/(.+)$/.exec(path)?.[1];
    if (id !== undefined) return answer(id === '1' ? 'item' : 'not_found');
    return answer('not_found');
  }) as FixtureFetch;
  fetchFn.calls = calls;
  return fetchFn;
}

/** A promise and its release, to hold a fetch open while a test looks at the loading state. */
export function gate(): { hold: Promise<void>; release: () => void } {
  let release!: () => void;
  const hold = new Promise<void>((resolve) => {
    release = resolve;
  });
  return { hold, release };
}
