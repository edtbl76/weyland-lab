// The routes' pages (adapted v2), with signals for state: the list with its loading, empty and error states and the
// create form, and the detail route with its :id param (bound as an input). B269.
import { Component, effect, inject, input, signal } from '@angular/core';
import { RouterLink } from '@angular/router';
import type { ApiError, Item, ItemPage } from '../../contract/api';
import { CreateItemFormComponent } from './create-item-form.component';
import { ErrorPanelComponent } from './error-panel.component';
import { greeting } from './greeting';
import { ItemsService } from './items.service';

export type Loaded<T> = { state: 'loading' } | { state: 'ready'; data: T } | { state: 'error'; error: ApiError };

@Component({
  selector: 'app-home-page',
  imports: [RouterLink],
  template: `<h1>{{ message }}</h1>
    <p><a routerLink="/items">Items</a></p>`,
})
export class HomePageComponent {
  readonly message = greeting();
}

@Component({
  selector: 'app-items-page',
  imports: [RouterLink, ErrorPanelComponent, CreateItemFormComponent],
  template: `
    <h1>Items</h1>
    @switch (list().state) {
      @case ('loading') {
        <p role="status">Loading items…</p>
      }
      @case ('error') {
        <app-error-panel [error]="$any(list()).error" />
      }
      @default {
        @if (page().items.length === 0) {
          <p>No items yet.</p>
        } @else {
          <ul>
            @for (item of page().items; track item.id) {
              <li [attr.data-testid]="'item-' + item.id"><a [routerLink]="['/items', item.id]">{{ item.name }}</a></li>
            }
          </ul>
        }
      }
    }
    <h2>New item</h2>
    <app-create-item-form />
  `,
})
export class ItemsPageComponent {
  readonly list = signal<Loaded<ItemPage>>({ state: 'loading' });

  constructor() {
    inject(ItemsService)
      .list()
      .subscribe({
        next: (data) => this.list.set({ state: 'ready', data }),
        error: (error: ApiError) => this.list.set({ state: 'error', error }),
      });
  }

  page(): ItemPage {
    const list = this.list();
    return list.state === 'ready' ? list.data : { items: [], limit: 0, offset: 0 };
  }
}

@Component({
  selector: 'app-item-page',
  imports: [RouterLink, ErrorPanelComponent],
  template: `
    <p><a routerLink="/items">All items</a></p>
    @switch (item().state) {
      @case ('loading') {
        <p role="status">Loading item…</p>
      }
      @case ('error') {
        <app-error-panel [error]="$any(item()).error" />
      }
      @default {
        <article [attr.data-testid]="'item-' + ready().id">
          <h1>{{ ready().name }}</h1>
          @if (ready().tags.length > 0) {
            <ul aria-label="Tags">
              @for (tag of ready().tags; track tag) {
                <li>{{ tag }}</li>
              }
            </ul>
          } @else {
            <p>No tags.</p>
          }
        </article>
      }
    }
  `,
})
export class ItemPageComponent {
  /** The route's :id (withComponentInputBinding). */
  readonly id = input.required<string>();
  readonly item = signal<Loaded<Item>>({ state: 'loading' });
  private readonly items = inject(ItemsService);

  constructor() {
    effect((onCleanup) => {
      this.item.set({ state: 'loading' });
      const request = this.items.get(this.id()).subscribe({
        next: (data) => this.item.set({ state: 'ready', data }),
        error: (error: ApiError) => this.item.set({ state: 'error', error }),
      });
      onCleanup(() => request.unsubscribe()); // a late answer for an item already left is dropped
    });
  }

  ready(): Item {
    const item = this.item();
    return item.state === 'ready' ? item.data : { id: 0, name: '', tags: [] };
  }
}

@Component({
  selector: 'app-not-found-page',
  imports: [RouterLink],
  template: `<h1>Not found</h1>
    <p><a routerLink="/">Home</a></p>`,
})
export class NotFoundPageComponent {}
