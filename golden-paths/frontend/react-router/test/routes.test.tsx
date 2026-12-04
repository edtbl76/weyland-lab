// Adapted deep contract v2 (B269), React Router framework mode: the CLIENT path. The route components, mounted with
// React Router's own createRoutesStub, render what their loaders return: the recorded CONTRACT FIXTURE's answers
// (contract/items.json, recorded from the python/fastapi reference), including the loading state and the error
// envelope. The form's field errors are rendered from the action's own 422 result.
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { createRoutesStub } from 'react-router';
import { gate, recorded } from '../contract/fixture';
import { CreateItemForm } from '../app/components/CreateItemForm';
import NotFound from '../app/routes/$';
import ItemsRoute, { HydrateFallback as ItemsLoading } from '../app/routes/items._index';
import ItemRoute, { HydrateFallback as ItemLoading } from '../app/routes/items.$id';

const body = (name: string) => recorded[name].body as never;
const envelope = (name: string) => (recorded[name].body as { error: never }).error;

function renderAt(path: string, list: () => unknown, item: () => unknown = () => ({ item: body('item') })) {
  const Stub = createRoutesStub([
    { path: '/items', Component: ItemsRoute, loader: list, HydrateFallback: ItemsLoading },
    { path: '/items/:id', Component: ItemRoute, loader: item, HydrateFallback: ItemLoading },
  ]);
  render(<Stub initialEntries={[path]} />);
}

describe('the list route', () => {
  test('shows the loading state while its loader runs, then the recorded items as links', async () => {
    const { hold, release } = gate();
    renderAt('/items', async () => {
      await hold;
      return { page: body('list') };
    });
    expect(await screen.findByRole('status')).toHaveTextContent('Loading items');
    release();
    expect(await screen.findByRole('link', { name: 'widget' })).toHaveAttribute('href', '/items/1');
    expect(screen.getByRole('link', { name: 'gadget' })).toHaveAttribute('href', '/items/2');
  });

  test('shows the empty state for the recorded empty list', async () => {
    renderAt('/items', () => ({ page: body('list_empty') }));
    expect(await screen.findByText('No items yet.')).toBeInTheDocument();
  });

  test('renders the error envelope: its message, code and request id', async () => {
    renderAt('/items', () => ({ error: envelope('invalid_query') }));
    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent('the request is invalid');
    expect(alert).toHaveTextContent('validation_failed');
    expect(alert).toHaveTextContent('request fixture-invalid_query');
  });
});

describe('the detail route', () => {
  test('renders the recorded item with its tags', async () => {
    renderAt('/items/1', () => ({ page: body('list') }));
    expect(await screen.findByRole('heading', { name: 'widget' })).toBeInTheDocument();
    expect(screen.getByRole('list', { name: 'Tags' })).toHaveTextContent('bluesmall');
  });

  test("renders the recorded 404's envelope", async () => {
    renderAt('/items/999', () => ({ page: body('list') }), () => ({ error: envelope('not_found') }));
    expect(await screen.findByRole('alert')).toHaveTextContent('item 999 not found');
  });

  test('following an item link opens its detail route', async () => {
    renderAt('/items', () => ({ page: body('list') }));
    await userEvent.click(await screen.findByRole('link', { name: 'widget' }));
    expect(await screen.findByRole('heading', { name: 'widget' })).toBeInTheDocument();
  });

  test('an unknown route is the not-found page', async () => {
    const Stub = createRoutesStub([{ path: '*', Component: NotFound }]);
    render(<Stub initialEntries={['/nowhere']} />);
    expect(await screen.findByRole('heading', { name: 'Not found' })).toBeInTheDocument();
  });
});

describe('the create form', () => {
  // <Form> needs a router, so the form is mounted in one
  function renderForm(props: Parameters<typeof CreateItemForm>[0]) {
    const Stub = createRoutesStub([{ path: '/', Component: () => <CreateItemForm {...props} /> }]);
    render(<Stub initialEntries={['/']} />);
  }

  test("shows the action's 422 field errors beside their fields", async () => {
    const error = envelope('invalid_body') as { fields: { field: string; message: string }[] };
    renderForm({ error: error as never, pending: false });
    for (const f of error.fields) expect(await screen.findByText(f.message)).toHaveClass('field-error');
    expect(screen.getByLabelText('Name')).toHaveAttribute('aria-invalid', 'true');
    expect(screen.getByRole('alert')).toHaveTextContent('the request is invalid');
  });

  test('a fresh form shows no errors', async () => {
    renderForm({ pending: false });
    expect(await screen.findByRole('button', { name: 'Create item' })).toBeEnabled();
    expect(screen.queryByRole('alert')).toBeNull();
  });

  test('a pending form cannot submit twice', async () => {
    renderForm({ pending: true });
    expect(await screen.findByRole('button', { name: 'Saving…' })).toBeDisabled();
  });
});
