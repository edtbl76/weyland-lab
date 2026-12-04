// The detail route (adapted v2): the loader reads the :id param on the server; the component renders the item and its
// tags, or the v2 envelope. B269.
import { Link, useLoaderData } from 'react-router';
import { ApiError, type ErrorBody, type Item } from '../../contract/api';
import { ErrorPanel } from '../components/ErrorPanel';
import { serverApi } from '../lib/server-api';

export async function loader({ params }: { params: { id?: string } }): Promise<{ item: Item } | { error: ErrorBody }> {
  try {
    return { item: await serverApi().get(params.id ?? '') };
  } catch (e) {
    return { error: e instanceof ApiError ? e.body : { code: 'unexpected', message: String(e), request_id: '' } };
  }
}

export function HydrateFallback() {
  return (
    <main>
      <p role="status">Loading item…</p>
    </main>
  );
}

export default function ItemRoute() {
  const loaded = useLoaderData<typeof loader>();
  return (
    <main>
      <p>
        <Link to="/items">All items</Link>
      </p>
      {'error' in loaded && <ErrorPanel body={loaded.error} />}
      {'item' in loaded && (
        <article data-testid={`item-${loaded.item.id}`}>
          <h1>{loaded.item.name}</h1>
          {loaded.item.tags.length > 0 ? (
            <ul aria-label="Tags">
              {loaded.item.tags.map((tag) => (
                <li key={tag}>{tag}</li>
              ))}
            </ul>
          ) : (
            <p>No tags.</p>
          )}
        </article>
      )}
    </main>
  );
}
