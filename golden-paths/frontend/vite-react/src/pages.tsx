// The routes' pages (adapted v2): the list with its loading, empty and error states and the create form, and the
// detail route with its :id param. B269.
import { Link, useParams } from 'react-router';
import { CreateItemForm } from './CreateItemForm';
import { ErrorPanel } from './ErrorPanel';
import { Hello } from './Hello';
import { useItem, useItems } from './hooks';

export function HomePage() {
  return (
    <>
      <Hello />
      <p>
        <Link to="/items">Items</Link>
      </p>
    </>
  );
}

export function ItemsPage() {
  const items = useItems();
  return (
    <>
      <h1>Items</h1>
      {items.state === 'loading' && <p role="status">Loading items…</p>}
      {items.state === 'error' && <ErrorPanel error={items.error} />}
      {items.state === 'ready' && items.data.items.length === 0 && <p>No items yet.</p>}
      {items.state === 'ready' && items.data.items.length > 0 && (
        <ul>
          {items.data.items.map((item) => (
            <li key={item.id} data-testid={`item-${item.id}`}>
              <Link to={`/items/${item.id}`}>{item.name}</Link>
            </li>
          ))}
        </ul>
      )}
      <h2>New item</h2>
      <CreateItemForm />
    </>
  );
}

export function ItemPage() {
  const { id = '' } = useParams();
  const item = useItem(id);
  return (
    <>
      <p>
        <Link to="/items">All items</Link>
      </p>
      {item.state === 'loading' && <p role="status">Loading item…</p>}
      {item.state === 'error' && <ErrorPanel error={item.error} />}
      {item.state === 'ready' && (
        <article data-testid={`item-${item.data.id}`}>
          <h1>{item.data.name}</h1>
          {item.data.tags.length > 0 ? (
            <ul aria-label="Tags">
              {item.data.tags.map((tag) => (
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

export function NotFoundPage() {
  return (
    <>
      <h1>Not found</h1>
      <p>
        <Link to="/">Home</Link>
      </p>
    </>
  );
}
