// Browser entry: the router and the real items client (same origin: server.mjs proxies /api to GOLDEN_API_URL). Not
// exercised by the jest lane (the tests mount <App/> in a MemoryRouter over the contract fixture), so it is excluded
// from coverage; the smoke renders the built bundle.
import { createRoot } from 'react-dom/client';
import { BrowserRouter } from 'react-router';
import { itemsApi } from '../contract/api';
import { ApiProvider } from './api-context';
import { App } from './App';

createRoot(document.getElementById('root')!).render(
  <BrowserRouter>
    <ApiProvider api={itemsApi('/api', (url, init) => fetch(url, init))}>
      <App />
    </ApiProvider>
  </BrowserRouter>,
);
