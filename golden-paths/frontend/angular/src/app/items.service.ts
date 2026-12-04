// The deep contract's /items over Angular's HttpClient (the framework's DI and HTTP idiom), with every failure mapped
// to the shared ApiError: the v2 envelope as it is, a network failure or a non-envelope answer as 'unavailable'. The
// browser calls its own origin (/api); server.mjs proxies that to GOLDEN_API_URL. B269.
import { HttpClient, HttpErrorResponse } from '@angular/common/http';
import { Injectable, inject } from '@angular/core';
import { catchError, throwError, type Observable } from 'rxjs';
import { ApiError, type ErrorEnvelope, type Item, type ItemPage } from '../../contract/api';

function toApiError(e: unknown): ApiError {
  if (!(e instanceof HttpErrorResponse)) {
    return new ApiError(0, { code: 'unexpected', message: String(e), request_id: '' });
  }
  const envelope = e.error as ErrorEnvelope | null;
  if (typeof envelope?.error?.code === 'string' && typeof envelope.error.message === 'string') {
    return new ApiError(e.status, envelope.error);
  }
  const message = e.status === 0 ? 'the items service did not answer' : `the items service answered ${e.status}`;
  return new ApiError(e.status, { code: 'unavailable', message, request_id: '' });
}

@Injectable({ providedIn: 'root' })
export class ItemsService {
  private readonly http = inject(HttpClient);

  private mapped<T>(request: Observable<T>): Observable<T> {
    return request.pipe(catchError((e: unknown) => throwError(() => toApiError(e))));
  }

  list(limit = 20, offset = 0): Observable<ItemPage> {
    return this.mapped(this.http.get<ItemPage>(`/api/items?limit=${limit}&offset=${offset}`));
  }

  get(id: string): Observable<Item> {
    return this.mapped(this.http.get<Item>(`/api/items/${encodeURIComponent(id)}`));
  }

  create(name: string, tags: string[]): Observable<Item> {
    return this.mapped(this.http.post<Item>('/api/items', { name, tags }));
  }
}

export { toApiError };
