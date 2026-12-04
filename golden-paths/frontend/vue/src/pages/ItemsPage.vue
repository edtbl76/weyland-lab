<script setup lang="ts">
// The list route (adapted v2): loading, empty and error states, the items as links, and the create form. B269.
import { storeToRefs } from 'pinia';
import CreateItemForm from '../CreateItemForm.vue';
import ErrorPanel from '../ErrorPanel.vue';
import { useItemsStore } from '../stores/items';

const store = useItemsStore();
const { list } = storeToRefs(store);
void store.loadList();
</script>

<template>
  <h1>Items</h1>
  <p v-if="list.state === 'loading'" role="status">Loading items…</p>
  <ErrorPanel v-else-if="list.state === 'error'" :error="list.error" />
  <p v-else-if="list.data.items.length === 0">No items yet.</p>
  <ul v-else>
    <li v-for="item in list.data.items" :key="item.id" :data-testid="`item-${item.id}`">
      <RouterLink :to="`/items/${item.id}`">{{ item.name }}</RouterLink>
    </li>
  </ul>
  <h2>New item</h2>
  <CreateItemForm />
</template>
