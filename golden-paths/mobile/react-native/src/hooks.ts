// The state idiom (hooks): a request's loading, ready and error states, for a page of items and for one item. B269.
import { useCallback, useEffect, useState } from 'react';
import { ApiError, type Item, type ItemPage } from '../contract/api';
import { useApi } from './api-context';

export type Loaded<T> =
  | { state: 'loading' }
  | { state: 'ready'; data: T }
  | { state: 'error'; error: ApiError };

function asApiError(e: unknown): ApiError {
  return e instanceof ApiError ? e : new ApiError(0, { code: 'unexpected', message: String(e), request_id: '' });
}

function useLoad<T>(load: () => Promise<T>): Loaded<T> {
  const [loaded, setLoaded] = useState<Loaded<T>>({ state: 'loading' });
  useEffect(() => {
    let live = true; // a late answer for a page already left is dropped
    setLoaded({ state: 'loading' });
    load().then(
      (data) => live && setLoaded({ state: 'ready', data }),
      (e: unknown) => live && setLoaded({ state: 'error', error: asApiError(e) }),
    );
    return () => {
      live = false;
    };
  }, [load]);
  return loaded;
}

export function useItems(): Loaded<ItemPage> {
  const api = useApi();
  return useLoad(useCallback(() => api.list(), [api]));
}

export function useItem(id: string): Loaded<Item> {
  const api = useApi();
  return useLoad(useCallback(() => api.get(id), [api, id]));
}
