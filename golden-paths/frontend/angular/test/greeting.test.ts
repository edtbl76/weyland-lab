// Contract self-test (Angular): the pure greeting logic the home route renders.
import { greeting, SERVICE } from '../src/app/greeting';

test('greeting returns the demo payload', () => {
  expect(greeting()).toContain('hello, weyland');
});

test('greeting passes a name', () => {
  expect(greeting('mother')).toBe('hello, mother');
});

test('service name is the golden-path id', () => {
  expect(SERVICE).toBe('golden-frontend-angular');
});
