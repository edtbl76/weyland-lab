// The detail page's content (adapted v2): the item and its tags, or the v2 envelope. Rendered on the server. B269.
import type { ItemLoaded } from '../lib/items';
import { ErrorPanel } from './ErrorPanel';

export function ItemView({ loaded }: { loaded: ItemLoaded }) {
  return (
    <>
      <p>
        <a href="/items">All items</a>
      </p>
      {'error' in loaded ? (
        <ErrorPanel body={loaded.error} />
      ) : (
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
    </>
  );
}
