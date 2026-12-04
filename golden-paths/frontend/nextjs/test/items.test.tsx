// Adapted deep contract v2 (B269), Next.js App Router: the SERVER path (the async server components and the server
// action, which fetch from GOLDEN_API_URL) and the CLIENT path (the create form's useActionState), over the recorded
// CONTRACT FIXTURE (contract/items.json, recorded from the python/fastapi reference). The fixture stands in for the
// backend: it tests the frontend's calls, never the backend.
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { fixtureFetch, recorded, type FixtureOptions } from '../contract/fixture';
import ItemsLoading from '../app/items/loading';
import ItemsPage from '../app/items/page';
import ItemPage from '../app/items/[id]/page';
import NotFound from '../app/not-found';
import { createItem, type CreateState } from '../app/items/actions';
import { CreateItemForm } from '../components/CreateItemForm';

// The server's client, over the fixture instead of GOLDEN_API_URL. (jest.mock is hoisted above the imports, so its
// factory may only use `mock`-prefixed variables and requireActual.)
let mockFixture = fixtureFetch();
jest.mock('../lib/server-api', () => ({
  serverApi: () =>
    (jest.requireActual('../contract/api') as typeof import('../contract/api')).itemsApi('http://items.test', mockFixture),
}));
function serveFixture(options: FixtureOptions = {}) {
  mockFixture = fixtureFetch(options);
  return mockFixture;
}

const noAction = async (state: CreateState) => state;

describe('the list route (server component)', () => {
  test('renders the recorded items as links to their detail route', async () => {
    const calls = serveFixture();
    render(await ItemsPage());
    expect(screen.getByRole('link', { name: 'widget' })).toHaveAttribute('href', '/items/1');
    expect(screen.getByRole('link', { name: 'gadget' })).toHaveAttribute('href', '/items/2');
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items?limit=20&offset=0']);
  });

  test('renders the empty state for the recorded empty list', async () => {
    serveFixture({ empty: true });
    render(await ItemsPage());
    expect(screen.getByText('No items yet.')).toBeInTheDocument();
  });

  test('renders the error envelope: its message, code and request id', async () => {
    serveFixture({ failList: 'invalid_query' });
    render(await ItemsPage());
    const alert = screen.getByRole('alert');
    expect(alert).toHaveTextContent('the request is invalid');
    expect(alert).toHaveTextContent('validation_failed');
    expect(alert).toHaveTextContent('request fixture-invalid_query');
  });

  test('a service that does not answer is an error state too, never a blank page', async () => {
    serveFixture({ down: true });
    render(await ItemsPage());
    expect(screen.getByRole('alert')).toHaveTextContent('the items service did not answer');
  });

  test('the loading state is the route segment loading.tsx streams first', () => {
    render(<ItemsLoading />);
    expect(screen.getByRole('status')).toHaveTextContent('Loading items');
  });
});

describe('the detail route (server component)', () => {
  test('reads its [id] param and renders the recorded item with its tags', async () => {
    const calls = serveFixture();
    render(await ItemPage({ params: Promise.resolve({ id: '1' }) }));
    expect(screen.getByRole('heading', { name: 'widget' })).toBeInTheDocument();
    expect(screen.getByRole('list', { name: 'Tags' })).toHaveTextContent('bluesmall');
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items/1']);
  });

  test("renders the recorded 404's envelope for an unknown id", async () => {
    serveFixture();
    render(await ItemPage({ params: Promise.resolve({ id: '999' }) }));
    expect(screen.getByRole('alert')).toHaveTextContent('item 999 not found');
    expect(screen.getByRole('alert')).toHaveTextContent('request fixture-not_found');
  });

  test('an unknown route is the not-found page', () => {
    render(<NotFound />);
    expect(screen.getByRole('heading', { name: 'Not found' })).toBeInTheDocument();
  });
});

describe('the create form', () => {
  function form(name: string, tags = '') {
    const data = new FormData();
    data.set('name', name);
    data.set('tags', tags);
    return data;
  }

  test("server path: the action returns the recorded 422's field errors", async () => {
    serveFixture();
    const state = await createItem({}, form(''));
    expect(state.error?.code).toBe('validation_failed');
    const fields = (recorded.invalid_body.body as { error: { fields: { field: string; message: string }[] } }).error.fields;
    expect(state.error?.fields).toEqual(fields);
  });

  test('server path: the action sends the name and parsed tags, then redirects to the created item', async () => {
    const calls = serveFixture();
    const redirected = await createItem({}, form('widget', 'blue, small,')).catch((e: { digest?: string }) => e);
    expect(String((redirected as { digest?: string }).digest)).toContain('/items/1');
    expect(JSON.parse(calls.calls[0].body ?? '{}')).toEqual({ name: 'widget', tags: ['blue', 'small'] });
  });

  test('server path: a service that does not answer is returned as an error, never thrown at the page', async () => {
    serveFixture({ down: true });
    expect((await createItem({}, form('widget'))).error?.message).toContain('the items service did not answer');
  });

  test("client path: the form shows a returned 422's field errors beside their fields", async () => {
    const error = (recorded.invalid_body.body as { error: CreateState['error'] }).error;
    render(<CreateItemForm action={async () => ({ error })} />);
    await userEvent.click(screen.getByRole('button', { name: 'Create item' }));
    for (const f of error?.fields ?? []) expect(await screen.findByText(f.message)).toHaveClass('field-error');
    expect(screen.getByLabelText('Name')).toHaveAttribute('aria-invalid', 'true');
    expect(screen.getByRole('alert')).toHaveTextContent('the request is invalid');
  });

  test('client path: a fresh form shows no errors', () => {
    render(<CreateItemForm action={noAction} />);
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.getByLabelText('Name')).toHaveAttribute('aria-invalid', 'false');
  });
});
