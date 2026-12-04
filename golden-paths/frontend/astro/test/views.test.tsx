/**
 * @jest-environment jsdom
 */
// Adapted deep contract v2 (B269), Astro: what the pages render (React views, rendered on the server without hydration)
// and the CLIENT path (the create form, a React island hydrated with client:load). Over the recorded CONTRACT FIXTURE
// (contract/items.json, recorded from the python/fastapi reference).
import '@testing-library/jest-dom';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ApiError, itemsApi, type Fetch } from '../contract/api';
import { fixtureFetch, gate, recorded } from '../contract/fixture';
import { browserApi, browserNavigate, CreateItemForm } from '../src/components/CreateItemForm';
import { ItemsView } from '../src/components/ItemsView';
import { ItemView } from '../src/components/ItemView';

const envelope = (name: string) => (recorded[name].body as { error: never }).error;

describe('the list page', () => {
  test('renders the recorded items as links to their detail page', () => {
    render(<ItemsView loaded={{ page: recorded.list.body as never }} />);
    expect(screen.getByRole('link', { name: 'widget' })).toHaveAttribute('href', '/items/1');
    expect(screen.getByRole('link', { name: 'gadget' })).toHaveAttribute('href', '/items/2');
  });

  test('renders the empty state for the recorded empty list', () => {
    render(<ItemsView loaded={{ page: recorded.list_empty.body as never }} />);
    expect(screen.getByText('No items yet.')).toBeInTheDocument();
  });

  test('renders the error envelope: its message, code and request id', () => {
    render(<ItemsView loaded={{ error: envelope('invalid_query') }} />);
    const alert = screen.getByRole('alert');
    expect(alert).toHaveTextContent('the request is invalid');
    expect(alert).toHaveTextContent('validation_failed');
    expect(alert).toHaveTextContent('request fixture-invalid_query');
  });
});

describe('the detail page', () => {
  test('renders the recorded item with its tags', () => {
    render(<ItemView loaded={{ item: recorded.item.body as never }} />);
    expect(screen.getByRole('heading', { name: 'widget' })).toBeInTheDocument();
    expect(screen.getByRole('list', { name: 'Tags' })).toHaveTextContent('bluesmall');
    expect(screen.getByRole('link', { name: 'All items' })).toHaveAttribute('href', '/items');
  });

  test("renders the recorded 404's envelope", () => {
    render(<ItemView loaded={{ error: envelope('not_found') }} />);
    expect(screen.getByRole('alert')).toHaveTextContent('item 999 not found');
  });
});

describe('the create form island', () => {
  function island(options: Parameters<typeof fixtureFetch>[0] = {}) {
    const fetchFn = fixtureFetch(options);
    const navigate = jest.fn();
    render(<CreateItemForm api={itemsApi('/api', fetchFn)} navigate={navigate} />);
    return { fetchFn, navigate };
  }

  test("shows the recorded 422's field errors beside their fields", async () => {
    island();
    await userEvent.click(screen.getByRole('button', { name: 'Create item' }));
    const fields = envelope('invalid_body') as unknown as { fields: { field: string; message: string }[] };
    for (const f of fields.fields) expect(await screen.findByText(f.message)).toHaveClass('field-error');
    expect(screen.getByLabelText('Name')).toHaveAttribute('aria-invalid', 'true');
    expect(screen.getByRole('alert')).toHaveTextContent('the request is invalid');
  });

  test('shows its loading state while the create is in flight, then opens the created item', async () => {
    const { hold, release } = gate();
    const { fetchFn, navigate } = island({ hold });
    await userEvent.type(screen.getByLabelText('Name'), 'widget');
    await userEvent.type(screen.getByLabelText('Tags (comma-separated)'), 'blue, small,');
    await userEvent.click(screen.getByRole('button', { name: 'Create item' }));
    expect(screen.getByRole('button', { name: 'Saving…' })).toBeDisabled();
    release();
    await waitFor(() => expect(navigate).toHaveBeenCalledWith('/items/1'));
    expect(JSON.parse(fetchFn.calls[0].body ?? '{}')).toEqual({ name: 'widget', tags: ['blue', 'small'] });
    expect(fetchFn.calls[0].url).toBe('/api/items');
  });

  test('a service that does not answer leaves the form with the error shown', async () => {
    island({ down: true });
    await userEvent.type(screen.getByLabelText('Name'), 'widget');
    await userEvent.click(screen.getByRole('button', { name: 'Create item' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('the items service did not answer');
    expect(screen.getByRole('button', { name: 'Create item' })).toBeEnabled();
  });
});

describe("the island's browser defaults", () => {
  afterEach(() => jest.restoreAllMocks());

  test('call the same origin\'s /api proxy', async () => {
    const seen: string[] = [];
    globalThis.fetch = jest.fn(async (url: string) => {
      seen.push(url);
      return { ok: true, status: 200, json: async () => recorded.item.body };
    }) as unknown as typeof fetch;
    await browserApi().get(1);
    expect(seen).toEqual(['/api/items/1']);
  });

  test('open an item with a full page load', () => {
    const assign = jest.fn();
    const original = window.location;
    Object.defineProperty(window, 'location', { configurable: true, value: { ...original, assign } });
    browserNavigate('/items/1');
    Object.defineProperty(window, 'location', { configurable: true, value: original });
    expect(assign).toHaveBeenCalledWith('/items/1');
  });

  test('an error answer that is not the v2 envelope (a proxy HTML 502) is still an ApiError', async () => {
    const proxyPage: Fetch = async () => ({ ok: false, status: 502, json: async () => Promise.reject(new SyntaxError('html')) });
    const err = await itemsApi('/api', proxyPage).list().catch((e: unknown) => e);
    expect(err).toBeInstanceOf(ApiError);
    expect((err as ApiError).body.message).toBe('the items service answered 502');
  });
});
