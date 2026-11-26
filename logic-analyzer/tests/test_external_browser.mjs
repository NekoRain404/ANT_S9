// Loopback fixture for the external HTTP contract; no FPGA or probe access.
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {readFile} from 'node:fs/promises';
import {createServer} from 'node:http';
const {chromium} = await import(process.env.PLAYWRIGHT_MODULE || 'playwright');

const source = 'fpga-external-ddr';
const periods = [5, 10, 20];
const apiCalls = [];
let failNext = false;
const assets = new Map([
  ['/', ['index.html', 'text/html']], ['/styles.css', ['styles.css', 'text/css']],
  ['/app.mjs', ['app.mjs', 'text/javascript']], ['/waveform.mjs', ['waveform.mjs', 'text/javascript']],
  ['/analysis.mjs', ['analysis.mjs', 'text/javascript']], ['/scope.mjs', ['scope.mjs', 'text/javascript']],
]);
const server = createServer(async (req, res) => {
  const json = (status, body) => {
    res.writeHead(status, {'Content-Type': 'application/json'});
    res.end(JSON.stringify(body));
  };
  if (req.url === '/api/info') return json(200, {source, sample_periods_ns: periods, timing: 'nominal'});
  if (req.url === '/api/capture' && req.method === 'POST') {
    let body = '';
    for await (const part of req) body += part;
    const config = JSON.parse(body);
    apiCalls.push(config);
    if (failNext) {
      failNext = false;
      return json(504, {error: 'trigger timed out; acquisition was cancelled, try again'});
    }
    const count = config.channel_mask.toString(2).replaceAll('0', '').length;
    const period_ns = periods[count <= 8 ? 0 : count <= 16 ? 1 : 2];
    const words = Array.from({length: config.length}, (_, i) => i === config.pretrigger ? config.trigger_value : 0);
    return json(200, {source, period_ns, trigger_index: config.pretrigger, config, words});
  }
  if (!assets.has(req.url)) return json(404, {});
  const [file, type] = assets.get(req.url);
  const data = await readFile(new URL(`../software/linux/static/${file}`, import.meta.url));
  res.writeHead(200, {'Content-Type': type + '; charset=utf-8'});
  res.end(data);
});
server.listen(0, '127.0.0.1');
let browser;
try {
  await once(server, 'listening');
  browser = await chromium.launch({headless: true, executablePath: process.env.CHROMIUM_EXECUTABLE || undefined});
  const page = await browser.newPage({viewport: {width: 1280, height: 900}});
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.goto(`http://127.0.0.1:${server.address().port}/`);
  await page.getByRole('button', {name: '采集外部波形'}).waitFor({timeout: 3000});
  assert.match(await page.locator('#source').textContent(), /外部输入/);
  assert.ok(await page.locator('#decimation').isDisabled());
  assert.equal(await page.locator('#rate').textContent(), '标称 100 MS/s');
  await page.getByRole('button', {name: '前 8 路'}).click();
  assert.equal(await page.locator('#rate').textContent(), '标称 200 MS/s');
  await page.locator('#channels').getByText('D31', {exact: true}).click();
  assert.equal(await page.locator('#rate').textContent(), '标称 100 MS/s');
  await page.getByRole('button', {name: '全部 32 路'}).click();
  assert.equal(await page.locator('#rate').textContent(), '标称 50 MS/s');
  await page.locator('#length').fill('3');
  await page.locator('#pretrigger').fill('1');
  await page.locator('#trigger-mask').fill('80000000');
  await page.locator('#trigger-value').fill('80000000');
  const acquire = () => page.getByRole('button', {name: '采集外部波形'}).click();
  failNext = true;
  await acquire();
  await page.getByText(/acquisition was cancelled/).waitFor();
  assert.ok(await page.locator('#csv').isDisabled());
  await acquire();
  await page.getByText('已读取 FPGA 外部输入波形').waitFor();
  assert.deepEqual(apiCalls, Array(2).fill({length: 3, pretrigger: 1, divider: 0,
    channel_mask: 0xffffffff, trigger_mask: 0x80000000, trigger_value: 0x80000000}));
  assert.match(await page.locator('#summary').textContent(), /32 路 · 3 样本 · 标称 50 MS\/s · 触发 #1/);
  assert.equal(await page.locator('#bus').textContent(), '0x80000000');
  assert.ok(await page.locator('#scope').isVisible());
  for (const ext of ['csv', 'vcd']) {
    const [download] = await Promise.all([
      page.waitForEvent('download'), page.getByRole('button', {name: ext.toUpperCase()}).click(),
    ]);
    assert.equal(download.suggestedFilename(), `s9-${source}.${ext}`);
    const output = await readFile(await download.path(), 'utf8');
    if (ext === 'csv') {
      assert.match(output, /^index,time_from_trigger_ns,trigger,source,timebase,D0,/);
      assert.match(output, /\n1,0,1,fpga-external-ddr,nominal,(?:0,){31}1\n/);
    } else {
      assert.match(output, /\$comment ANT S9 Logic Analyzer: fpga-external-ddr \(nominal timebase\) \$end/);
      assert.match(output, /#20\n1c31\n1t\n/);
    }
  }
  assert.deepEqual(errors, []);
  console.log('PASS: loopback external Chromium: adaptive profiles, retry, external waveform and nominal exports');
} finally {
  await browser?.close();
  server.close();
}
