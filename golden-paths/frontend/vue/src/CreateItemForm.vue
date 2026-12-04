<script setup lang="ts">
// The create-item form (adapted v2): the backend validates, and a 422's field errors show beside their fields. On
// success it opens the new item. B269.
import { computed, ref } from 'vue';
import { useRouter } from 'vue-router';
import { ApiError, parseTags } from '../contract/api';
import ErrorPanel from './ErrorPanel.vue';
import { useItemsStore } from './stores/items';

const store = useItemsStore();
const router = useRouter();
const name = ref('');
const tags = ref('');
const error = ref<ApiError | null>(null);
const saving = ref(false);
const nameError = computed(() => error.value?.field('name'));
const tagsError = computed(() => error.value?.field('tags'));

async function submit() {
  saving.value = true;
  error.value = null;
  const result = await store.create(name.value, parseTags(tags.value));
  if (result instanceof ApiError) {
    error.value = result;
    saving.value = false;
    return;
  }
  await router.push(`/items/${result.id}`);
}
</script>

<template>
  <form aria-label="New item" novalidate @submit.prevent="submit">
    <label>Name <input v-model="name" name="name" :aria-invalid="Boolean(nameError)" /></label>
    <p v-if="nameError" class="field-error">{{ nameError }}</p>
    <label>Tags (comma-separated) <input v-model="tags" name="tags" :aria-invalid="Boolean(tagsError)" /></label>
    <p v-if="tagsError" class="field-error">{{ tagsError }}</p>
    <ErrorPanel v-if="error" :error="error" />
    <button type="submit" :disabled="saving">{{ saving ? 'Saving…' : 'Create item' }}</button>
  </form>
</template>
