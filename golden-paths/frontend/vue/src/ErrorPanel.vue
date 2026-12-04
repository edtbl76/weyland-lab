<script setup lang="ts">
// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it. B269.
import type { ApiError } from '../contract/api';

defineProps<{ error: ApiError }>();
</script>

<template>
  <div role="alert" class="error">
    <p>{{ error.body.message }}</p>
    <p>
      <small>{{ error.body.code }}<template v-if="error.body.request_id"> · request {{ error.body.request_id }}</template></small>
    </p>
  </div>
</template>
