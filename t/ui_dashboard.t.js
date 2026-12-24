#!/usr/bin/env node
import {launchUi} from './lib/ui.js';
import t from 'tap';

const tile = (page, label) => page.locator('.status-tile', {has: page.getByText(label, {exact: true})});
const workers = page => page.getByRole('region', {name: 'Workers'});
const slowest = page => page.getByRole('region', {name: 'Slowest requests'});
const isData = res => res.url().endsWith('/mojo-status.json');

const request = (path, time, extra = {}) => ({
  client: '127.0.0.1',
  method: 'GET',
  path,
  protocol: 'http',
  query: '',
  read: 100,
  request_id: `${path}-${time}`,
  started: 1000,
  status: 200,
  time,
  worker: 1,
  written: 2048,
  ...extra
});
const worker = (pid, extra = {}) => ({
  active: 0,
  connections: 0,
  cpu: 0,
  lag: 0.001,
  last: null,
  pid,
  processed: 10,
  requests: [],
  rss: 52428800,
  seen: 0,
  started: 1000 + pid,
  ...extra
});
const data = (extra = {}) => ({
  latency: Array(40).fill(0),
  now: 100000,
  processed: 0,
  slowest: [],
  started: 1000,
  stats: {client_error: 0, info: 0, redirect: 0, server_error: 0, started: 1000, success: 0},
  workers: {},
  ...extra
});

// Page with a new response for every poll, the last one is repeated
async function mock(context, url, responses) {
  const page = await context.newPage();
  let poll = 0;
  page.polls = () => poll;
  await page.clock.install();
  await page.clock.pauseAt(Date.now() + 60000);
  await page.route(/\/mojo-status\.json$/, route => {
    const response = responses[Math.min(poll++, responses.length - 1)];
    return response === null ? route.abort() : route.fulfill({json: response});
  });
  await Promise.all([page.waitForEvent('requestfinished', {predicate: isData}), page.goto(`${url}/mojo-status`)]);
  await page.locator('.status-dashboard').waitFor();
  page.next = async () => {
    const before = poll;
    while (poll === before) {
      await page.clock.runFor(1000);
      await page.waitForTimeout(20);
    }
    await page.waitForTimeout(50);
  };
  return page;
}

