// Root component: the navigation over the real items client. A mobile app calls the deep-contract service directly
// (there is no same-origin server to proxy through), at EXPO_PUBLIC_API_URL, which Expo inlines at build time. B270.
import { StatusBar } from 'expo-status-bar';
import { itemsApi } from './contract/api';
import { ItemsNavigator } from './src/navigation';

const API_URL = process.env.EXPO_PUBLIC_API_URL ?? '';

export default function App() {
  return (
    <>
      <ItemsNavigator api={itemsApi(API_URL, (url, init) => fetch(url, init))} />
      <StatusBar style="auto" />
    </>
  );
}
