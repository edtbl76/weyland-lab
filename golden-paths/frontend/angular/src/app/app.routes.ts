// The routes: home, the item list, an item by :id (bound to ItemPageComponent's id input), and a not-found page. B269.
import type { Routes } from '@angular/router';
import { HomePageComponent, ItemPageComponent, ItemsPageComponent, NotFoundPageComponent } from './pages';

export const routes: Routes = [
  { path: '', component: HomePageComponent },
  { path: 'items', component: ItemsPageComponent },
  { path: 'items/:id', component: ItemPageComponent },
  { path: '**', component: NotFoundPageComponent },
];