t.test('Server status UI', async t => {
  const {context, errorLogs, page, teardown, url} = await launchUi();

  try {
    await t.test('Live updates from a real server', async t => {
      await page.goto(`${url}/mojo-status`);
      await page.locator('.status-dashboard').waitFor();
      t.equal(await page.title(), 'Server Status');

      for (const code of [200, 302, 404, 500, 500]) await fetch(`${url}/code/${code}`, {redirect: 'manual'});
      await tile(page, 'Responses')
        .locator('.status-responses-server dd', {hasText: /^\s*2\s/})
        .waitFor();
      const legend = await tile(page, 'Responses').innerText();
      t.match(legend, /Redirect\s+1\s/);
      t.match(legend, /Client error\s+1\s/);
      t.match(legend, /Server error\s+2\s/);
      t.match(await slowest(page).innerText(), /GET \/code\/500/);
      t.equal(await workers(page).locator('.status-item').count(), 1);
    });

    await t.test('Active request', async t => {
      const controller = new AbortController();
      const hanging = fetch(`${url}/hang?foo=<b>bar`, {signal: controller.signal}).catch(() => {});
      await workers(page).getByText('active', {exact: true}).waitFor();
      t.match(await workers(page).innerText(), /GET \/hang\?foo=%3Cb%3Ebar/);

      const toggle = workers(page).getByRole('button', {name: 'Show active requests'});
      await toggle.click();
      t.match(await workers(page).locator('.status-details').innerText(), /127\.0\.0\.1\s+http/);
      await workers(page).getByRole('button', {name: 'Hide active requests'}).click();
      t.equal(await workers(page).locator('.status-details').count(), 0);

      controller.abort();
      await hanging;
      await workers(page).getByText('idle', {exact: true}).waitFor();
    });

    await t.test('Reset', async t => {
      await page.getByRole('button', {name: 'Reset'}).click();
      await tile(page, 'Requests').getByText('0', {exact: true}).waitFor();
      t.equal(await slowest(page).count(), 0);
    });

    await t.test('Dark mode', async t => {
      const theme = () => page.getAttribute('html', 'data-bs-theme');
      t.equal(await theme(), 'light');
      await page.getByRole('switch', {name: 'Dark mode'}).click();
      t.equal(await theme(), 'dark');
      await page.reload();
      t.equal(await theme(), 'dark', 'rendered by the server');
    });

    await t.test('Back to site', async t => {
      await page.getByRole('link', {name: 'Back to Site'}).click();
      t.equal(new URL(page.url()).pathname, '/home');
    });

    await t.test('Rates and latency', async t => {
      const latency = Array(40).fill(0);
      const slow = [...latency];
      [slow[10], slow[30]] = [90, 10];
      const page = await mock(context, url, [
        data(),
        data({
          latency: slow,
          now: 100002,
          processed: 100,
          stats: {client_error: 0, info: 0, redirect: 0, server_error: 20, started: 1000, success: 80}
        })
      ]);
      t.match(await tile(page, 'Throughput').innerText(), /–/, 'one response is not enough');
      await page.next();
      const throughput = await tile(page, 'Throughput').innerText();
      t.match(throughput, /50\/s\s+requests/);
      t.match(throughput, /10\/s\s+server errors/);

      // 0.0001 * 2 ** (10.5 / 2) and 0.0001 * 2 ** (30.5 / 2)
      const text = await tile(page, 'Latency').innerText();
      t.match(text, /3\.8 ms\s+p50/);
      t.match(text, /3\.9 s\s+p95/);
      await page.close();
    });

    await t.test('Restarted server', async t => {
      const page = await mock(context, url, [
        data({processed: 500}),
        data({now: 100001, processed: 510}),
        data({now: 100002, processed: 0, started: 100001}),
        data({now: 100003, processed: 1, started: 100001}),
        data({now: 50000, processed: 5, started: 100001}),
        data({now: 50001, processed: 8, started: 100001})
      ]);
      await page.next();
      t.match(await tile(page, 'Throughput').innerText(), /10\/s\s+requests/);
      await page.next();
      await page.next();
      t.match(await tile(page, 'Throughput').innerText(), /\s1\/s\s+requests/, 'no negative rate');
      await page.next();
      await page.next();
      t.match(await tile(page, 'Throughput').innerText(), /\s3\/s\s+requests/, 'clock was adjusted');
      await page.close();
    });

    await t.test('Workers', async t => {
      const requests = [request('/first', 2.5), request('/second', 0.1)];
      const response = (now, cpu) =>
        data({
          now,
          workers: {
            1: worker(1),
            2: worker(2, {active: 5, connections: 7, cpu, requests}),
            3: worker(3, {last: {request: 'GET /stuck', time: 12}, seen: 12.5})
          }
        });
      const page = await mock(context, url, [response(100000, 1), response(100002, 2)]);
      await page.next();
      const rows = await workers(page).locator('.status-item').allInnerTexts();
      t.equal(rows.length, 3);
      t.match(rows[0], /idle/);
      t.match(rows[1], /active\s+2\.5 s\s*GET \/first\s*\+4 more/);
      t.match(rows[1], /50%\s+50 MiB/);
      t.match(rows[2], /blocked\s+12 s\s*GET \/stuck/);
      t.match(await tile(page, 'Workers').innerText(), /2\s+\/ 3 busy/);
      t.equal(await tile(page, 'Workers').getAttribute('title'), '1 idle, 1 active, 1 blocked');
      t.match(await tile(page, 'Connections').innerText(), /7\s+5 active/);
      t.equal(await page.locator('.status-workers-blocked').count(), 1);

      await workers(page).getByRole('button', {name: 'Show active requests'}).click();
      t.match(await workers(page).locator('.status-details').innerText(), /3 newer requests are not shown/);
      await page.close();
    });

    await t.test('Slowest requests of all workers', async t => {
      const page = await mock(context, url, [
        data({
          slowest: [
            request('/a', 1),
            request('/b', 6, {status: 500}),
            request('/a', 3),
            ...[0.5, 0.4, 0.3, 0.2].map(time => request(`/${time}`, time)),
            request('/c', 2, {status: null})
          ]
        })
      ]);
      const rows = await slowest(page).locator('tbody tr').allInnerTexts();
      t.equal(rows.length, 5, 'limited by the slowest option');
      t.match(rows[0], /6 s\s+GET \/b\s+500/);
      t.match(rows[1], /3 s\s+GET \/a\s+200/, 'only the slowest one for every path');
      t.match(rows[2], /2 s\s+GET \/c\s+closed/);
      await page.close();
    });

    await t.test('Connection problems', async t => {
      const page = await mock(context, url, [data(), null, data({now: 100002})]);
      t.equal(await page.getByRole('status').innerText(), 'Live');
      await page.next();
      t.equal(await page.getByRole('status').innerText(), 'Reconnecting');
      await page.next();
      t.equal(await page.getByRole('status').innerText(), 'Live');
      t.match(await workers(page).innerText(), /No workers found/);
      await page.close();
    });

    await t.test('Paused while hidden', async t => {
      const page = await mock(context, url, [data()]);
      const hide = hidden =>
        page.evaluate(value => {
          Object.defineProperty(document, 'hidden', {configurable: true, value});
          document.dispatchEvent(new Event('visibilitychange'));
        }, hidden);
      await hide(true);
      const polls = page.polls();
      await page.clock.runFor(10000);
      await page.waitForTimeout(100);
      t.equal(page.polls(), polls, 'no requests');
      await hide(false);
      await page.waitForTimeout(200);
      t.equal(page.polls(), polls + 1, 'updated right away');
      await page.close();
    });

    t.same(errorLogs, [], 'no console errors');
  } finally {
    await teardown();
  }
});
