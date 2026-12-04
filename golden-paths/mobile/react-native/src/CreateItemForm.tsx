// The create-item form (adapted v2): the backend validates, and a 422's field errors show beside their fields. On
// success it navigates to the new item. B270.
import { useNavigation, type NavigationProp } from '@react-navigation/native';
import { useState } from 'react';
import { Pressable, Text, TextInput, View } from 'react-native';
import { ApiError, parseTags } from '../contract/api';
import { useApi } from './api-context';
import { ErrorPanel } from './ErrorPanel';
import type { ItemsStack } from './navigation';

export function CreateItemForm() {
  const api = useApi();
  const navigation = useNavigation<NavigationProp<ItemsStack>>();
  const [name, setName] = useState('');
  const [tags, setTags] = useState('');
  const [error, setError] = useState<ApiError | null>(null);
  const [saving, setSaving] = useState(false);

  async function submit() {
    setSaving(true);
    setError(null);
    try {
      const item = await api.create(name, parseTags(tags));
      setSaving(false);
      navigation.navigate('Item', { id: String(item.id) });
    } catch (e) {
      setError(e instanceof ApiError ? e : new ApiError(0, { code: 'unexpected', message: String(e), request_id: '' }));
      setSaving(false);
    }
  }

  const nameError = error?.field('name');
  const tagsError = error?.field('tags');
  return (
    <View>
      <TextInput accessibilityLabel="Name" placeholder="Name" value={name} onChangeText={setName} />
      {nameError ? <Text testID="name-error">{nameError}</Text> : null}
      <TextInput accessibilityLabel="Tags (comma-separated)" placeholder="Tags" value={tags} onChangeText={setTags} />
      {tagsError ? <Text testID="tags-error">{tagsError}</Text> : null}
      {error ? <ErrorPanel error={error} /> : null}
      <Pressable accessibilityRole="button" onPress={submit} disabled={saving}>
        <Text>{saving ? 'Saving…' : 'Create item'}</Text>
      </Pressable>
    </View>
  );
}
