// Adapted deep contract v2 (B269): the routes, the form's field errors, and the loading, empty and error states, over
// the recorded CONTRACT FIXTURE (contract/items.json, recorded from the python/fastapi reference) answered through
// Angular's own HttpTestingController. The fixture stands in for the backend: it tests the frontend's calls, never the
// backend.
import { HttpErrorResponse, provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting, type TestRequest } from '@angular/common/http/testing';
import { TestBed } from '@angular/core/testing';
import { Router, provideRouter, withComponentInputBinding } from '@angular/router';
import { RouterTestingHarness } from '@angular/router/testing';
import { recorded } from '../contract/fixture';
import { AppComponent } from '../src/app/app.component';
import { appConfig } from '../src/app/app.config';
import { routes } from '../src/app/app.routes';
import { toApiError } from '../src/app/items.service';

let http: HttpTestingController;
let harness: RouterTestingHarness;

beforeEach(async () => {
  TestBed.configureTestingModule({
    providers: [provideRouter(routes, withComponentInputBinding()), provideHttpClient(), provideHttpClientTesting()],
  });
  http = TestBed.inject(HttpTestingController);
  harness = await RouterTestingHarness.create();
});

afterEach(() => http.verify()); // no request left unanswered, none unexpected

/** Answers a pending request with a recorded response. */
function answer(req: TestRequest, name: string) {
  const r = recorded[name];
  req.flush(r.body as object, { status: r.status, statusText: String(r.status) });
}

function text(): string {
  harness.detectChanges();
  return (harness.routeNativeElement as HTMLElement).textContent ?? '';
}

function el(selector: string): HTMLElement {
  harness.detectChanges();
  const found = (harness.routeNativeElement as HTMLElement).querySelector<HTMLElement>(selector);
  if (!found) throw new Error(`no ${selector} in: ${text()}`);
  return found;
}

describe('the list route', () => {
  it('shows a loading state, then the recorded items as links', async () => {
    await harness.navigateByUrl('/items');
    expect(el('[role="status"]').textContent).toContain('Loading items');
    expect((harness.routeNativeElement as HTMLElement).querySelectorAll('li a').length).toBe(0); // nothing before the answer
    answer(http.expectOne('/api/items?limit=20&offset=0'), 'list');
    harness.detectChanges();
    const shown = Array.from((harness.routeNativeElement as HTMLElement).querySelectorAll('li a')).map((a) => [
      a.textContent?.trim(),
      a.getAttribute('href'),
    ]);
    expect(shown).toEqual([
      ['widget', '/items/1'],
      ['gadget', '/items/2'],
    ]);
    expect((harness.routeNativeElement as HTMLElement).querySelector('[role="status"]')).toBeNull();
  });

  it('shows the empty state for the recorded empty list', async () => {
    await harness.navigateByUrl('/items');
    answer(http.expectOne('/api/items?limit=20&offset=0'), 'list_empty');
    expect(text()).toContain('No items yet.');
  });

  it('renders the error envelope: its message, code and request id', async () => {
    await harness.navigateByUrl('/items');
    answer(http.expectOne('/api/items?limit=20&offset=0'), 'invalid_query');
    const alert = el('[role="alert"]').textContent;
    expect(alert).toContain('the request is invalid');
    expect(alert).toContain('validation_failed');
    expect(alert).toContain('request fixture-invalid_query');
  });

  it('a service that does not answer is an error state too, never a blank page', async () => {
    await harness.navigateByUrl('/items');
    http.expectOne('/api/items?limit=20&offset=0').error(new ProgressEvent('error'));
    expect(el('[role="alert"]').textContent).toContain('the items service did not answer');
  });
});

describe('the detail route', () => {
  it('reads its :id param and renders the recorded item with its tags', async () => {
    await harness.navigateByUrl('/items/1');
    answer(http.expectOne('/api/items/1'), 'item');
    expect(el('h1').textContent).toBe('widget');
    expect(Array.from(el('[aria-label="Tags"]').querySelectorAll('li')).map((li) => li.textContent)).toEqual([
      'blue',
      'small',
    ]);
  });

  it("renders the recorded 404's envelope for an unknown id", async () => {
    await harness.navigateByUrl('/items/999');
    answer(http.expectOne('/api/items/999'), 'not_found');
    expect(el('[role="alert"]').textContent).toContain('item 999 not found');
    expect(el('[role="alert"]').textContent).toContain('request fixture-not_found');
  });

  it('following an item link opens its detail route', async () => {
    await harness.navigateByUrl('/items');
    answer(http.expectOne('/api/items?limit=20&offset=0'), 'list');
    el('li a').click();
    await harness.fixture.whenStable();
    harness.detectChanges(); // the detail page's effect requests its item on this pass
    answer(http.expectOne('/api/items/1'), 'item');
    expect(el('h1').textContent).toBe('widget');
  });

  it('an unknown route is the not-found page', async () => {
    await harness.navigateByUrl('/nowhere');
    expect(el('h1').textContent).toBe('Not found');
  });
});

