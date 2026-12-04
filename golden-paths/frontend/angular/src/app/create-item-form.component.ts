// The create-item form (adapted v2, a reactive form): the backend validates, and a 422's field errors show beside their
// fields. On success it opens the new item. B269.
import { Component, computed, inject, signal } from '@angular/core';
import { FormControl, FormGroup, ReactiveFormsModule } from '@angular/forms';
import { Router } from '@angular/router';
import { parseTags, type ApiError } from '../../contract/api';
import { ErrorPanelComponent } from './error-panel.component';
import { ItemsService } from './items.service';

@Component({
  selector: 'app-create-item-form',
  imports: [ReactiveFormsModule, ErrorPanelComponent],
  template: `
    <form aria-label="New item" novalidate [formGroup]="form" (ngSubmit)="submit()">
      <label>Name <input name="name" formControlName="name" [attr.aria-invalid]="nameError() ? 'true' : 'false'" /></label>
      @if (nameError(); as message) {
        <p class="field-error">{{ message }}</p>
      }
      <label
        >Tags (comma-separated) <input name="tags" formControlName="tags" [attr.aria-invalid]="tagsError() ? 'true' : 'false'"
      /></label>
      @if (tagsError(); as message) {
        <p class="field-error">{{ message }}</p>
      }
      @if (error(); as e) {
        <app-error-panel [error]="e" />
      }
      <button type="submit" [disabled]="saving()">{{ saving() ? 'Saving…' : 'Create item' }}</button>
    </form>
  `,
})
export class CreateItemFormComponent {
  private readonly items = inject(ItemsService);
  private readonly router = inject(Router);
  readonly form = new FormGroup({
    name: new FormControl('', { nonNullable: true }),
    tags: new FormControl('', { nonNullable: true }),
  });
  readonly error = signal<ApiError | null>(null);
  readonly saving = signal(false);
  readonly nameError = computed(() => this.error()?.field('name'));
  readonly tagsError = computed(() => this.error()?.field('tags'));

  submit() {
    this.saving.set(true);
    this.error.set(null);
    const { name, tags } = this.form.getRawValue();
    this.items.create(name, parseTags(tags)).subscribe({
      next: (item) => void this.router.navigateByUrl(`/items/${item.id}`),
      error: (e: ApiError) => {
        this.error.set(e);
        this.saving.set(false);
      },
    });
  }
}
