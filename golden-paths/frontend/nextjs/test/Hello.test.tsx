// Contract self-test (Next.js): the demo greeting, the home page, and the shared greeting payload.
import { render, screen } from '@testing-library/react';
import Page from '../app/page';
import { Hello } from '../components/Hello';
import { greeting, SERVICE_NAME } from '../lib/greeting';

test('renders the demo greeting', () => {
  render(<Hello />);
  expect(screen.getByRole('heading')).toHaveTextContent('hello, weyland');
});

test('passes props', () => {
  render(<Hello name="mother" />);
  expect(screen.getByRole('heading')).toHaveTextContent('hello, mother');
});

test('greeting is the known payload', () => {
  expect(greeting()).toEqual({ service: SERVICE_NAME, message: 'hello, weyland' });
});

test('the home page shows the greeting and links to the items', () => {
  render(<Page />);
  expect(screen.getByRole('heading')).toHaveTextContent('hello, weyland');
  expect(screen.getByRole('link', { name: 'Items' })).toHaveAttribute('href', '/items');
});
