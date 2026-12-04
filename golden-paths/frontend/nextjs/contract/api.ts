// GENERATED from golden-paths-shared/frontend/contract/api.ts by scripts/sync-golden-shared.sh: edit the source, not this copy.
// The deep contract's /items, as a frontend calls it (B269): the types, the error envelope, and a client over an
// injected fetch. Framework-free, so every frontend's idiom (hooks, stores, signals, loaders) wraps the same calls, and
// the tests hand it the contract fixture instead of a network.
//
// The browser calls its own origin (`/api/...`); the frontend's server proxies that to GOLDEN_API_URL. Server-side
// rendering calls GOLDEN_API_URL directly.

export type Item = { id: number; name: string; tags: string[] };
export type ItemPage = { items: Item[]; limit: number; offset: number };
export type FieldError = { field: string; message: string };
export type ErrorBody = { code: string; message: string; request_id: string; fields?: FieldError[] };
export type ErrorEnvelope = { error: ErrorBody };

/** The v2 error envelope (C3) as an exception. A network failure or a non-envelope answer is one too, so a page
 *  renders every failure the same way. */
export class ApiError extends Error {
  readonly status: number;
  readonly body: ErrorBody;
  constructor(status: number, body: ErrorBody) {
    super(body.message);
    this.name = 'ApiError';
    this.status = status;
    this.body = body;
  }
  /** The message for one field (a 422's fields), or undefined. */
  field(name: string): string | undefined {
    return this.body.fields?.find((f) => f.field === name)?.message;
  }
}

/** The part of fetch the client uses, so a test can hand it the contract fixture. */
export type Fetch = (
  url: string,
  init?: { method?: string; headers?: Record<string, string>; body?: string },
) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;

function isEnvelope(value: unknown): value is ErrorEnvelope {
  const error = (value as ErrorEnvelope | null)?.error;
  return typeof error?.code === 'string' && typeof error.message === 'string';
}

async function call<T>(fetchFn: Fetch, url: string, init?: Parameters<Fetch>[1]): Promise<T> {
  let res: Awaited<ReturnType<Fetch>>;
  try {
    res = await fetchFn(url, init);
  } catch (e) {
    throw new ApiError(0, { code: 'unavailable', message: `the items service did not answer (${String(e)})`, request_id: '' });
  }
  const body: unknown = await res.json().catch(() => undefined);
  if (res.ok) return body as T;
  if (isEnvelope(body)) throw new ApiError(res.status, body.error);
  throw new ApiError(res.status, { code: 'unavailable', message: `the items service answered ${res.status}`, request_id: '' });
}

/** The /items client. base: '/api' in the browser, GOLDEN_API_URL on a server. */
export function itemsApi(base: string, fetchFn: Fetch) {
  return {
    list: (limit = 20, offset = 0) => call<ItemPage>(fetchFn, `${base}/items?limit=${limit}&offset=${offset}`),
    get: (id: number | string) => call<Item>(fetchFn, `${base}/items/${encodeURIComponent(String(id))}`),
    create: (name: string, tags: string[]) =>
      call<Item>(fetchFn, `${base}/items`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ name, tags }),
      }),
  };
}

export type ItemsApi = ReturnType<typeof itemsApi>;

/** "a, b ,c" -> ["a", "b", "c"]: the form's one tags field. */
export function parseTags(text: string): string[] {
  return text
    .split(',')
    .map((t) => t.trim())
    .filter((t) => t !== '');
}
