// The navigation (React Navigation, native stack): Home, Items, and Item by id. The items API comes from the caller,
// so the app hands it the real client and a test hands it the contract fixture. B270.
import { NavigationContainer } from '@react-navigation/native';
import { createNativeStackNavigator } from '@react-navigation/native-stack';
import type { ItemsApi } from '../contract/api';
import { ApiProvider } from './api-context';
import { HomeScreen, ItemScreen, ItemsScreen } from './screens';

export type ItemsStack = {
  Home: undefined;
  Items: undefined;
  Item: { id: string };
};

const Stack = createNativeStackNavigator<ItemsStack>();

export function ItemsNavigator({
  api,
  initialRoute = 'Home',
  initialParams,
}: {
  api: ItemsApi;
  initialRoute?: keyof ItemsStack;
  initialParams?: { id: string };
}) {
  return (
    <ApiProvider api={api}>
      <NavigationContainer>
        <Stack.Navigator initialRouteName={initialRoute}>
          <Stack.Screen name="Home" component={HomeScreen} options={{ title: 'golden-react-native' }} />
          <Stack.Screen name="Items" component={ItemsScreen} />
          <Stack.Screen
            name="Item"
            component={ItemScreen}
            initialParams={initialRoute === 'Item' ? initialParams : undefined}
          />
        </Stack.Navigator>
      </NavigationContainer>
    </ApiProvider>
  );
}
