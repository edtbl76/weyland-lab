/**
 * @jest-environment node
 */
// Adapted deep contract v2 (B269), React Router framework mode: the SERVER path. The loaders and the action run on the
// server and call the deep-contract service at GOLDEN_API_URL; here they call the recorded CONTRACT FIXTURE
// (contract/items.json, recorded from the python/fastapi reference) instead. The fixture stands in for the backend: it
// tests the frontend's calls, never the backend.
import { fixtureFetch, recorded, type FixtureOptions } from '../contract/fixture';
import { action as createAction, loader as listLoader } from '../app/routes/items._index';
import { loader as itemLoader } from '../app/routes/items.$id';

let mockFixture = fixtureFetch();
jest.mock('../app/lib/server-api', () => ({
  serverApi: () =>
    (jest.requireActual('../contract/api') as typeof import('../contract/api')).itemsApi('http://items.test', mockFixture),
}));
function serveFixture(options: FixtureOptions = {}) {
  mockFixture = fixtureFetch(options);
  return mockFixture;
}

// The loader and action arguments React Router passes (only what these use).
const args = (request: Request, params: Record<string, string> = {}) =>
  ({ request, params, context: {} }) as unknown as Parameters<typeof listLoader>[0];

describe('the list loader', () => {
  test('returns the recorded page of items', async () => {
    const calls = serveFixture();
    const result = await listLoader(args(new Request('http://app.test/items')));
    expect(result).toEqual({ page: recorded.list.body });
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items?limit=20&offset=0']);
  });

  test('returns the error envelope as data, so the page renders it', async () => {
    serveFixture({ failList: 'invalid_query' });
    const result = await listLoader(args(new Request('http://app.test/items')));
    expect(result).toEqual({ error: (recorded.invalid_query.body as { error: unknown }).error });
  });
});

describe('the item loader', () => {
  test('reads the :id param and returns the recorded item', async () => {
    const calls = serveFixture();
    expect(await itemLoader(args(new Request('http://app.test/items/1'), { id: '1' }))).toEqual({ item: recorded.item.body });
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items/1']);
  });

  test("returns the recorded 404's envelope as data", async () => {
    serveFixture();
    const result = await itemLoader(args(new Request('http://app.test/items/999'), { id: '999' }));
    expect(result).toEqual({ error: (recorded.not_found.body as { error: unknown }).error });
  });
});

describe('the create action', () => {
  function post(name: string, tags = '') {
    const body = new URLSearchParams({ name, tags });
    return new Request('http://app.test/items', { method: 'POST', body });
  }

  test("returns the recorded 422's field errors with the 422 status", async () => {
    serveFixture();
    const result = (await createAction(args(post('')))) as { data: { error: { fields: unknown } }; init: { status: number } };
    expect(result.init.status).toBe(422);
    expect(result.data.error.fields).toEqual((recorded.invalid_body.body as { error: { fields: unknown } }).error.fields);
  });

  test('sends the name and parsed tags, then redirects to the created item', async () => {
    const calls = serveFixture();
    const result = (await createAction(args(post('widget', 'blue, small,')))) as Response;
    expect(result.status).toBe(302);
    expect(result.headers.get('Location')).toBe('/items/1');
    expect(JSON.parse(calls.calls[0].body ?? '{}')).toEqual({ name: 'widget', tags: ['blue', 'small'] });
  });

  test('a service that does not answer is returned as an error, never thrown at the page', async () => {
    serveFixture({ down: true });
    const result = (await createAction(args(post('widget')))) as { data: { error: { message: string } }; init: { status: number } };
    expect(result.init.status).toBe(502);
    expect(result.data.error.message).toContain('the items service did not answer');
  });
});
