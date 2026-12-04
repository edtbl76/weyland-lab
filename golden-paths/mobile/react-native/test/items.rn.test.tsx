// Adapted deep contract v2 (B270), React Native: the screens, the form's field errors, and the loading, empty and
// error states, over the recorded CONTRACT FIXTURE (contract/items.json, recorded from the python/fastapi reference).
// Component level only: no emulator runs in CI, and no device test is claimed. The fixture stands in for the backend.
import { fireEvent, render, screen, waitFor } from '@testing-library/react-native';
import { itemsApi } from '../contract/api';
import { fixtureFetch, gate, recorded, type FixtureOptions } from '../contract/fixture';
import { ItemsNavigator } from '../src/navigation';

function renderAt(screenName: 'Items' | 'Item', options: FixtureOptions = {}, params?: { id: string }) {
  const fetchFn = fixtureFetch(options);
  render(<ItemsNavigator api={itemsApi('http://items.test', fetchFn)} initialRoute={screenName} initialParams={params} />);
  return fetchFn;
}

describe('the list screen', () => {
  test('shows a loading state, then the recorded items', async () => {
    const { hold, release } = gate();
    renderAt('Items', { hold });
    expect(screen.getByText('Loading items…')).toBeTruthy();
    release();
    expect(await screen.findByText('widget')).toBeTruthy();
    expect(screen.getByText('gadget')).toBeTruthy();
    expect(screen.queryByText('Loading items…')).toBeNull();
  });

  test('shows the empty state for the recorded empty list', async () => {
    renderAt('Items', { empty: true });
    expect(await screen.findByText('No items yet.')).toBeTruthy();
  });

  test('renders the error envelope: its message, code and request id', async () => {
    renderAt('Items', { failList: 'invalid_query' });
    expect(await screen.findByText('the request is invalid')).toBeTruthy();
    expect(screen.getByText('validation_failed · request fixture-invalid_query')).toBeTruthy();
  });

  test('a service that does not answer is an error state too, never a blank screen', async () => {
    renderAt('Items', { down: true });
    expect(await screen.findByText(/the items service did not answer/)).toBeTruthy();
  });
});

describe('the detail screen', () => {
  test('reads its id param and renders the recorded item with its tags', async () => {
    const calls = renderAt('Item', {}, { id: '1' });
    expect(await screen.findByText('widget')).toBeTruthy();
    expect(screen.getByText('blue')).toBeTruthy();
    expect(screen.getByText('small')).toBeTruthy();
    expect(calls.calls.map((c) => c.url)).toEqual(['http://items.test/items/1']);
  });

  test("renders the recorded 404's envelope for an unknown id", async () => {
    renderAt('Item', {}, { id: '999' });
    expect(await screen.findByText('item 999 not found')).toBeTruthy();
  });

  test('tapping an item navigates to its detail screen', async () => {
    const calls = renderAt('Items');
    fireEvent.press(await screen.findByText('widget'));
    expect(await screen.findByText('blue')).toBeTruthy();
    expect(calls.calls.map((c) => c.url)).toContain('http://items.test/items/1');
  });
});

describe('the create form', () => {
  test("shows the recorded 422's field errors beside their fields", async () => {
    renderAt('Items');
    fireEvent.press(await screen.findByText('Create item'));
    const fields = (recorded.invalid_body.body as { error: { fields: { field: string; message: string }[] } }).error.fields;
    for (const f of fields) expect(await screen.findByText(f.message)).toBeTruthy();
    expect(screen.getByTestId('name-error')).toBeTruthy(); // React Native has no 'invalid' accessibility state
  });

  test('sends the name and parsed tags, then navigates to the created item', async () => {
    const calls = renderAt('Items');
    fireEvent.changeText(await screen.findByLabelText('Name'), 'widget');
    fireEvent.changeText(screen.getByLabelText('Tags (comma-separated)'), 'blue, small,');
    fireEvent.press(screen.getByText('Create item'));
    expect(await screen.findByText('blue')).toBeTruthy();
    const post = calls.calls.find((c) => c.method === 'POST');
    expect(JSON.parse(post?.body ?? '{}')).toEqual({ name: 'widget', tags: ['blue', 'small'] });
  });

  test('a service that does not answer leaves the form with the error shown', async () => {
    renderAt('Items', { down: true });
    fireEvent.changeText(await screen.findByLabelText('Name'), 'widget');
    fireEvent.press(screen.getByText('Create item'));
    await waitFor(() => expect(screen.getAllByText(/the items service did not answer/).length).toBe(2));
    expect(screen.getByText('Create item')).toBeTruthy();
  });
});
