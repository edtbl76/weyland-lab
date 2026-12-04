// The detail route (adapted v2), a SERVER component: its [id] param, the item and its tags, or the v2 envelope. B269.
import Link from 'next/link';
import { ApiError, type Item } from '../../../contract/api';
import { ErrorPanel } from '../../../components/ErrorPanel';
import { serverApi } from '../../../lib/server-api';

export const dynamic = 'force-dynamic';

export default async function ItemPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  let item: Item | null = null;
  let error: ApiError | null = null;
  try {
    item = await serverApi().get(id);
  } catch (e) {
    error = e as ApiError;
  }
  return (
    <main>
      <p>
        <Link href="/items">All items</Link>
      </p>
      {error && <ErrorPanel body={error.body} />}
      {item && (
        <article data-testid={`item-${item.id}`}>
          <h1>{item.name}</h1>
          {item.tags.length > 0 ? (
            <ul aria-label="Tags">
              {item.tags.map((tag) => (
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
