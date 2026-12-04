// The /api proxy (B269): the create-form island calls its own origin, `/api/items`, and this endpoint forwards it to the
// deep-contract service at GOLDEN_API_URL (`/items`). A missing or unreachable backend answers the v2 envelope.
import type { APIRoute } from 'astro';

const envelope = (status: number, code: string, message: string) =>
  Response.json({ error: { code, message, request_id: '' } }, { status });

export const ALL: APIRoute = async ({ request, params }) => {
  const base = process.env.GOLDEN_API_URL ?? '';
  if (!base) return envelope(503, 'no_backend', 'GOLDEN_API_URL is not set: this frontend has no items service to call');
  const url = new URL(request.url);
  const headers: Record<string, string> = {};
  for (const name of ['content-type', 'x-request-id', 'accept']) {
    const value = request.headers.get(name);
    if (value) headers[name] = value;
  }
  try {
    const answer = await fetch(`${base.replace(/\/$/, '')}/${params.path ?? ''}${url.search}`, {
      method: request.method,
      headers,
      body: request.method === 'GET' || request.method === 'HEAD' ? undefined : await request.text(),
    });
    const out = new Headers();
    for (const name of ['content-type', 'x-request-id']) {
      const value = answer.headers.get(name);
      if (value) out.set(name, value);
    }
    return new Response(await answer.arrayBuffer(), { status: answer.status, headers: out });
  } catch (e) {
    return envelope(502, 'unavailable', `the items service did not answer (${(e as Error).message})`);
  }
};