describe('the create form', () => {
  async function openForm() {
    await harness.navigateByUrl('/items');
    answer(http.expectOne('/api/items?limit=20&offset=0'), 'list');
    harness.detectChanges();
  }

  function type(selector: string, value: string) {
    const input = el(selector) as HTMLInputElement;
    input.value = value;
    input.dispatchEvent(new Event('input'));
  }

  it("shows the recorded 422's field errors beside their fields", async () => {
    await openForm();
    el('form').dispatchEvent(new Event('submit'));
    answer(http.expectOne({ method: 'POST', url: '/api/items' }), 'invalid_body');
    harness.detectChanges();
    const fields = (recorded['invalid_body'].body as { error: { fields: { field: string; message: string }[] } }).error.fields;
    const shown = Array.from((harness.routeNativeElement as HTMLElement).querySelectorAll('.field-error')).map((p) =>
      p.textContent?.trim(),
    );
    expect(shown).toEqual(fields.map((f) => f.message));
    expect(el('input[name="name"]').getAttribute('aria-invalid')).toBe('true');
    expect(el('form [role="alert"]').textContent).toContain('the request is invalid');
  });

  it('sends the name and the parsed tags, then opens the created item', async () => {
    await openForm();
    type('input[name="name"]', 'widget');
    type('input[name="tags"]', 'blue, small,');
    el('form').dispatchEvent(new Event('submit'));
    const post = http.expectOne({ method: 'POST', url: '/api/items' });
    expect(post.request.body).toEqual({ name: 'widget', tags: ['blue', 'small'] });
    answer(post, 'create');
    await harness.fixture.whenStable();
    harness.detectChanges(); // the detail page's effect requests its item on this pass
    answer(http.expectOne('/api/items/1'), 'item');
    expect(el('h1').textContent).toBe('widget');
  });

  it('a service that does not answer leaves the form with the error shown', async () => {
    await openForm();
    type('input[name="name"]', 'widget');
    el('form').dispatchEvent(new Event('submit'));
    http.expectOne({ method: 'POST', url: '/api/items' }).error(new ProgressEvent('error'));
    expect(el('form [role="alert"]').textContent).toContain('the items service did not answer');
    expect((el('button[type="submit"]') as HTMLButtonElement).disabled).toBe(false);
  });
});

describe('the home route', () => {
  it('shows the greeting and links to the items', async () => {
    await harness.navigateByUrl('/');
    expect(el('h1').textContent).toContain('hello, weyland');
    expect(el('a').getAttribute('href')).toBe('/items');
  });
});

describe('the application shell', () => {
  it("boots with the app's own providers and renders the home route in its outlet", async () => {
    TestBed.resetTestingModule();
    TestBed.configureTestingModule({ providers: [...appConfig.providers] });
    const fixture = TestBed.createComponent(AppComponent);
    await TestBed.inject(Router).navigateByUrl('/');
    fixture.detectChanges();
    await fixture.whenStable();
    expect((fixture.nativeElement as HTMLElement).querySelector('main h1')?.textContent).toContain('hello, weyland');
  });
});

describe('the failure mapping', () => {
  it('an error answer that is not the v2 envelope (a proxy HTML 502) is an ApiError named by its status', () => {
    const e = toApiError(new HttpErrorResponse({ status: 502, error: '<html>bad gateway</html>' }));
    expect(e.status).toBe(502);
    expect(e.body).toEqual({ code: 'unavailable', message: 'the items service answered 502', request_id: '' });
  });

  it('a failure that is not HTTP at all is still an ApiError, never a raw exception on the page', () => {
    expect(toApiError(new Error('boom')).body).toEqual({ code: 'unexpected', message: 'Error: boom', request_id: '' });
  });
});
