// The list route (adapted v2), a SERVER component: it fetches the items from GOLDEN_API_URL while rendering, so the
// HTML carries them; loading.tsx is the state Next streams first. Errors render the v2 envelope. B269.
import Link from 'next/link';
import { ApiError, type ItemPage } from '../../contract/api';
import { CreateItemForm } from '../../components/CreateItemForm';
import { ErrorPanel } from '../../components/ErrorPanel';
import { serverApi } from '../../lib/server-api';
import { createItem } from './actions';

export const dynamic = 'force-dynamic'; // per request, never prerendered at build: the backend is a runtime setting

export default async function ItemsPage() {
  let page: ItemPage | null = null;
  let error: ApiError | null = null;
  try {
    page = await serverApi().list();
  } catch (e) {
    error = e as ApiError;
  }
  return (
    <main>
      <h1>Items</h1>
      {error && <ErrorPanel body={error.body} />}
      {page && page.items.length === 0 && <p>No items yet.</p>}
      {page && page.items.length > 0 && (
        <ul>
          {page.items.map((item) => (
            <li key={item.id} data-testid={`item-${item.id}`}>
              <Link href={`/items/${item.id}`}>{item.name}</Link>
            </li>
          ))}
        </ul>
      )}
      <h2>New item</h2>
      <CreateItemForm action={createItem} />
    </main>
  );
}
