// Contract self-test (Vue3): the demo greeting and the home route, via @vue/test-utils.
import { flushPromises, mount } from '@vue/test-utils';
import { createPinia } from 'pinia';
import { describe, expect, it } from 'vitest';
import { createMemoryHistory } from 'vue-router';
import { itemsApi } from '../contract/api';
import { fixtureFetch } from '../contract/fixture';
import App from '../src/App.vue';
import Hello from '../src/Hello.vue';
import { ITEMS_API } from '../src/items-api';
import { createAppRouter } from '../src/router';

describe('Hello', () => {
  it('renders the demo greeting', () => {
    expect(mount(Hello).text()).toContain('hello, weyland');
  });

  it('passes props', () => {
    expect(mount(Hello, { props: { name: 'mother' } }).text()).toContain('hello, mother');
  });

  it('the home route shows the greeting and links to the items', async () => {
    const router = createAppRouter(createMemoryHistory());
    await router.push('/');
    await router.isReady();
    const wrapper = mount(App, {
      global: {
        plugins: [router, createPinia()],
        provide: { [ITEMS_API as symbol]: itemsApi('/api', fixtureFetch()) },
      },
    });
    await flushPromises();
    expect(wrapper.text()).toContain('hello, weyland');
    expect(wrapper.find('a').attributes('href')).toBe('/items');
  });
});
