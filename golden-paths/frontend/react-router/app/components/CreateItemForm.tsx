// The create-item form (adapted v2): a React Router <Form> posting to the list route's action, which returns a 422's
// field errors as data; they show beside their fields. The route passes the action's result and the pending state. B269.
import { Form } from 'react-router';
import type { ErrorBody } from '../../contract/api';
import { ErrorPanel } from './ErrorPanel';

export function CreateItemForm({ error, pending }: { error?: ErrorBody; pending: boolean }) {
  const fieldError = (name: string) => error?.fields?.find((f) => f.field === name)?.message;
  const nameError = fieldError('name');
  const tagsError = fieldError('tags');
  return (
    <Form method="post" action="/items" aria-label="New item" noValidate>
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
      {error && <ErrorPanel body={error} />}
      <button type="submit" disabled={pending}>
        {pending ? 'Saving…' : 'Create item'}
      </button>
    </Form>
  );
}
