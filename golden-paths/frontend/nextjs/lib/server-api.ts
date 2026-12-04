// The items client on the SERVER: server components and actions call the deep-contract service at GOLDEN_API_URL
// directly (the browser never does). Read per request, so one image serves any backend. B269.
import { itemsApi, type ItemsApi } from '../contract/api';

export function serverApi(): ItemsApi {
  return itemsApi(process.env.GOLDEN_API_URL ?? '', (url, init) => fetch(url, { ...init, cache: 'no-store' }));
}
