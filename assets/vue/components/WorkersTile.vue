<template>
  <article class="status-tile status-number-tile status-workers-tile" :title="description">
    <div class="status-tile-label">Workers</div>
    <div class="status-tile-value">
      {{ busy.toLocaleString() }}
      <span class="status-tile-detail">/ {{ workers.length.toLocaleString() }} busy</span>
    </div>
    <svg id="workers-gauge" class="status-workers-arc" viewBox="14 0 92 72" role="img" :aria-label="description">
      <path
        v-for="(d, i) in segments"
        :key="i"
        :class="['status-workers-segment', {[`status-workers-${states[i]}`]: states[i]}]"
        :d="d"
      ></path>
    </svg>
  </article>
</template>

<script>
// Gauge geometry, a 240 degree arc open at the bottom
const [CX, CY, R, START, SWEEP] = [60, 40, 34, 150, 240];
const point = angle => {
  const rad = (angle * Math.PI) / 180;
  return [CX + R * Math.cos(rad), CY + R * Math.sin(rad)];
};
const arc = (from, to) => {
  const [[x1, y1], [x2, y2]] = [point(from), point(to)];
  return `M${x1},${y1} A${R},${R} 0 ${to - from > 180 ? 1 : 0} 1 ${x2},${y2}`;
};

export default {
  name: 'WorkersTile',
  props: {workers: {type: Array, required: true}},
  computed: {
    busy() {
      return this.workers.length - this.count('idle');
    },
    description() {
      return ['idle', 'active', 'blocked'].map(state => `${this.count(state).toLocaleString()} ${state}`).join(', ');
    },
    // One for every worker, or an empty arc without any
    segments() {
      const total = Math.max(this.workers.length, 1);
      const size = SWEEP / total;
      const gap = Math.min(4, size * 0.25);
      return Array.from({length: total}, (_, i) => arc(START + i * size + gap / 2, START + (i + 1) * size - gap / 2));
    },
    // Fills up from one side, since it does not matter which worker is busy
    states() {
      return ['blocked', 'active'].flatMap(state => Array(this.count(state)).fill(state));
    }
  },
  methods: {
    count(state) {
      return this.workers.filter(worker => worker.state === state).length;
    }
  }
};
</script>
