// The list page's content (adapted v2): the items as links, the empty state, or the v2 envelope. Rendered on the server
// (no client directive, so no JavaScript ships for it). B269.
import type { ListLoaded } from '../lib/items';
import { ErrorPanel } from './ErrorPanel';

export function ItemsView({ loaded }: { loaded: ListLoaded }) {
  if ('error' in loaded) return <ErrorPanel body={loaded.error} />;
  if (loaded.page.items.length === 0) return <p>No items yet.</p>;
  return (
    <ul>
      {loaded.page.items.map((item) => (
        <li key={item.id} data-testid={`item-${item.id}`}>
          <a href={`/items/${item.id}`}>{item.name}</a>
        </li>
      ))}
    </ul>
  );
}
