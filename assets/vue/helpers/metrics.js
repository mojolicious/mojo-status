// Everything the server sends is a running total, so rates come from the difference between two responses

// Seconds of history to show in charts, and to look back for values that need more than a single second of data
export const HISTORY = 300;
const WINDOW = 5;

// Latency buckets grow by the square root of 2, starting with 0.1 milliseconds (same as in the Perl code)
export function percentile(buckets, fraction) {
  const total = buckets.reduce((sum, count) => sum + count, 0);
  if (total === 0) return null;
  let seen = 0;
  const i = buckets.findIndex(count => (seen += count) >= total * fraction);
  return 0.0001 * 2 ** ((i + 0.5) / 2);
}

export class Metrics {
  constructor() {
    this.recent = [];
    this.samples = [];
  }

  add(data) {
    const last = this.recent[this.recent.length - 1];

    // Start over after a restart, a reset, if the clock was adjusted, or if the tab was hidden, instead of averaging over
    // the whole time
    if (last !== undefined) {
      const reset = data.stats.started !== last.stats.started;
      const restarted = data.started !== last.started || reset || data.now <= last.now;
      if (restarted) this.samples = [];
      if (restarted || data.now - last.now > 10 || data.processed < last.processed) this.recent = [];
    }

    this.recent = [...this.recent.filter(other => data.now - other.now <= WINDOW + 0.5), data];
    const first = this.recent[0];
    if (first === data) return;

    const seconds = data.now - first.now;
    const latency = data.latency.map((count, i) => count - first.latency[i]);
    const sample = {
      errors: (data.stats.server_error - first.stats.server_error) / seconds,
      p50: percentile(latency, 0.5),
      p95: percentile(latency, 0.95),
      requests: (data.processed - first.processed) / seconds,
      time: data.now
    };
    this.samples = [...this.samples.filter(other => data.now - other.time <= HISTORY), sample];
  }

  // Workers update their numbers once per second, which is not in sync with our requests
  cpu(pid) {
    const [first, last] = [this.recent[0], this.recent[this.recent.length - 1]].map(data => {
      const worker = data?.workers[pid];
      return worker && {cpu: worker.cpu, started: worker.started, time: data.now - worker.seen};
    });
    if (!first || !last || first.started !== last.started || last.time - first.time < 0.5) return null;
    return Math.max((last.cpu - first.cpu) / (last.time - first.time), 0);
  }
}
