// Optional isolated Chromium test; does not touch an existing browser/profile.
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {readFile} from 'node:fs/promises';
import {createInterface} from 'node:readline';
import {fileURLToPath} from 'node:url';
const {chromium} = await import(process.env.PLAYWRIGHT_MODULE || 'playwright');

const preview = fileURLToPath(new URL('../software/linux/preview.py', import.meta.url));
const server = spawn('python3', [preview, '--demo', '--port', '0'], {stdio: ['ignore', 'pipe', 'ignore']});
const lines = createInterface({input: server.stdout});
let browser;
try {
  const {value} = await lines[Symbol.asyncIterator]().next();
  const match = value?.match(/http:\/\/127\.0\.0\.1:\d+\//);
  assert.ok(match, 'preview did not print its loopback URL');
  browser = await chromium.launch({headless: true, executablePath: process.env.CHROMIUM_EXECUTABLE || undefined});
  const page = await browser.newPage({viewport: {width: 1280, height: 900}});
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', entry => {
    if (entry.type() === 'error' && /Content Security Policy/.test(entry.text())) errors.push(entry.text());
  });
  await page.goto(match[0]);
  await page.getByRole('button', {name: '全部 32 路'}).click();
  await page.locator('#trigger-mask').fill('80000000');
  await page.locator('#trigger-value').fill('80000000');
  await page.getByRole('button', {name: '采集模拟波形'}).click();
  await page.getByText('已生成模拟波形').waitFor();
  assert.match(await page.locator('#summary').textContent(), /32 路 · 512 样本 · 1 MS\/s · 触发 #128/);
  assert.match(await page.locator('#bus').textContent(), /^0x[89A-F]/);
  assert.ok(await page.locator('#scope').isVisible());

  await page.getByRole('button', {name: '放大'}).click();
  assert.equal(await page.locator('#pan').getAttribute('max'), '256');
  await page.locator('#pan').press('End');
  assert.equal(await page.locator('#pan').inputValue(), '256');
  await page.locator('#scope').click({position: {x: 126, y: 64}});
  assert.doesNotMatch(await page.locator('#cursor').textContent(), /#128\b/);
  await page.getByRole('button', {name: '定位触发'}).click();
  assert.match(await page.locator('#cursor').textContent(), /#128 · 0 ns/);
  await page.getByRole('button', {name: '全览'}).click();
  assert.ok(await page.locator('#pan').isDisabled());

  for (const ext of ['csv', 'vcd']) {
    const [download] = await Promise.all([
      page.waitForEvent('download'), page.getByRole('button', {name: ext.toUpperCase()}).click(),
    ]);
    assert.equal(download.suggestedFilename(), `s9-demo.${ext}`);
    const content = await readFile(await download.path(), 'utf8');
    if (ext === 'csv') {
      assert.equal(content.trimEnd().split('\n').length, 513);
      assert.match(content, /\n128,0,1,.*?,1\n/);
    } else {
      assert.match(content, /\$var wire 1 c31 D31 \$end/);
      assert.match(content, /#128000\n[^#]*\n1t\n/);
    }
  }
  if (process.env.S9_LA_SCREENSHOT) await page.screenshot({path: process.env.S9_LA_SCREENSHOT});
  await page.locator('#pretrigger').fill('512');
  await page.getByRole('button', {name: '采集模拟波形'}).click();
  await page.getByText('采集失败：pretrigger must be less than length').waitFor();
  await page.locator('#length').fill('1024');
  await page.locator('#pretrigger').fill('1023');
  await page.locator('#decimation').fill('65536');
  await page.getByRole('button', {name: '采集模拟波形'}).click();
  await page.getByText('已生成模拟波形').waitFor();
  await page.locator('#scope').press('Home');
  assert.match(await page.locator('#cursor').textContent(), /#0 · -1340\.86656 ms/);
  await page.setViewportSize({width: 390, height: 844});
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  assert.deepEqual(errors, []);
  console.log('PASS: Chromium 32-channel capture, zoom/pan, trigger cursor, downloads and mobile layout');
} finally {
  lines.close();
  server.kill();
  await browser?.close();
}
