import { Component } from '@angular/core';
import { RouterOutlet } from '@angular/router';

// The shell: the current route's page. B269.
@Component({
  selector: 'app-root',
  imports: [RouterOutlet],
  template: '<main><router-outlet /></main>',
})
export class AppComponent {}
