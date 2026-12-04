'use client';
// The create-item form (adapted v2), the CLIENT path: useActionState runs the server action and keeps its result, so a
// 422's field errors show beside their fields. The action is a prop, so a test hands it a stand-in. B269.
import { useActionState } from 'react';
import type { CreateState } from '../app/items/actions';
import { ErrorPanel } from './ErrorPanel';

export function CreateItemForm({ action }: { action: (state: CreateState, form: FormData) => Promise<CreateState> }) {
  const [state, submit, pending] = useActionState(action, {});
  const fieldError = (name: string) => state.error?.fields?.find((f) => f.field === name)?.message;
  const nameError = fieldError('name');
  const tagsError = fieldError('tags');
  return (
    <form action={submit} aria-label="New item" noValidate>
      <label>
        Name
        <input name="name" aria-invalid={Boolean(nameError)} />
      </label>
      {nameError && <p className="field-error">{nameError}</p>}
      <label>
        Tags (comma-separated)
        <input name="tags" aria-invalid={Boolean(tagsError)} />
      </label>
      {tagsError && <p className="field-error">{tagsError}</p>}
      {state.error && <ErrorPanel body={state.error} />}
      <button type="submit" disabled={pending}>
        {pending ? 'Saving…' : 'Create item'}
      </button>
    </form>
  );
}
