// The splat route: any path the app does not have. B269.
import { Link } from 'react-router';

export default function NotFound() {
  return (
    <main>
      <h1>Not found</h1>
      <p>
        <Link to="/">Home</Link>
      </p>
    </main>
  );
}
