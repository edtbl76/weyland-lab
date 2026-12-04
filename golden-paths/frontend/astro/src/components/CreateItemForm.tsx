// The create-item form (adapted v2), the page's one ISLAND (React, client:load): it posts through the /api proxy, shows
// its loading state while saving, a 422's field errors beside their fields, and opens the new item on success. The API
// and the navigation are props, so a test hands it the contract fixture. B269.
import { useState, type FormEvent } from 'react';
import { ApiError, itemsApi, parseTags, type ItemsApi } from '../../contract/api';
import { ErrorPanel } from './ErrorPanel';

/** In the browser: the same origin's /api proxy, and a full page load to open an item (Astro pages are server-rendered). */
export const browserApi = () => itemsApi('/api', (url, init) => fetch(url, init));
export const browserNavigate = (to: string) => window.location.assign(to);

export function CreateItemForm({ api = browserApi(), navigate = browserNavigate }: { api?: ItemsApi; navigate?: (to: string) => void }) {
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
      {error && <ErrorPanel body={error.body} />}
      <button type="submit" disabled={saving}>
        {saving ? 'Saving…' : 'Create item'}
      </button>
    </form>
  );
}
