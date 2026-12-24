<template>
  <section v-if="requests.length > 0" class="status-panel" aria-label="Slowest requests">
    <div class="status-panel-header">
      <i class="fa-regular fa-clock" aria-hidden="true"></i> <strong>Slowest</strong> requests
    </div>
    <div class="status-table-wrap">
      <table class="status-table table">
        <thead>
          <tr>
            <th class="status-number">Time</th>
            <th>Request</th>
            <th>Status</th>
            <th>Client</th>
            <th>Process ID</th>
            <th>Started</th>
            <th>Request ID</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="request in requests" :key="formatTarget(request)">
            <td :class="['status-number', {'status-slow': request.time >= 5}]">{{ formatTime(request.time) }}</td>
            <td class="status-target">
              <code>{{ formatTarget(request) }}</code>
            </td>
            <td>
              <span :class="['status-state', color(request.status)]">{{ request.status ?? 'closed' }}</span>
            </td>
            <td>{{ request.client }}</td>
            <td>
              <span class="status-token">{{ request.worker }}</span>
            </td>
            <td class="status-time">{{ new Date(request.started * 1000).toLocaleString() }}</td>
            <td>
              <span class="status-token">{{ request.request_id }}</span>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>
</template>

<script>
import {formatTarget, formatTime} from '../helpers/format.js';

export default {
  name: 'SlowestTable',
  props: {requests: {type: Array, required: true}},
  methods: {
    // The client was gone before there was a response without a status
    color(status) {
      if (status === null) return 'status-state-idle';
      if (status >= 500) return 'status-state-blocked';
      if (status >= 400) return 'status-state-warning';
      return 'status-state-success';
    },
    formatTarget,
    formatTime
  }
};
</script>
