'use server';
// The create form's server action (adapted v2): it calls the deep contract from the server; a failure (a 422 with its
// field errors, or a service that does not answer) comes back as state for the form, success redirects to the new item.
import { redirect } from 'next/navigation';
import { ApiError, parseTags, type ErrorBody } from '../../contract/api';
import { serverApi } from '../../lib/server-api';

export type CreateState = { error?: ErrorBody };

export async function createItem(_previous: CreateState, form: FormData): Promise<CreateState> {
  let id: number;
  try {
    const item = await serverApi().create(String(form.get('name') ?? ''), parseTags(String(form.get('tags') ?? '')));
    id = item.id;
  } catch (e) {
    return { error: e instanceof ApiError ? e.body : { code: 'unexpected', message: String(e), request_id: '' } };
  }
  redirect(`/items/${id}`); // outside the try: Next's redirect works by throwing
}
