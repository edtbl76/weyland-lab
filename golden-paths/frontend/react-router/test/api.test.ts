/**
 * @jest-environment node
 */
// The server's client and the shared client's failure shapes (B269).
import { ApiError, itemsApi, type Fetch } from '../contract/api';
import { serverApi } from '../app/lib/server-api';

afterEach(() => {
  delete process.env.GOLDEN_API_URL;
  jest.restoreAllMocks();
});

test('the server calls GOLDEN_API_URL, read per request', async () => {
  process.env.GOLDEN_API_URL = 'http://items.internal:8080';
  const seen: { url: string; cache?: string }[] = [];
  globalThis.fetch = jest.fn(async (url: string, init?: { cache?: string }) => {
    seen.push({ url, cache: init?.cache });
    return { ok: true, status: 200, json: async () => ({ items: [], limit: 20, offset: 0 }) };
  }) as unknown as typeof fetch;
  await serverApi().list();
  expect(seen).toEqual([{ url: 'http://items.internal:8080/items?limit=20&offset=0', cache: undefined }]);
});

test('an error answer that is not the v2 envelope (a proxy HTML 502) is still an ApiError, named by its status', async () => {
  const proxyPage: Fetch = async () => ({ ok: false, status: 502, json: async () => Promise.reject(new SyntaxError('html')) });
  const err = await itemsApi('http://items.test', proxyPage).list().catch((e: unknown) => e);
  expect(err).toBeInstanceOf(ApiError);
  expect((err as ApiError).body).toEqual({ code: 'unavailable', message: 'the items service answered 502', request_id: '' });
  expect((err as ApiError).field('name')).toBeUndefined();
});

test("ApiError.field reads one field's message from a 422's fields", () => {
  const e = new ApiError(422, {
    code: 'validation_failed',
    message: 'the request is invalid',
    request_id: 'r',
    fields: [{ field: 'name', message: 'too short' }],
  });
  expect(e.field('name')).toBe('too short');
  expect(e.field('tags')).toBeUndefined();
});
