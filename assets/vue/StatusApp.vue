<template>
  <nav class="navbar navbar-expand status-navbar border-bottom">
    <div class="container">
      <a class="navbar-brand status-brand" href="">
        <img :src="logo" :srcset="`${logo2x} 2x`" alt="Status" />
      </a>
      <span
        role="status"
        :class="['status-state', 'status-live', connected ? 'status-state-active' : 'status-state-warning']"
      >
        {{ connected ? 'Live' : 'Reconnecting' }}
      </span>
      <ul class="navbar-nav align-items-center ms-auto">
        <li class="nav-item me-2">
          <button
            type="button"
            :class="['status-theme-toggle', {'is-dark': isDark}]"
            role="switch"
            :aria-checked="isDark ? 'true' : 'false'"
            aria-label="Dark mode"
            :title="isDark ? 'Switch to light mode' : 'Switch to dark mode'"
            @click="toggleTheme"
          >
            <i class="fa-regular fa-sun" aria-hidden="true"></i>
            <i class="fa-regular fa-moon" aria-hidden="true"></i>
            <span class="status-theme-toggle-knob" aria-hidden="true">
              <i :class="isDark ? 'fa-regular fa-moon' : 'fa-regular fa-sun'"></i>
            </span>
          </button>
        </li>
        <li class="nav-item">
          <button type="button" class="nav-link" title="Reset statistics" @click="reset">Reset</button>
        </li>
        <li class="nav-item">
          <a class="nav-link" :href="config.returnTo">Back to Site</a>
        </li>
      </ul>
    </div>
  </nav>
  <main class="container flex-grow-1">
    <template v-if="data !== null">
      <div class="status-dashboard mt-3">
        <NumberTile label="Requests" :value="data.processed.toLocaleString()" />
        <NumberTile label="Connections" :value="connections.toLocaleString()" :detail="`${active} active`" />
        <WorkersTile :workers="workers" />
        <NumberTile label="Uptime" :value="formatTime(data.now - data.started)" />
        <LineTile id="throughput" label="Throughput" :now="data.now" :samples="samples" :lines="throughput" />
        <LineTile id="latency" label="Latency" :now="data.now" :samples="samples" :lines="latency" />
        <ResponsesTile :stats="data.stats" />
      </div>
      <WorkersTable :workers="workers" />
      <SlowestTable :requests="slowest" />
    </template>
  </main>
  <footer class="container-fluid p-3 mt-4 status-footer">
    <div class="container">
      <div class="row">
        <div class="col-sm align-self-center text-center">
          <b>Status</b> {{ config.version }} with Mojolicious {{ config.mojolicious }} ({{ config.codename }})
        </div>
        <div class="col-sm align-self-center text-center">
          <i class="fa-regular fa-copyright"></i> 2018-2026 Sebastian Riedel and others.
        </div>
        <div class="col-sm align-self-center text-center status-social">
          <a title="GitHub" href="https://github.com/mojolicious/mojo-status"
            ><i class="fa-brands fa-github-alt"></i
          ></a>
          <a title="Mastodon" href="https://fosstodon.org/@mojolicious"><i class="fa-brands fa-mastodon"></i></a>
          <a title="LinkedIn" href="https://www.linkedin.com/groups/8963713/"><i class="fa-brands fa-linkedin"></i></a>
        </div>
      </div>
    </div>
  </footer>
</template>

<script>
import logo2x from '../images/logo-2x.png';
import logo from '../images/logo.png';
import LineTile from './components/LineTile.vue';
import NumberTile from './components/NumberTile.vue';
import ResponsesTile from './components/ResponsesTile.vue';
import SlowestTable from './components/SlowestTable.vue';
import WorkersTable from './components/WorkersTable.vue';
import WorkersTile from './components/WorkersTile.vue';
import {formatTime} from './helpers/format.js';
import {Metrics} from './helpers/metrics.js';

const INTERVAL = 1000;

// The browser reuses connections, and with that workers, so a new one is needed if the worker is blocked
const TIMEOUT = 2000;

// Seconds without an update from a worker, they are expected every second
const BLOCKED = 3;

const rate = value => (value === null ? '–' : `${value.toLocaleString(undefined, {maximumFractionDigits: 1})}/s`);
const time = value => (value === null ? '–' : formatTime(value));

export default {
  name: 'StatusApp',
  components: {LineTile, NumberTile, ResponsesTile, SlowestTable, WorkersTable, WorkersTile},
  props: {config: {type: Object, required: true}},
  data() {
    return {
      connected: true,
      data: null,
      isDark: document.documentElement.dataset.bsTheme === 'dark',
      latency: [
        {format: time, key: 'p50', label: 'p50'},
        {format: time, key: 'p95', label: 'p95'}
      ],
      logo,
      logo2x,
      samples: [],
      throughput: [
        {format: rate, key: 'requests', label: 'requests'},
        {format: rate, key: 'errors', label: 'server errors'}
      ],
      workers: []
    };
  },
  computed: {
    active() {
      return this.workers.reduce((sum, worker) => sum + worker.active, 0).toLocaleString();
    },
    connections() {
      return this.workers.reduce((sum, worker) => sum + worker.connections, 0);
    },
    // Every worker has its own list
    slowest() {
      const seen = new Set();
      return [...this.data.slowest]
        .sort((a, b) => b.time - a.time)
        .filter(({method, path}) => !seen.has(`${method} ${path}`) && seen.add(`${method} ${path}`))
        .slice(0, this.config.slowest);
    }
  },
  created() {
    this.metrics = new Metrics();
    this.polling = false;
    this.timer = null;
  },
  mounted() {
    document.addEventListener('visibilitychange', this.poll);
    this.poll();
  },
  methods: {
    formatTime,
    // Paused while the tab is hidden, so forgotten tabs do not keep the server busy
    async poll() {
      clearTimeout(this.timer);
      if (document.hidden || this.polling) return;

      this.polling = true;
      let delay = INTERVAL;
      try {
        const res = await fetch(this.config.data, {signal: AbortSignal.timeout(TIMEOUT)});
        if (!res.ok) throw new Error(`${res.status} ${res.statusText}`);
        this.update(await res.json());
        this.connected = true;
      } catch (error) {
        this.connected = false;
        console.warn(error);

        // There might be more connections to a blocked worker
        if (error.name === 'TimeoutError') delay = 0;
      }
      this.polling = false;
      this.timer = setTimeout(this.poll, delay);
    },
    async reset() {
      try {
        const body = new URLSearchParams({csrf_token: this.config.csrfToken});
        const res = await fetch(this.config.reset, {body, method: 'POST', signal: AbortSignal.timeout(TIMEOUT)});

        // Most likely an expired session, which comes with a new token
        if (res.status === 403) return location.reload();
      } catch (error) {
        console.warn(error);
      }
      this.poll();
    },
    toggleTheme() {
      this.isDark = !this.isDark;
      const theme = this.isDark ? 'dark' : 'light';
      document.documentElement.dataset.bsTheme = theme;

      // The server renders the right theme on the next request (no flash)
      document.cookie = `mojo_status_theme=${theme}; path=/; max-age=31536000; samesite=lax`;
    },
    update(data) {
      this.metrics.add(data);
      this.samples = this.metrics.samples;
      this.workers = Object.values(data.workers)
        .map(worker => ({
          ...worker,
          cpu: this.metrics.cpu(worker.pid),
          state: worker.seen > BLOCKED ? 'blocked' : worker.active > 0 ? 'active' : 'idle',
          uptime: data.now - worker.started
        }))
        .sort((a, b) => a.started - b.started || a.pid - b.pid);
      this.data = data;
    }
  }
};
</script>
