import Link from 'next/link';
import { Hello } from '../components/Hello';

export default function Page() {
  return (
    <main>
      <Hello />
      <p>
        <Link href="/items">Items</Link>
      </p>
    </main>
  );
}
