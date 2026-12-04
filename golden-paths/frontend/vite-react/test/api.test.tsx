// The items client's failure shapes, and the API's provider seam (B269).
import { render } from '@testing-library/react';
import { ApiError, itemsApi, parseTags, type Fetch } from '../contract/api';
import { useApi } from '../src/api-context';

test('an error answer that is not the v2 envelope (a proxy HTML 502) is still an ApiError, named by its status', async () => {
  const proxyPage: Fetch = async () => ({ ok: false, status: 502, json: async () => Promise.reject(new SyntaxError('html')) });
  const err = await itemsApi('/api', proxyPage).list().catch((e: unknown) => e);
  expect(err).toBeInstanceOf(ApiError);
  expect((err as ApiError).status).toBe(502);
  expect((err as ApiError).body).toEqual({ code: 'unavailable', message: 'the items service answered 502', request_id: '' });
});

test('the form parses comma-separated tags, dropping blanks', () => {
  expect(parseTags(' blue, small ,, ')).toEqual(['blue', 'small']);
});

test('useApi outside an <ApiProvider> fails loudly, never with a silent undefined client', () => {
  function Orphan() {
    useApi();
    return null;
  }
  jest.spyOn(console, 'error').mockImplementation(() => undefined); // React logs the thrown render error
  expect(() => render(<Orphan />)).toThrow('useApi needs an <ApiProvider>');
});
