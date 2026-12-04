// Contract self-test (Vite+React): the demo greeting and the home route, via testing-library.
import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router';
import { itemsApi } from '../contract/api';
import { fixtureFetch } from '../contract/fixture';
import { ApiProvider } from '../src/api-context';
import { App } from '../src/App';
import { Hello } from '../src/Hello';

test('renders the demo greeting', () => {
  render(<Hello />);
  expect(screen.getByRole('heading')).toHaveTextContent('hello, weyland');
});

test('passes props', () => {
  render(<Hello name="mother" />);
  expect(screen.getByRole('heading')).toHaveTextContent('hello, mother');
});

test('the home route shows the greeting and links to the items', () => {
  render(
    <MemoryRouter initialEntries={['/']}>
      <ApiProvider api={itemsApi('/api', fixtureFetch())}>
        <App />
      </ApiProvider>
    </MemoryRouter>,
  );
  expect(screen.getByRole('heading')).toHaveTextContent('hello, weyland');
  expect(screen.getByRole('link', { name: 'Items' })).toHaveAttribute('href', '/items');
});
