import Link from 'next/link';

// Any route the app does not have. B269.
export default function NotFound() {
  return (
    <main>
      <h1>Not found</h1>
      <p>
        <Link href="/">Home</Link>
      </p>
    </main>
  );
}
