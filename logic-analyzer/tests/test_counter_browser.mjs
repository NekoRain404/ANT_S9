// Hardware test: uses a fresh isolated Chromium profile and the board HTTP API.
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
const {chromium} = await import(process.env.PLAYWRIGHT_MODULE || 'playwright');
const target = new URL(process.env.S9_LA_BOARD_URL || 'http://192.168.1.95:8091/');
const source = process.env.S9_LA_SOURCE || 'fpga-counter';
assert.ok(['fpga-counter', 'fpga-counter-ddr'].includes(source));
const label = source === 'fpga-counter-ddr' ? 'FPGA 内部计数器 · 经 DDR · 非外部输入'
  : 'FPGA 内部计数器 · 非外部输入';

// Decode VCD value changes and check every exported sample, not just the declarations.
function verifyVcd(text, frame) {
  assert.ok(text.includes(`$comment ANT S9 Logic Analyzer: ${source} $end`));
  const lanes = Array.from({length:32}, (_, i) => i).filter(i => (frame.config.channel_mask >>> i) & 1);
  for (const lane of lanes) assert.ok(text.includes(`$var wire 1 c${lane} D${lane} $end`));
  const changes = new Map();
  let time;
  for (const line of text.trimEnd().split('\n')) {
    if (line.startsWith('#')) {
      const next = Number(line.slice(1));
      assert.ok(time === undefined || next > time);
      time = next;
      assert.equal(time % frame.period_ns, 0);
      changes.set(time, []);
    } else if (/^[01](c\d+|t)$/.test(line)) {
      changes.get(time).push([line.slice(1), Number(line[0])]);
    }
  }
  const values = new Map();
  for (let i = 0; i < frame.words.length; i++) {
    for (const [id, value] of changes.get(i * frame.period_ns) || []) values.set(id, value);
    assert.equal(lanes.reduce((word, n) => word + values.get(`c${n}`)*2**n, 0), frame.words[i]);
    assert.equal(values.get('t'), Number(i === frame.trigger_index));
  }
  assert.equal(time, frame.words.length * frame.period_ns);
}

