// Browser entry: the router (web history), Pinia and the real items client (same origin: server.mjs proxies /api to
// GOLDEN_API_URL). Not exercised by the vitest lane (the tests mount <App/> with memory history over the contract
// fixture), so it is excluded from coverage; the smoke renders the built bundle.
import { createPinia } from 'pinia';
import { createApp } from 'vue';
import { createWebHistory } from 'vue-router';
import { itemsApi } from '../contract/api';
import App from './App.vue';
import { ITEMS_API } from './items-api';
import { createAppRouter } from './router';

createApp(App)
  .use(createAppRouter(createWebHistory()))
  .use(createPinia())
  .provide(ITEMS_API, itemsApi('/api', (url, init) => fetch(url, init)))
  .mount('#app');
