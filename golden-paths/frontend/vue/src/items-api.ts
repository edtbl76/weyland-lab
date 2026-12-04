// The items API, provided with Vue's provide/inject (the DI seam): main.ts provides the real client over fetch, a test
// provides one over the contract fixture. B269.
import type { InjectionKey } from 'vue';
import type { ItemsApi } from '../contract/api';

export const ITEMS_API: InjectionKey<ItemsApi> = Symbol('itemsApi');
