// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it. B270.
import { Text, View } from 'react-native';
import type { ApiError } from '../contract/api';

export function ErrorPanel({ error }: { error: ApiError }) {
  return (
    <View accessibilityRole="alert">
      <Text>{error.body.message}</Text>
      <Text>
        {error.body.code}
        {error.body.request_id ? ` · request ${error.body.request_id}` : ''}
      </Text>
    </View>
  );
}
