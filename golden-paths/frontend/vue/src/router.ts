// The routes (vue-router): home, the item list, an item by :id, and a not-found page. The history comes from the
// caller: web history in the browser, memory history in a test. B269.
import { createRouter, type RouterHistory } from 'vue-router';
import HomePage from './pages/HomePage.vue';
import ItemPage from './pages/ItemPage.vue';
import ItemsPage from './pages/ItemsPage.vue';
import NotFoundPage from './pages/NotFoundPage.vue';

export function createAppRouter(history: RouterHistory) {
  return createRouter({
    history,
    routes: [
      { path: '/', component: HomePage },
      { path: '/items', component: ItemsPage },
      { path: '/items/:id', component: ItemPage, props: true },
      { path: '/:rest(.*)*', component: NotFoundPage },
    ],
  });
}
