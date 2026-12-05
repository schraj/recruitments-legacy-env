// Tiny Playwright check run from the runner after the action: staff login through the fake CAS, and the home page.
const { chromium } = require('playwright');

(async () => {
  const browser = await chromium.launch();
  const context = await browser.newContext({ ignoreHTTPSErrors: true });
  const page = await context.newPage();
  let failed = 0;

  const login = await page.goto(
    'https://localhost/cas/devlogin?username=admin01&returnUrl=/Authorized/AdminIndex.aspx&app=http://localhost');
  const status = login ? login.status() : 0;
  console.log(`devlogin admin01 -> HTTP ${status} at ${page.url()}`);
  if (status !== 200 || !page.url().includes('AdminIndex')) { console.log('FAIL staff login'); failed++; }

  const home = await page.goto('http://localhost/');
  console.log(`home -> HTTP ${home ? home.status() : 0} at ${page.url()}`);
  if (!home || home.status() !== 200) { console.log('FAIL home'); failed++; }

  await browser.close();
  console.log(failed ? `${failed} check(s) failed` : 'Playwright checks passed');
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
