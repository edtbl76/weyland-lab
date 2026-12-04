// The real App wiring (B270): Home's greeting, its Items button, and the App's own client calling
// EXPO_PUBLIC_API_URL's /items; plus the shared client's failure shapes and the provider seam.
import { fireEvent, render, screen } from '@testing-library/react-native';
import { ApiError, itemsApi, type Fetch } from '../contract/api';
import { recorded } from '../contract/fixture';
import App from '../App';
import { useApi } from '../src/api-context';

afterEach(() => jest.restoreAllMocks());

test('the App opens on Home, and its Items button lists the items through its own client', async () => {
  const urls: string[] = [];
  globalThis.fetch = jest.fn(async (url: string) => {
    urls.push(url);
    return { ok: true, status: 200, json: async () => recorded.list.body };
  }) as unknown as typeof fetch;
  render(<App />);
  expect(screen.getByText('hello, weyland')).toBeTruthy();
  fireEvent.press(screen.getByText('Items'));
  expect(await screen.findByText('widget')).toBeTruthy();
  expect(urls).toEqual(['/items?limit=20&offset=0']); // EXPO_PUBLIC_API_URL is unset under jest
});

test('an error answer that is not the v2 envelope (a proxy HTML 502) is still an ApiError', async () => {
  const proxyPage: Fetch = async () => ({ ok: false, status: 502, json: async () => Promise.reject(new SyntaxError('html')) });
  const err = await itemsApi('http://items.test', proxyPage).list().catch((e: unknown) => e);
  expect(err).toBeInstanceOf(ApiError);
  expect((err as ApiError).body.message).toBe('the items service answered 502');
});

test('useApi outside an <ApiProvider> fails loudly, never with a silent undefined client', () => {
  function Orphan() {
    useApi();
    return null;
  }
  jest.spyOn(console, 'error').mockImplementation(() => undefined);
  expect(() => render(<Orphan />)).toThrow('useApi needs an <ApiProvider>');
});