const browser = await chromium.launch({headless:true,
  executablePath: process.env.CHROMIUM_EXECUTABLE || undefined,
  args: ['--no-proxy-server'],
});
try {
  const page = await browser.newPage({viewport:{width:1280,height:900}});
  page.setDefaultTimeout(7000);
  const errors=[];
  page.on('pageerror', e => errors.push(e.message));
  page.on('console', m => {
    if (m.type() === 'error' && /Content Security Policy/.test(m.text())) errors.push(m.text());
  });
  const info = page.waitForResponse(r => r.url() === new URL('api/info', target).href);
  await page.goto(target.href);
  assert.deepEqual(await (await info).json(), {source, clock_period_ns:20});
  await page.getByText(label).waitFor();
  const acquire = page.getByRole('button', {name:'采集 FPGA 波形'});
  const request = async () => {
    const pending=page.waitForResponse(r => r.url()===new URL('api/capture',target).href && r.request().method()==='POST');
    await acquire.click();
    const resp=await pending;
    return {status:resp.status(), data:await resp.json()};
  };
  await page.getByRole('button',{name:'全部 32 路'}).click();
  for (const [id,value] of Object.entries({length:'32',pretrigger:'13',decimation:'2','trigger-mask':'0x8','trigger-value':'0x8'})) {
    await page.locator(`#${id}`).fill(value);
  }
  const first = await request();
  assert.equal(first.status,200);
  assert.equal(first.data.source,source);
  assert.equal(first.data.trigger_index,13);
  assert.equal(first.data.period_ns,40);
  assert.equal(first.data.words.length,32);
  assert.equal(first.data.words[13]&8,8);
  for (let i=1;i<32;i++) assert.equal((first.data.words[i]-first.data.words[i-1])>>>0,2);
  await page.getByText('已读取 FPGA 内部计数器波形').waitFor();
  assert.match(await page.locator('#summary').textContent(), /32 路 · 32 样本 · 25 MS\/s · 触发 #13/);
  assert.ok(await page.locator('#scope').isVisible());
  await page.getByRole('button',{name:'放大'}).click();
  assert.equal(await page.locator('#pan').getAttribute('max'),'16');
  await page.getByRole('button',{name:'定位触发'}).click();
  assert.match(await page.locator('#cursor').textContent(),/#13 · 0 ns/);
  for (const ext of ['csv','vcd']) {
    const [download]=await Promise.all([page.waitForEvent('download'),page.getByRole('button',{name:ext.toUpperCase()}).click()]);
    assert.equal(download.suggestedFilename(),`s9-${source}.${ext}`);
    const text=await readFile(await download.path(),'utf8');
    if(ext==='csv') {
      const [header,...rows]=text.trimEnd().split('\n');
      assert.equal(header.split(',')[3], 'source');
      assert.deepEqual(header.split(',').slice(-3),['D29','D30','D31']);
      assert.equal(rows.length,32);
      rows.forEach((row,i) => {
        const cols=row.split(',');
        assert.deepEqual(cols.slice(0,3).map(Number),[i,(i-13)*40,Number(i===13)]);
        assert.equal(cols[3], source);
        assert.equal(cols.slice(4).reduce((word,bit,n)=>word+(Number(bit)*2**n),0),first.data.words[i]);
      });
    } else {
      verifyVcd(text, first.data);
    }
  }
  if(process.env.S9_LA_SCREENSHOT) await page.screenshot({path:process.env.S9_LA_SCREENSHOT});
  await page.locator('#trigger-mask').fill('0x1');
  await page.locator('#trigger-value').fill('0x1');
  const reject=await request();
  assert.equal(reject.status,400);
  assert.match(reject.data.error,/divider may skip/);
  assert.equal('words' in reject.data,false);
  for (const [id,value] of Object.entries({length:'1024',pretrigger:'1023',decimation:'1','trigger-mask':'0','trigger-value':'0'})) {
    await page.locator(`#${id}`).fill(value);
  }
  const full=await request();
  assert.equal(full.status,200);
  assert.equal(full.data.source,source);
  assert.equal(full.data.trigger_index,1023);
  assert.equal(full.data.period_ns,20);
  assert.equal(full.data.words.length,1024);
  for (let i=1;i<1024;i++) assert.equal((full.data.words[i]-full.data.words[i-1])>>>0,1);
  await page.getByText('已读取 FPGA 内部计数器波形').waitFor();
  await page.locator('#marker-b').click();
  await page.locator('#scope').press('Home');
  const delta = await page.locator('#delta').textContent();
  assert.match(delta, /1023 点/);
  await page.locator('#measure-lane').selectOption('0');
  const duty = 100 * full.data.words.slice(0, 1023).reduce((sum, word) => sum + (word & 1), 0) / 1023;
  assert.ok(Math.abs(parseFloat(await page.locator('#duty').textContent()) - duty) < 0.0051);

  const [session] = await Promise.all([page.waitForEvent('download'), page.locator('#session-save').click()]);
  const path = await session.path();
  assert.deepEqual(JSON.parse(await readFile(path, 'utf8')).frame, full.data);
  const localCaptureRequests = [];
  await page.route('**/api/capture', route => {
    localCaptureRequests.push(route.request().method());
    return route.abort();
  });
  await page.reload();
  await page.locator('#session-file').setInputFiles(path);
  await page.locator('#record-source').getByText(/离线回放.*FPGA 内部计数器/).waitFor();
  assert.equal(await page.locator('#delta').textContent(), delta);
  assert.equal(await page.locator('#measure-lane').inputValue(), '0');
  console.log('PASS: A/B interval, D0 sampled duty and lossless .s9la export/replay on a real board capture.');

  await page.locator('#example').click();
  await page.locator('#record-source').getByText(/模拟样例/).waitFor();
  assert.equal(await page.locator('#events tbody tr').count(), 7);
  await page.locator('#event-filter').fill('NACK');
  assert.equal(await page.locator('#events tbody tr').count(), 1);
  await page.locator('#events tbody button').click();
  assert.match(await page.locator('#delta').textContent(), /Δt.*µs/);
  assert.deepEqual(localCaptureRequests, []);
  if (process.env.S9_WORKBENCH_SCREENSHOT) await page.screenshot({path: process.env.S9_WORKBENCH_SCREENSHOT});
  console.log('PASS: Board-served I²C synthetic example, NACK filtering and navigation; replay and example never use the capture API.');
  assert.deepEqual(errors,[]);
  console.log(`PASS: Chromium verified ${source} live 32-channel counter at 25/50 MS/s, 1024-point rendering and every exported CSV/VCD sample.`);
} finally {
  await browser.close();
}
