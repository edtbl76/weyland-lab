// The list route's loading state: Next streams this while the server component's fetch is in flight. B269.
export default function ItemsLoading() {
  return (
    <main>
      <h1>Items</h1>
      <p role="status">Loading items…</p>
    </main>
  );
}
