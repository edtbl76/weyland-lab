// Adapted deep contract v2 (B269): the routes, the form's field errors, and the loading, empty and error states, over
// the recorded CONTRACT FIXTURE (contract/items.json, recorded from the python/fastapi reference). The fixture stands
// in for the backend: it tests the frontend's calls, never the backend.
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { itemsApi } from '../contract/api';
import { fixtureFetch, gate, recorded, type FixtureOptions } from '../contract/fixture';
import { ApiProvider } from '../src/api-context';
import { App } from '../src/App';

function renderAt(path: string, options: FixtureOptions = {}) {
  const fetchFn = fixtureFetch(options);
  render(
    <MemoryRouter initialEntries={[path]}>
      <ApiProvider api={itemsApi('/api', fetchFn)}>
        <App />
      </ApiProvider>
    </MemoryRouter>,
  );
  return fetchFn;
}

describe('the list route', () => {
  test('shows a loading state, then the recorded items as links', async () => {
    const { hold, release } = gate();
    renderAt('/items', { hold });
    expect(screen.getByRole('status')).toHaveTextContent('Loading items');
    release();
    expect(await screen.findByRole('link', { name: 'widget' })).toHaveAttribute('href', '/items/1');
    expect(screen.getByRole('link', { name: 'gadget' })).toHaveAttribute('href', '/items/2');
    expect(screen.queryByRole('status')).toBeNull();
  });

  test('shows the empty state for the recorded empty list', async () => {
    renderAt('/items', { empty: true });
    expect(await screen.findByText('No items yet.')).toBeInTheDocument();
  });

  test('renders the error envelope: its message, code and request id', async () => {
    renderAt('/items', { failList: 'invalid_query' });
    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent('the request is invalid');
    expect(alert).toHaveTextContent('validation_failed');
    expect(alert).toHaveTextContent('request fixture-invalid_query');
  });

  test('a service that does not answer is an error state too, never a blank page', async () => {
    renderAt('/items', { down: true });
    expect(await screen.findByRole('alert')).toHaveTextContent('the items service did not answer');
  });
});

describe('the detail route', () => {
  test('reads its :id param and renders the recorded item with its tags', async () => {
    const fetchFn = renderAt('/items/1');
    expect(await screen.findByRole('heading', { name: 'widget' })).toBeInTheDocument();
    expect(screen.getByRole('list', { name: 'Tags' })).toHaveTextContent('bluesmall');
    expect(fetchFn.calls.map((c) => c.url)).toEqual(['/api/items/1']);
  });

  test("renders the recorded 404's envelope for an unknown id", async () => {
    renderAt('/items/999');
    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent('item 999 not found');
    expect(alert).toHaveTextContent('request fixture-not_found');
  });

  test('following an item link opens its detail route', async () => {
    renderAt('/items');
    await userEvent.click(await screen.findByRole('link', { name: 'widget' }));
    expect(await screen.findByRole('heading', { name: 'widget' })).toBeInTheDocument();
  });

  test('an unknown route is the not-found page', () => {
    renderAt('/nowhere');
    expect(screen.getByRole('heading', { name: 'Not found' })).toBeInTheDocument();
  });
});

describe('the create form', () => {
  test("shows the recorded 422's field errors beside their fields", async () => {
    renderAt('/items');
    await userEvent.click(await screen.findByRole('button', { name: 'Create item' }));
    const fields = (recorded.invalid_body.body as { error: { fields: { field: string; message: string }[] } }).error.fields;
    for (const f of fields) expect(await screen.findByText(f.message)).toHaveClass('field-error');
    expect(screen.getByLabelText('Name')).toHaveAttribute('aria-invalid', 'true');
    expect(screen.getByRole('alert')).toHaveTextContent('the request is invalid');
  });

  test('sends the name and the parsed tags, then opens the created item', async () => {
    const fetchFn = renderAt('/items');
    await userEvent.type(await screen.findByLabelText('Name'), 'widget');
    await userEvent.type(screen.getByLabelText('Tags (comma-separated)'), 'blue, small,');
    await userEvent.click(screen.getByRole('button', { name: 'Create item' }));
    expect(await screen.findByRole('heading', { name: 'widget' })).toBeInTheDocument();
    const post = fetchFn.calls.find((c) => c.method === 'POST');
    expect(JSON.parse(post?.body ?? '{}')).toEqual({ name: 'widget', tags: ['blue', 'small'] });
  });

  test('a service that does not answer leaves the form with the error shown', async () => {
    renderAt('/items', { down: true });
    await userEvent.type(await screen.findByLabelText('Name'), 'widget');
    await userEvent.click(screen.getByRole('button', { name: 'Create item' }));
    await waitFor(() => expect(screen.getAllByRole('alert')).toHaveLength(2));
    expect(screen.getByRole('button', { name: 'Create item' })).toBeEnabled();
  });
});
