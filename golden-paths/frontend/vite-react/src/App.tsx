// The routes (React Router, declarative): home, the item list, an item by :id. The router itself (BrowserRouter in the
// browser, MemoryRouter in a test) and the API come from the caller. B269.
import { Route, Routes } from 'react-router';
import { HomePage, ItemPage, ItemsPage, NotFoundPage } from './pages';

export function App() {
  return (
    <main>
      <Routes>
        <Route path="/" element={<HomePage />} />
        <Route path="/items" element={<ItemsPage />} />
        <Route path="/items/:id" element={<ItemPage />} />
        <Route path="*" element={<NotFoundPage />} />
      </Routes>
    </main>
  );
}
