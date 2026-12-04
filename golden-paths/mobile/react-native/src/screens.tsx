// The screens (adapted v2): home, the list with its loading, empty and error states and the create form, and the
// detail screen reading its id param. B270.
import type { NativeStackScreenProps } from '@react-navigation/native-stack';
import { FlatList, Pressable, Text, View } from 'react-native';
import { CreateItemForm } from './CreateItemForm';
import { ErrorPanel } from './ErrorPanel';
import { Hello } from './Hello';
import { useItem, useItems } from './hooks';
import type { ItemsStack } from './navigation';

export function HomeScreen({ navigation }: NativeStackScreenProps<ItemsStack, 'Home'>) {
  return (
    <View style={{ flex: 1 }}>
      <Hello />
      <Pressable accessibilityRole="button" onPress={() => navigation.navigate('Items')}>
        <Text>Items</Text>
      </Pressable>
    </View>
  );
}

export function ItemsScreen({ navigation }: NativeStackScreenProps<ItemsStack, 'Items'>) {
  const items = useItems();
  return (
    <View style={{ flex: 1 }}>
      {items.state === 'loading' && <Text accessibilityRole="progressbar">Loading items…</Text>}
      {items.state === 'error' && <ErrorPanel error={items.error} />}
      {items.state === 'ready' && items.data.items.length === 0 && <Text>No items yet.</Text>}
      {items.state === 'ready' && items.data.items.length > 0 && (
        <FlatList
          data={items.data.items}
          keyExtractor={(item) => String(item.id)}
          renderItem={({ item }) => (
            <Pressable
              accessibilityRole="link"
              testID={`item-${item.id}`}
              onPress={() => navigation.navigate('Item', { id: String(item.id) })}
            >
              <Text>{item.name}</Text>
            </Pressable>
          )}
        />
      )}
      <CreateItemForm />
    </View>
  );
}

export function ItemScreen({ route }: NativeStackScreenProps<ItemsStack, 'Item'>) {
  const item = useItem(route.params.id);
  return (
    <View style={{ flex: 1 }}>
      {item.state === 'loading' && <Text accessibilityRole="progressbar">Loading item…</Text>}
      {item.state === 'error' && <ErrorPanel error={item.error} />}
      {item.state === 'ready' && (
        <View testID={`item-${item.data.id}`}>
          <Text accessibilityRole="header">{item.data.name}</Text>
          {item.data.tags.length > 0 ? (
            item.data.tags.map((tag) => <Text key={tag}>{tag}</Text>)
          ) : (
            <Text>No tags.</Text>
          )}
        </View>
      )}
    </View>
  );
}
