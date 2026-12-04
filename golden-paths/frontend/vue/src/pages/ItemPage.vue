<script setup lang="ts">
// The detail route (adapted v2): the :id param (a route prop), its loading and error states, the item and its tags.
import { storeToRefs } from 'pinia';
import { watch } from 'vue';
import ErrorPanel from '../ErrorPanel.vue';
import { useItemsStore } from '../stores/items';

const props = defineProps<{ id: string }>();
const store = useItemsStore();
const { item } = storeToRefs(store);
watch(
  () => props.id,
  (id) => void store.loadItem(id),
  { immediate: true },
);
</script>

<template>
  <p><RouterLink to="/items">All items</RouterLink></p>
  <p v-if="item.state === 'loading'" role="status">Loading item…</p>
  <ErrorPanel v-else-if="item.state === 'error'" :error="item.error" />
  <article v-else :data-testid="`item-${item.data.id}`">
    <h1>{{ item.data.name }}</h1>
    <ul v-if="item.data.tags.length > 0" aria-label="Tags">
      <li v-for="tag in item.data.tags" :key="tag">{{ tag }}</li>
    </ul>
    <p v-else>No tags.</p>
  </article>
</template>
