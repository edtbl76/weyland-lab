// The items client on the SERVER: the pages' frontmatter calls the deep-contract service at GOLDEN_API_URL directly,
// read per request. B269.
import { itemsApi, type ItemsApi } from '../../contract/api';

export function serverApi(): ItemsApi {
  return itemsApi(process.env.GOLDEN_API_URL ?? '', (url, init) => fetch(url, init));
}
