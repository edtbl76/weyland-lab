// Adapted deep contract v2 (B269), Astro: the SERVER path. The pages' frontmatter loads through loadList and loadItem,
// which call the deep-contract service at GOLDEN_API_URL; here they call the recorded CONTRACT FIXTURE
// (contract/items.json, recorded from the python/fastapi reference). The /api proxy endpoint the island posts through
// is tested against a stubbed upstream. The fixture stands in for the backend: it tests the frontend's calls, never
// the backend.
import { fixtureFetch, recorded, type FixtureOptions } from '../contract/fixture';
import { loadItem, loadList } from '../src/lib/items';
import { ALL as proxy } from '../src/pages/api/[...path]';

let mockFixture = fixtureFetch();
jest.mock('../src/lib/server-api', () => ({
  serverApi: () =>
    (jest.requireActual('../contract/api') as typeof import('../contract/api')).itemsApi('http://items.test', mockFixture),
}));
function serveFixture(options: FixtureOptions = {}) {
  mockFixture = fixtureFetch(options);
  return mockFixture;
}

afterEach(() => {
  delete process.env.GOLDEN_API_URL;
  jest.restoreAllMocks();
});

describe('the list page loads', () => {
  test('the recorded page of items', async () => {
    const calls = serveFixture();
    expect(await loadList()).toEqual({ page: recorded.list.body });
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items?limit=20&offset=0']);
  });

  test('the error envelope as data, so the page renders it', async () => {
    serveFixture({ failList: 'invalid_query' });
    expect(await loadList()).toEqual({ error: (recorded.invalid_query.body as { error: unknown }).error });
  });

  test('a service that does not answer as an error too', async () => {
    serveFixture({ down: true });
    const loaded = (await loadList()) as { error: { message: string } };
    expect(loaded.error.message).toContain('the items service did not answer');
  });
});

describe('the detail page loads', () => {
  test('the item for its [id] param', async () => {
    const calls = serveFixture();
    expect(await loadItem('1')).toEqual({ item: recorded.item.body });
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items/1']);
  });

  test("the recorded 404's envelope for an unknown id", async () => {
    serveFixture();
    expect(await loadItem('999')).toEqual({ error: (recorded.not_found.body as { error: unknown }).error });
  });
});

describe('the server client', () => {
  test('calls GOLDEN_API_URL, read per request', async () => {
    process.env.GOLDEN_API_URL = 'http://items.internal:8080';
    const seen: string[] = [];
    jest.spyOn(globalThis, 'fetch').mockImplementation((async (url: string) => {
      seen.push(url);
      return new Response(JSON.stringify({ items: [], limit: 20, offset: 0 }), { status: 200 });
    }) as typeof fetch);
    const { serverApi } = jest.requireActual('../src/lib/server-api') as typeof import('../src/lib/server-api');
    await serverApi().list();
    expect(seen).toEqual(['http://items.internal:8080/items?limit=20&offset=0']);
  });
});

describe('the /api proxy the island posts through', () => {
  const context = (request: Request, path: string) =>
    ({ request, params: { path } }) as unknown as Parameters<typeof proxy>[0];

  test('forwards the method, the path, the query and the body to GOLDEN_API_URL, and answers what it answered', async () => {
    process.env.GOLDEN_API_URL = 'http://items.internal:8080';
    const upstream = jest.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(JSON.stringify(recorded.invalid_body.body), {
        status: 422,
        headers: { 'content-type': 'application/json', 'x-request-id': 'fixture-invalid_body' },
      }),
    );
    const request = new Request('http://app.test/api/items?x=1', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: '{"name":""}',
    });
    const answer = await proxy(context(request, 'items'));
    const [url, init] = upstream.mock.calls[0] as [string, RequestInit];
    expect(url).toBe('http://items.internal:8080/items?x=1');
    expect(init.method).toBe('POST');
    expect(await new Response(init.body).text()).toBe('{"name":""}');
    expect(answer.status).toBe(422);
    expect(answer.headers.get('x-request-id')).toBe('fixture-invalid_body');
    expect(await answer.json()).toEqual(recorded.invalid_body.body);
  });

  test('without GOLDEN_API_URL it answers the v2 envelope, never a raw page', async () => {
    const answer = await proxy(context(new Request('http://app.test/api/items'), 'items'));
    expect(answer.status).toBe(503);
    expect((await answer.json()).error.code).toBe('no_backend');
  });

  test('an upstream that does not answer is a 502 envelope', async () => {
    process.env.GOLDEN_API_URL = 'http://items.internal:8080';
    jest.spyOn(globalThis, 'fetch').mockRejectedValue(new TypeError('fetch failed'));
    const answer = await proxy(context(new Request('http://app.test/api/items'), 'items'));
    expect(answer.status).toBe(502);
    expect((await answer.json()).error.code).toBe('unavailable');
  });
});
