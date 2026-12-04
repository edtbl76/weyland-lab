// The items client on the SERVER: loaders and actions call the deep-contract service at GOLDEN_API_URL directly (the
// browser never does; client navigations fetch loader data from this server). Read per request. B269.
import { itemsApi, type ItemsApi } from '../../contract/api';

export function serverApi(): ItemsApi {
  return itemsApi(process.env.GOLDEN_API_URL ?? '', (url, init) => fetch(url, init));
}
