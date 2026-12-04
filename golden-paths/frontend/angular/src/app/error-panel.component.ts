// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it. B269.
import { Component, input } from '@angular/core';
import type { ApiError } from '../../contract/api';

@Component({
  selector: 'app-error-panel',
  template: `
    <div role="alert" class="error">
      <p>{{ error().body.message }}</p>
      <p>
        <small>{{ error().body.code }}@if (error().body.request_id) { · request {{ error().body.request_id }}}</small>
      </p>
    </div>
  `,
})
export class ErrorPanelComponent {
  readonly error = input.required<ApiError>();
}
