import { Link } from 'react-router';
import { Hello } from '../components/Hello';

export default function Index() {
  return (
    <main>
      <Hello />
      <p>
        <Link to="/items">Items</Link>
      </p>
    </main>
  );
}
