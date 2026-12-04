// The state idiom (a Pinia setup store): the list's and the current item's loading, ready and error states, and the
// create action. The API is injected, so a test hands it the contract fixture. B269.
import { defineStore } from 'pinia';
import { inject, ref } from 'vue';
import { ApiError, type Item, type ItemPage } from '../../contract/api';
import { ITEMS_API } from '../items-api';

export type Loaded<T> = { state: 'loading' } | { state: 'ready'; data: T } | { state: 'error'; error: ApiError };

function asApiError(e: unknown): ApiError {
  return e instanceof ApiError ? e : new ApiError(0, { code: 'unexpected', message: String(e), request_id: '' });
}

export const useItemsStore = defineStore('items', () => {
  const api = inject(ITEMS_API);
  if (!api) throw new Error('the items store needs ITEMS_API provided');

  const list = ref<Loaded<ItemPage>>({ state: 'loading' });
  const item = ref<Loaded<Item>>({ state: 'loading' });
  let itemRequest = 0; // a late answer for an item already left is dropped

  async function loadList() {
    list.value = { state: 'loading' };
    try {
      list.value = { state: 'ready', data: await api!.list() };
    } catch (e) {
      list.value = { state: 'error', error: asApiError(e) };
    }
  }

  async function loadItem(id: string) {
    const request = ++itemRequest;
    item.value = { state: 'loading' };
    try {
      const data = await api!.get(id);
      if (request === itemRequest) item.value = { state: 'ready', data };
    } catch (e) {
      if (request === itemRequest) item.value = { state: 'error', error: asApiError(e) };
    }
  }

  /** The created item, or the ApiError (a 422 carries its field errors). */
  async function create(name: string, tags: string[]): Promise<Item | ApiError> {
    try {
      return await api!.create(name, tags);
    } catch (e) {
      return asApiError(e);
    }
  }

  return { list, item, loadList, loadItem, create };
});
