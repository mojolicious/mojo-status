<template>
  <article class="status-tile status-number-tile">
    <div class="status-tile-label">{{ label }}</div>
    <div class="status-tile-value">
      {{ value }} <span v-if="detail" class="status-tile-detail">{{ detail }}</span>
    </div>
  </article>
</template>

<script>
export default {
  name: 'NumberTile',
  props: {
    detail: {type: String, default: null},
    label: {type: String, required: true},
    value: {type: String, required: true}
  }
};
</script>
