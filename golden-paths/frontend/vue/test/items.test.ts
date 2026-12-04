// Adapted deep contract v2 (B269): the routes, the form's field errors, and the loading, empty and error states, over
// the recorded CONTRACT FIXTURE (contract/items.json, recorded from the python/fastapi reference). The fixture stands
// in for the backend: it tests the frontend's calls, never the backend.
import { flushPromises, mount } from '@vue/test-utils';
import { createPinia } from 'pinia';
import { describe, expect, it, vi } from 'vitest';
import { defineComponent } from 'vue';
import { createMemoryHistory } from 'vue-router';
import { itemsApi } from '../contract/api';
import { fixtureFetch, gate, recorded, type FixtureOptions } from '../contract/fixture';
import App from '../src/App.vue';
import { ITEMS_API } from '../src/items-api';
import { createAppRouter } from '../src/router';
import { useItemsStore } from '../src/stores/items';

async function mountAt(path: string, options: FixtureOptions = {}, settle = true) {
  const fetchFn = fixtureFetch(options);
  const router = createAppRouter(createMemoryHistory());
  await router.push(path);
  await router.isReady();
  const wrapper = mount(App, {
    global: { plugins: [router, createPinia()], provide: { [ITEMS_API as symbol]: itemsApi('/api', fetchFn) } },
  });
  if (settle) await flushPromises();
  return { wrapper, router, fetchFn };
}

describe('the list route', () => {
  it('shows a loading state, then the recorded items as links', async () => {
    const { hold, release } = gate();
    const { wrapper } = await mountAt('/items', { hold }, false);
    await flushPromises();
    expect(wrapper.find('[role="status"]').text()).toContain('Loading items');
    release();
    await flushPromises();
    const links = wrapper.findAll('li a');
    expect(links.map((a) => [a.text(), a.attributes('href')])).toEqual([
      ['widget', '/items/1'],
      ['gadget', '/items/2'],
    ]);
    expect(wrapper.find('[role="status"]').exists()).toBe(false);
  });

  it('shows the empty state for the recorded empty list', async () => {
    const { wrapper } = await mountAt('/items', { empty: true });
    expect(wrapper.text()).toContain('No items yet.');
  });

  it('renders the error envelope: its message, code and request id', async () => {
    const { wrapper } = await mountAt('/items', { failList: 'invalid_query' });
    const alert = wrapper.find('[role="alert"]');
    expect(alert.text()).toContain('the request is invalid');
    expect(alert.text()).toContain('validation_failed');
    expect(alert.text()).toContain('request fixture-invalid_query');
  });

  it('a service that does not answer is an error state too, never a blank page', async () => {
    const { wrapper } = await mountAt('/items', { down: true });
    expect(wrapper.find('[role="alert"]').text()).toContain('the items service did not answer');
  });
});

describe('the detail route', () => {
  it('reads its :id param and renders the recorded item with its tags', async () => {
    const { wrapper, fetchFn } = await mountAt('/items/1');
    expect(wrapper.find('h1').text()).toBe('widget');
    expect(wrapper.findAll('[aria-label="Tags"] li').map((li) => li.text())).toEqual(['blue', 'small']);
    expect(fetchFn.calls.map((c) => c.url)).toEqual(['/api/items/1']);
  });

  it("renders the recorded 404's envelope for an unknown id", async () => {
    const { wrapper } = await mountAt('/items/999');
    expect(wrapper.find('[role="alert"]').text()).toContain('item 999 not found');
    expect(wrapper.find('[role="alert"]').text()).toContain('request fixture-not_found');
  });

  it('following an item link opens its detail route', async () => {
    const { wrapper, router } = await mountAt('/items');
    await wrapper.find('li a').trigger('click');
    await flushPromises();
    expect(router.currentRoute.value.fullPath).toBe('/items/1');
    expect(wrapper.find('h1').text()).toBe('widget');
  });

  it('an unknown route is the not-found page', async () => {
    const { wrapper } = await mountAt('/nowhere');
    expect(wrapper.find('h1').text()).toBe('Not found');
  });
});

describe('the create form', () => {
  it("shows the recorded 422's field errors beside their fields", async () => {
    const { wrapper } = await mountAt('/items');
    await wrapper.find('form').trigger('submit');
    await flushPromises();
    const fields = (recorded.invalid_body.body as { error: { fields: { field: string; message: string }[] } }).error.fields;
    const shown = wrapper.findAll('.field-error').map((p) => p.text());
    expect(shown).toEqual(fields.map((f) => f.message));
    expect(wrapper.find('input[name="name"]').attributes('aria-invalid')).toBe('true');
    expect(wrapper.find('form [role="alert"]').text()).toContain('the request is invalid');
  });

  it('sends the name and the parsed tags, then opens the created item', async () => {
    const { wrapper, router, fetchFn } = await mountAt('/items');
    await wrapper.find('input[name="name"]').setValue('widget');
    await wrapper.find('input[name="tags"]').setValue('blue, small,');
    await wrapper.find('form').trigger('submit');
    await flushPromises();
    const post = fetchFn.calls.find((c) => c.method === 'POST');
    expect(JSON.parse(post?.body ?? '{}')).toEqual({ name: 'widget', tags: ['blue', 'small'] });
    expect(router.currentRoute.value.fullPath).toBe('/items/1');
    expect(wrapper.find('h1').text()).toBe('widget');
  });

  it('a service that does not answer leaves the form with the error shown', async () => {
    const { wrapper } = await mountAt('/items', { down: true });
    await wrapper.find('input[name="name"]').setValue('widget');
    await wrapper.find('form').trigger('submit');
    await flushPromises();
    expect(wrapper.find('form [role="alert"]').text()).toContain('the items service did not answer');
    expect(wrapper.find('button[type="submit"]').attributes('disabled')).toBeUndefined();
  });
});

describe('the store and the client', () => {
  it('the store without an API provided fails loudly, never with a silent undefined client', () => {
    vi.spyOn(console, 'warn').mockImplementation(() => undefined); // Vue warns about the failed setup
    const Orphan = defineComponent({ setup: () => void useItemsStore(), render: () => null });
    expect(() => mount(Orphan, { global: { plugins: [createPinia()] } })).toThrow('the items store needs ITEMS_API provided');
  });

  it('an error answer that is not the v2 envelope (a proxy HTML 502) is still an ApiError', async () => {
    const proxyPage = async () => ({ ok: false, status: 502, json: async () => Promise.reject(new SyntaxError('html')) });
    const err = (await itemsApi('/api', proxyPage).list().catch((e: unknown) => e)) as { status: number; body: unknown };
    expect(err.status).toBe(502);
    expect(err.body).toEqual({ code: 'unavailable', message: 'the items service answered 502', request_id: '' });
  });
});
