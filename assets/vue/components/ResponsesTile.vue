<template>
  <article class="status-tile status-responses-tile">
    <div class="status-tile-label">Responses</div>
    <div class="status-responses-track" aria-hidden="true">
      <div
        v-for="part in parts"
        :key="part.key"
        :class="['status-responses-bar', `status-responses-${part.key}`]"
        :style="{flexGrow: part.count}"
      ></div>
    </div>
    <dl class="status-responses-legend">
      <div v-for="part in parts" :key="part.key" :class="`status-responses-${part.key}`">
        <dt>{{ part.label }}</dt>
        <dd>
          {{ part.count.toLocaleString() }} <span>{{ part.percent }}</span>
        </dd>
      </div>
    </dl>
  </article>
</template>

<script>
export default {
  name: 'ResponsesTile',
  props: {stats: {type: Object, required: true}},
  computed: {
    parts() {
      const {client_error: client, info, redirect, server_error: server, success} = this.stats;
      const total = client + info + redirect + server + success;
      return [
        {count: info + success, key: 'success', label: 'Success'},
        {count: redirect, key: 'redirect', label: 'Redirect'},
        {count: client, key: 'client', label: 'Client error'},
        {count: server, key: 'server', label: 'Server error'}
      ].map(part => ({
        ...part,
        percent: (part.count / Math.max(total, 1)).toLocaleString(undefined, {
          maximumFractionDigits: 1,
          style: 'percent'
        })
      }));
    }
  }
};
</script>
