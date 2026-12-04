// The list route (adapted v2), React Router framework mode: the loader fetches the items on the server (so the HTML
// carries them), the action creates one (redirecting to it, or returning a 422's field errors as data), and the
// component renders the loader's page or its v2 envelope. HydrateFallback is the loading state. B269.
import { data, Link, redirect, useActionData, useLoaderData, useNavigation } from 'react-router';
import { ApiError, parseTags, type ErrorBody, type ItemPage } from '../../contract/api';
import { CreateItemForm } from '../components/CreateItemForm';
import { ErrorPanel } from '../components/ErrorPanel';
import { serverApi } from '../lib/server-api';

function bodyOf(e: unknown): ErrorBody {
  return e instanceof ApiError ? e.body : { code: 'unexpected', message: String(e), request_id: '' };
}

export async function loader(): Promise<{ page: ItemPage } | { error: ErrorBody }> {
  try {
    return { page: await serverApi().list() };
  } catch (e) {
    return { error: bodyOf(e) };
  }
}

export async function action({ request }: { request: Request }) {
  const form = await request.formData();
  try {
    const item = await serverApi().create(String(form.get('name') ?? ''), parseTags(String(form.get('tags') ?? '')));
    return redirect(`/items/${item.id}`);
  } catch (e) {
    // the backend's status (a 422), or 502 when it did not answer at all
    return data({ error: bodyOf(e) }, { status: e instanceof ApiError && e.status > 0 ? e.status : 502 });
  }
}

export function HydrateFallback() {
  return (
    <main>
      <h1>Items</h1>
      <p role="status">Loading items…</p>
    </main>
  );
}

export default function ItemsRoute() {
  const loaded = useLoaderData<typeof loader>();
  const result = useActionData<typeof action>();
  const navigation = useNavigation();
  return (
    <main>
      <h1>Items</h1>
      {'error' in loaded && <ErrorPanel body={loaded.error} />}
      {'page' in loaded && loaded.page.items.length === 0 && <p>No items yet.</p>}
      {'page' in loaded && loaded.page.items.length > 0 && (
        <ul>
          {loaded.page.items.map((item) => (
            <li key={item.id} data-testid={`item-${item.id}`}>
              <Link to={`/items/${item.id}`}>{item.name}</Link>
            </li>
          ))}
        </ul>
      )}
      <h2>New item</h2>
      <CreateItemForm error={result?.error} pending={navigation.state === 'submitting'} />
    </main>
  );
}
