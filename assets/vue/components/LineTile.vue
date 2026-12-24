<template>
  <article class="status-tile status-chart-tile">
    <div class="status-chart-header">
      <div>
        <div class="status-tile-label">{{ label }}</div>
        <div class="status-chart-totals">
          <div v-for="line in lines" :key="line.key">
            <div class="status-chart-total">{{ current(line) }}</div>
            <div :class="['status-chart-caption', `status-chart-caption-${line.key}`]">{{ line.label }}</div>
          </div>
        </div>
      </div>
      <span>past 5 minutes</span>
    </div>
    <svg
      :id="`${id}-chart`"
      class="status-chart"
      viewBox="0 0 240 72"
      role="img"
      :aria-label="description"
      preserveAspectRatio="none"
    >
      <line class="status-chart-baseline" x1="0" y1="68" x2="240" y2="68"></line>
      <path
        v-for="line in lines"
        :key="line.key"
        :class="['status-chart-line', `status-chart-line-${line.key}`]"
        :d="path(line)"
      ></path>
    </svg>
    <div class="status-chart-axis">
      <span>5 minutes ago</span>
      <span>peak {{ lines[0].format(peak) }}</span>
      <span>now</span>
    </div>
  </article>
</template>

<script>
import {HISTORY} from '../helpers/metrics.js';

export default {
  name: 'LineTile',
  props: {
    id: {type: String, required: true},
    label: {type: String, required: true},
    lines: {type: Array, required: true},
    now: {type: Number, required: true},
    samples: {type: Array, required: true}
  },
  computed: {
    description() {
      return this.lines.map(line => `${line.label} ${this.current(line)}`).join(', ');
    },
    peak() {
      return Math.max(...this.samples.flatMap(sample => this.lines.map(line => sample[line.key] ?? 0)), 0);
    }
  },
  methods: {
    current(line) {
      return line.format(this.samples[this.samples.length - 1]?.[line.key] ?? null);
    },
    // Without data there is a gap in the line
    path({key}) {
      let last = null;
      return this.samples
        .flatMap(sample => {
          if (sample[key] === null) return [];
          const x = 240 - ((this.now - sample.time) / HISTORY) * 240;
          const y = 68 - (sample[key] / (this.peak || 1)) * 64;
          const command = last !== null && sample.time - last <= 10 ? 'L' : 'M';
          last = sample.time;
          return `${command}${x.toFixed(2)},${y.toFixed(2)}`;
        })
        .join(' ');
    }
  }
};
</script>
