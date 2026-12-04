// The items API, provided through React context (the DI seam): the app gets the real client over fetch, a test gets
// one over the contract fixture. B269.
import { createContext, useContext, type ReactNode } from 'react';
import type { ItemsApi } from '../contract/api';

const ApiContext = createContext<ItemsApi | null>(null);

export function ApiProvider({ api, children }: { api: ItemsApi; children: ReactNode }) {
  return <ApiContext.Provider value={api}>{children}</ApiContext.Provider>;
}

export function useApi(): ItemsApi {
  const api = useContext(ApiContext);
  if (!api) throw new Error('useApi needs an <ApiProvider>');
  return api;
}
