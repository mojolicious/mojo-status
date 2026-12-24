<template>
  <section class="status-panel" aria-label="Workers">
    <div class="status-panel-header">
      <i class="fa-regular fa-circle-dot" aria-hidden="true"></i>
      <strong>{{ workers.length.toLocaleString() }}</strong> {{ workers.length === 1 ? 'worker' : 'workers' }}
    </div>
    <div class="status-table-wrap">
      <table class="status-table table">
        <thead>
          <tr>
            <th>Process ID</th>
            <th>State</th>
            <th>Request</th>
            <th class="status-number">Requests</th>
            <th class="status-number">Connections</th>
            <th class="status-number">CPU</th>
            <th class="status-number" title="Peak resident set size">Memory</th>
            <th class="status-number" title="Delay of the event loop, caused by blocking code">Lag</th>
            <th class="status-number">Uptime</th>
            <th></th>
          </tr>
        </thead>
        <tbody v-for="worker in workers" :key="worker.pid" class="status-item">
          <tr>
            <td>
              <span class="status-token">{{ worker.pid }}</span>
            </td>
            <td>
              <span :class="['status-state', `status-state-${worker.state}`]">{{ worker.state }}</span>
            </td>
            <td class="status-target">
              <template v-if="worker.state === 'blocked'">
                <template v-if="worker.last">
                  <span class="status-elapsed">{{ formatTime(worker.last.time) }}</span>
                  <code>{{ worker.last.request }}</code>
                </template>
              </template>
              <template v-else-if="worker.requests.length > 0">
                <span class="status-elapsed">{{ formatTime(worker.requests[0].time) }}</span>
                <code>{{ formatTarget(worker.requests[0]) }}</code>
                <span v-if="worker.active > 1" class="status-more">
                  +{{ (worker.active - 1).toLocaleString() }} more
                </span>
              </template>
            </td>
            <td class="status-number">{{ worker.processed.toLocaleString() }}</td>
            <td class="status-number">{{ worker.connections.toLocaleString() }}</td>
            <td class="status-number">{{ percent(worker.cpu) }}</td>
            <td class="status-number">{{ formatBytes(worker.rss) }}</td>
            <td :class="['status-number', {'status-slow': worker.lag >= 0.1}]">{{ formatTime(worker.lag) }}</td>
            <td class="status-number">{{ formatTime(worker.uptime) }}</td>
            <td class="status-expand">
              <button
                v-if="worker.requests.length > 0"
                type="button"
                class="status-details-toggle"
                :aria-expanded="expanded.includes(worker.pid) ? 'true' : 'false'"
                :aria-label="expanded.includes(worker.pid) ? 'Hide active requests' : 'Show active requests'"
                @click="toggle(worker.pid)"
              >
                <i class="fa-solid fa-chevron-right" aria-hidden="true"></i>
              </button>
            </td>
          </tr>
          <tr v-if="expanded.includes(worker.pid) && worker.requests.length > 0" class="status-details">
            <td colspan="10">
              <table class="status-table table">
                <thead>
                  <tr>
                    <th>Active request</th>
                    <th>Client</th>
                    <th>Protocol</th>
                    <th class="status-number">Read</th>
                    <th class="status-number">Written</th>
                    <th class="status-number">Time</th>
                    <th>Request ID</th>
                  </tr>
                </thead>
                <tbody>
                  <tr v-for="request in worker.requests" :key="request.request_id">
                    <td class="status-target">
                      <code>{{ formatTarget(request) }}</code>
                    </td>
                    <td>{{ request.client }}</td>
                    <td>{{ request.protocol }}</td>
                    <td class="status-number">{{ formatBytes(request.read) }}</td>
                    <td class="status-number">{{ formatBytes(request.written) }}</td>
                    <td class="status-number">{{ formatTime(request.time) }}</td>
                    <td>
                      <span class="status-token">{{ request.request_id }}</span>
                    </td>
                  </tr>
                  <tr v-if="worker.active > worker.requests.length">
                    <td colspan="7" class="status-more">
                      {{ (worker.active - worker.requests.length).toLocaleString() }} newer requests are not shown
                    </td>
                  </tr>
                </tbody>
              </table>
            </td>
          </tr>
        </tbody>
        <tbody v-if="workers.length === 0">
          <tr>
            <td colspan="10" class="status-empty">
              <i class="fa-solid fa-circle-info" aria-hidden="true"></i> No workers found, only the built-in web servers
              are supported
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>
</template>

<script>
import {formatBytes, formatTarget, formatTime} from '../helpers/format.js';

export default {
  name: 'WorkersTable',
  props: {workers: {type: Array, required: true}},
  data() {
    return {expanded: []};
  },
  methods: {
    formatBytes,
    formatTarget,
    formatTime,
    percent(value) {
      return value === null ? '–' : value.toLocaleString(undefined, {maximumFractionDigits: 0, style: 'percent'});
    },
    toggle(pid) {
      this.expanded = this.expanded.includes(pid)
        ? this.expanded.filter(other => other !== pid)
        : [...this.expanded, pid];
    }
  }
};
</script>
