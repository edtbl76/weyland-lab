// What the pages load on the server (the frontmatter of items/index.astro and items/[id].astro): the page or the item,
// or the v2 envelope as data, so a page renders every outcome. B269.
import { ApiError, type ErrorBody, type Item, type ItemPage } from '../../contract/api';
import { serverApi } from './server-api';

export type ListLoaded = { page: ItemPage } | { error: ErrorBody };
export type ItemLoaded = { item: Item } | { error: ErrorBody };

function bodyOf(e: unknown): ErrorBody {
  return e instanceof ApiError ? e.body : { code: 'unexpected', message: String(e), request_id: '' };
}

export async function loadList(): Promise<ListLoaded> {
  try {
    return { page: await serverApi().list() };
  } catch (e) {
    return { error: bodyOf(e) };
  }
}

export async function loadItem(id: string): Promise<ItemLoaded> {
  try {
    return { item: await serverApi().get(id) };
  } catch (e) {
    return { error: bodyOf(e) };
  }
}
