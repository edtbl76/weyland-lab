// The create-item form (adapted v2): the backend validates, and a 422's field errors show beside their fields. On
// success it opens the new item. B269.
import { useState, type FormEvent } from 'react';
import { useNavigate } from 'react-router';
import { ApiError, parseTags } from '../contract/api';
import { useApi } from './api-context';
import { ErrorPanel } from './ErrorPanel';

export function CreateItemForm() {
  const api = useApi();
  const navigate = useNavigate();
  const [name, setName] = useState('');
  const [tags, setTags] = useState('');
  const [error, setError] = useState<ApiError | null>(null);
  const [saving, setSaving] = useState(false);

  async function submit(event: FormEvent) {
    event.preventDefault();
    setSaving(true);
    setError(null);
    try {
      const item = await api.create(name, parseTags(tags));
      navigate(`/items/${item.id}`);
    } catch (e) {
      setError(e instanceof ApiError ? e : new ApiError(0, { code: 'unexpected', message: String(e), request_id: '' }));
      setSaving(false);
    }
  }

  const nameError = error?.field('name');
  const tagsError = error?.field('tags');
  return (
    <form onSubmit={submit} aria-label="New item" noValidate>
      <label>
        Name
        <input value={name} onChange={(e) => setName(e.target.value)} aria-invalid={Boolean(nameError)} />
      </label>
      {nameError && <p className="field-error">{nameError}</p>}
      <label>
        Tags (comma-separated)
        <input value={tags} onChange={(e) => setTags(e.target.value)} aria-invalid={Boolean(tagsError)} />
      </label>
      {tagsError && <p className="field-error">{tagsError}</p>}
      {error && <ErrorPanel error={error} />}
      <button type="submit" disabled={saving}>
        {saving ? 'Saving…' : 'Create item'}
      </button>
    </form>
  );
}
