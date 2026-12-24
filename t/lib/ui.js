// Server status UI and a browser for every test file (must be torn down even if tests fail)
import ServerStarter from '@mojolicious/server-starter';
import {chromium} from 'playwright';

export async function launchUi() {
  const server = await ServerStarter.newServer();
  await server.launch('perl', ['t/wrappers/ui.pl']);

  const browser = await chromium.launch(process.env.TEST_HEADLESS === '0' ? {headless: false, slowMo: 500} : {});
  const context = await browser.newContext({viewport: {height: 900, width: 1280}});
  const page = await context.newPage();
  const url = server.url().replace(/\/$/, '');

  const errorLogs = [];
  page.on('console', message => {
    if (message.type() === 'error') errorLogs.push(message.text());
  });
  page.on('pageerror', error => errorLogs.push(error.message));

  const teardown = async () => {
    await context.close();
    await browser.close();
    await server.close();
  };

  return {browser, context, errorLogs, page, server, teardown, url};
}
