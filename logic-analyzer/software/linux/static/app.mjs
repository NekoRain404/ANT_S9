import {channels, csv, exampleSource, externalSource, vcd, zoomWindow} from './waveform.mjs';
import {decodeI2C, exampleI2C, makeSession, measure, measureLane, nameLimit, parseSession,
  sessionLimit, validateFrame, validateNames} from './analysis.mjs';
import {geometry, paintOverview, paintScope, rowHeight} from './scope.mjs';

const $ = id => document.getElementById(id);
const inputs = [];
for (let i = 0; i < 32; i++) {
  const label = document.createElement('label');
  const input = document.createElement('input');
  input.type = 'checkbox';
  input.checked = i < 16;
  inputs.push(input);
  label.append(input, `D${i}`);
  $('channels').append(label);
}
for (const preset of document.querySelectorAll('[data-lanes]')) {
  preset.addEventListener('click', () => {
    inputs.forEach((input, i) => { input.checked = i < +preset.dataset.lanes; });
    updateRate();
  });
}
$('channels').addEventListener('change', updateRate);
const channelMask = () => inputs.reduce((mask, input, i) => mask + (input.checked ? 2 ** i : 0), 0);

const rateText = period => `${(1000 / period).toLocaleString(undefined, {maximumSignificantDigits: 5})} MS/s`;
const hex = word => `0x${word.toString(16).toUpperCase().padStart(8, '0')}`;
function timeText(ns, exact = false) {
  const format = (value, decimals) => Number(exact ? value.toFixed(decimals) : value.toPrecision(5));
  if (Math.abs(ns) >= 1e6) return `${format(ns / 1e6, 6)} ms`;
  if (Math.abs(ns) >= 1000) return `${format(ns / 1000, 3)} µs`;
  return `${ns} ns`;
}
const sourceLabels = new Map([
  ['demo', '模拟数据 · 未连接 FPGA'],
  ['fpga-counter', 'FPGA 内部计数器 · 非外部输入'],
  ['fpga-counter-ddr', 'FPGA 内部计数器 · 经 DDR · 非外部输入'],
  [externalSource, 'FPGA 外部输入 · 经 DDR · 标称时基'],
]);
let backend;
function externalPeriod(mask) {
  const count = channels(mask).length;
  return count ? backend.sample_periods_ns[count <= 8 ? 0 : count <= 16 ? 1 : 2] : 0;
}
function updateRate() {
  $('lane-count').value = `${channels(channelMask()).length}/32`;
  const input = $('decimation');
  if (backend?.source === externalSource) {
    const period = externalPeriod(channelMask());
    $('rate').value = period ? `标称 ${rateText(period)}` : '—';
  } else {
    $('rate').value = backend && input.validity.valid ? rateText(backend.clock_period_ns * +input.value) : '—';
  }
}
function validTimebase(info) {
  if (info.source !== externalSource) return Number.isFinite(info.clock_period_ns) && info.clock_period_ns > 0;
  const periods = info.sample_periods_ns;
  return info.timing === 'nominal' && Array.isArray(periods) && periods.length === 3 &&
    periods.every((p, i) => Number.isSafeInteger(p) && p > 0 && (i === 0 || p > periods[i - 1]));
}
$('decimation').addEventListener('input', updateRate);
async function connect() {
  try {
    const response = await fetch('/api/info');
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const info = await response.json();
    if (!sourceLabels.has(info.source) || !validTimebase(info))
      throw new Error('无法识别采集源');
    backend = info;
    const hardware = info.source !== 'demo';
    const external = info.source === externalSource;
    $('source').textContent = sourceLabels.get(info.source);
    $('source').dataset.mode = hardware ? 'connected' : 'offline';
    $('acquire').textContent = external ? '采集外部波形' : hardware ? '采集 FPGA 波形' : '采集模拟波形';
    if (external) {
      $('decimation').value = '1';
      $('decimation').disabled = true;
    }
    if (hardware) {
      $('trigger-mask').value = '0x0';
      $('trigger-value').value = '0x0';
      $('trigger-hint').textContent = external
        ? '掩码为 0：预填满后触发。采样率随启用通道数自动调整，标称时基不代表实测频率。'
        : '掩码为 0：预填满后触发。计数器模式只允许在采集时限内可达的触发组合。';
    }
    updateRate();
    $('acquire').disabled = false;
  } catch (error) {
    $('source').textContent = '采集服务不可用';
    $('source').dataset.mode = 'offline';
    $('status').classList.add('error');
    $('status').textContent = `连接失败：${error.message}`;
  }
}

let frame, view, lanes, a, b, names, decoder, events, selected;
let active = 'a', isolate = false, mode = 'live', recordRevision = 0, fileRevision = 0;
const canvas = $('scope'), axis = $('scope-ruler'), viewport = $('viewport'), overview = $('overview');
const emptyNames = () => Array(32).fill('');
const storageKey = 'ant-s9-la.names.v1';
let liveNames = emptyNames();
try { liveNames = validateNames(JSON.parse(localStorage.getItem(storageKey))); } catch { /* optional persistence */ }
names = liveNames;
const nameFields = inputs.map((_, i) => {
  const label = document.createElement('label');
  const input = document.createElement('input');
  input.maxLength = nameLimit;
  input.autocomplete = 'off';
  input.setAttribute('aria-label', `D${i} 别名`);
  label.append(`D${i}`, input);
  $('name-fields').append(label);
  input.addEventListener('change', () => {
    const next = names.slice();
    next[i] = input.value.trim();
    try { validateNames(next); } catch (error) {
      input.value = names[i];
      $('names-status').textContent = error.message;
      return;
    }
    input.value = next[i];
    names = next;
    if (mode === 'live') {
      liveNames = next;
      try { localStorage.setItem(storageKey, JSON.stringify(next)); } catch { /* session export is still available */ }
    }
    $('names-status').textContent = mode === 'live' ? '别名用于本浏览器的采集视图。' : '离线别名随会话文件保存，不改板端设置。';
    updateDecoderInputs();
    updateMeasurementInput();
    render();
  });
  return input;
});
function loadNames() {
  nameFields.forEach((input, i) => { input.value = names[i]; });
  $('names-status').textContent = mode === 'live' ? '别名用于本浏览器的采集视图。' : '离线别名随会话文件保存，不改板端设置。';
}
loadNames();

const keepInRange = (value, max) => Math.max(0, Math.min(max, value));
const relativeTime = index => timeText((index - frame.trigger_index) * frame.period_ns, true);
function locate(index) { view.first = keepInRange(index - Math.floor(view.count / 2), frame.words.length - view.count); }
function setActive(marker) {
  active = marker;
  $('marker-a').setAttribute('aria-pressed', String(marker === 'a'));
  $('marker-b').setAttribute('aria-pressed', String(marker === 'b'));
}
function setCursor(index) {
  if (active === 'a') a = index;
  else b = index;
}

function render() {
  if (!frame) return;
  const visibleLanes = isolate ? lanes.filter(lane => lane === decoder.scl || lane === decoder.sda) : lanes;
  paintScope(canvas, axis, viewport.clientWidth, {frame, view, lanes: visibleLanes, names, a, b, events, selected, timeText});
  $('isolate-lanes').setAttribute('aria-pressed', String(isolate));
  paintOverview(overview, frame, view, lanes);
  $('pan').max = frame.words.length - view.count;
  $('pan').value = view.first;
  $('pan').disabled = view.count === frame.words.length;
  $('zoom-in').disabled = view.count <= 1;
  $('zoom-out').disabled = view.count === frame.words.length;
  $('clear-b').disabled = b === null;
  $('window-span').value = `#${view.first}–${view.first + view.count - 1}`;
  $('cursor').value = `#${a} · ${relativeTime(a)}`;
  $('bus').value = hex(frame.words[a]);
  $('cursor-b').value = b === null ? '—' : `#${b} · ${relativeTime(b)}`;
  $('bus-b').value = b === null ? '' : hex(frame.words[b]);
  const delta = b === null ? null : measure(frame, a, b);
  $('delta').value = delta ? `Δt ${timeText(delta.ns, true)} · ${delta.samples} 点` : '选择 B 后点击波形';
  renderMeasurements();
}

let lastWidth;
new ResizeObserver(() => {
  if (viewport.clientWidth !== lastWidth) {
    lastWidth = viewport.clientWidth;
    render();
  }
}).observe(viewport);

function zoom(factor, anchor) {
  const cursor = (active === 'b' ? b : a) ?? a;
  anchor ??= cursor >= view.first && cursor < view.first + view.count ? cursor + .5 : view.first + view.count / 2;
  view = zoomWindow(view, frame.words.length, factor, anchor);
  render();
}
$('zoom-in').addEventListener('click', () => zoom(.5));
$('zoom-out').addEventListener('click', () => zoom(2));
$('fit').addEventListener('click', () => { view = {first: 0, count: frame.words.length}; render(); });
$('trigger').addEventListener('click', () => {
  setActive('a'); a = frame.trigger_index; locate(a); render();
});
$('marker-a').addEventListener('click', () => setActive('a'));
$('marker-b').addEventListener('click', () => setActive('b'));
$('clear-b').addEventListener('click', () => { b = null; setActive('a'); render(); });
$('pan').addEventListener('input', () => { view.first = +$('pan').value; render(); });
overview.addEventListener('click', event => {
  const rect = overview.getBoundingClientRect();
  locate(Math.floor((event.clientX - rect.left) / rect.width * frame.words.length)); render();
});
function position(event) {
  const {left, span} = geometry(canvas.clientWidth);
  return (event.clientX - canvas.getBoundingClientRect().left - left) / span;
}
canvas.addEventListener('click', event => {
  const pos = position(event);
  if (pos < 0 || pos > 1) return;
  setCursor(view.first + Math.min(view.count - 1, Math.floor(pos * view.count)));
  render();
});
canvas.addEventListener('keydown', event => {
  if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return;
  event.preventDefault();
  const current = (active === 'b' ? b : a) ?? a;
  const last = frame.words.length - 1;
  const index = event.key === 'Home' ? 0 : event.key === 'End' ? last
    : keepInRange(current + (event.key === 'ArrowLeft' ? -1 : 1) * (event.shiftKey ? 10 : 1), last);
  setCursor(index);
  if (index < view.first || index >= view.first + view.count) locate(index);
  render();
});
canvas.addEventListener('wheel', event => {
  if ((!event.shiftKey && !event.ctrlKey) || !frame) return;
  const direction = Math.sign(event.deltaY || event.deltaX);
  if (!direction) return;
  event.preventDefault();
  if (event.ctrlKey) zoom(direction > 0 ? 1.5 : 2 / 3, view.first + keepInRange(position(event), 1) * view.count);
  else {
    view.first = keepInRange(view.first + direction * Math.max(1, Math.floor(view.count / 8)), frame.words.length - view.count);
    render();
  }
}, {passive: false});

const laneOption = i => new Option(`D${i}${names[i] ? ` · ${names[i]}` : ''}`, i);
function updateMeasurementInput(preferred = Number($('measure-lane').value)) {
  const select = $('measure-lane');
  select.replaceChildren(...(lanes || []).map(laneOption));
  select.disabled = !lanes?.length;
  if (lanes?.includes(preferred)) select.value = preferred;
}
function renderMeasurements() {
  const m = b === null ? null : measureLane(frame.words, +$('measure-lane').value, a, b);
  $('edges').value = m ? `↑ ${m.rise} · ↓ ${m.fall}` : '—';
  $('duty').value = m ? `${Number((m.duty * 100).toFixed(2))}%` : '—';
  const pulse = value => value === null ? '—' : timeText(value * frame.period_ns, true);
  $('min-pulse').value = m ? `${pulse(m.highMin)} / ${pulse(m.lowMin)}` : '—';
}
$('measure-lane').addEventListener('change', renderMeasurements);

function updateDecoderInputs() {
  const usable = !!lanes && lanes.length >= 2;
  for (const [index, id] of ['scl', 'sda'].entries()) {
    const select = $(id), previous = select.value;
    select.replaceChildren(...(lanes || []).map(laneOption));
    select.disabled = !usable;
    if (usable) select.value = lanes.includes(Number(previous)) && previous !== '' ? previous : lanes[index];
  }
  checkMapping();
}
function checkMapping() {
  $('decode').disabled = !lanes || lanes.length < 2 || $('scl').value === $('sda').value;
  $('decode-clear').disabled = !decoder;
  $('isolate-lanes').disabled = !decoder || lanes.length <= 2;
}
for (const id of ['scl', 'sda']) $(id).addEventListener('change', checkMapping);
const kinds = {start: '起始', restart: '重复起始', stop: '停止', address: '地址', data: '数据', warning: '警告'};
function renderEvents() {
  $('event-results').hidden = !events;
  const tbody = $('events').tBodies[0];
  const filter = $('event-filter').value.trim().toLocaleLowerCase();
  const matching = (events || []).filter(event => `${event.label} ${kinds[event.kind]}`.toLocaleLowerCase().includes(filter));
  $('event-count').value = `${matching.length} / ${events?.length ?? 0} 条`;
  tbody.replaceChildren(...matching.map(event => {
    const tr = document.createElement('tr');
    tr.classList.toggle('selected', selected === event);
    tr.classList.toggle('warning', event.kind === 'warning');
    for (const value of [event.start, relativeTime(event.start), kinds[event.kind]]) tr.insertCell().textContent = value;
    const button = document.createElement('button');
    button.type = 'button'; button.textContent = event.label;
    button.addEventListener('click', () => {
      selected = event; a = event.start; b = event.end; setActive('a');
      const interval = event.end - event.start + 1;
      view.count = Math.min(frame.words.length, Math.max(24, interval * 2));
      locate(Math.floor((event.start + event.end) / 2));
      for (const row of tbody.rows) row.classList.toggle('selected', row === tr);
      const indices = [lanes.indexOf(decoder.scl), lanes.indexOf(decoder.sda)];
      const available = viewport.clientHeight - axis.clientHeight;
      if ((Math.abs(indices[0] - indices[1]) + 1) * rowHeight > available) isolate = lanes.length > 2;
      render();
      viewport.scrollTop = isolate ? 0 : Math.min(...indices) * rowHeight;
      viewport.scrollIntoView({block: 'nearest'});
    });
    tr.insertCell().append(button);
    return tr;
  }));
  if (events && !matching.length) {
    const cell = tbody.insertRow().insertCell();
    cell.colSpan = 4;
    cell.textContent = events.length ? '没有匹配的事件。' : '未观察到有效 START；检查选线和采样率。';
  }
}
function applyDecoder(mapping, isolateLanes = false) {
  decoder = mapping;
  isolate = isolateLanes;
  selected = null;
  events = mapping ? decodeI2C(frame.words, mapping.scl, mapping.sda) : null;
  if (mapping) {
    $('scl').value = mapping.scl; $('sda').value = mapping.sda;
    $('decode-status').textContent = `SCL D${mapping.scl} / SDA D${mapping.sda} · ${events.length} 条事件 · 仅对采集数据解码`;
  } else {
    $('decode-status').textContent = lanes.length < 2 ? 'I²C 解码需要至少两路已采集通道。' : '选择已采集的 SCL / SDA。支持 7 位寻址，不改变硬件触发设置。';
  }
  checkMapping();
  renderEvents();
  render();
}
$('decode').addEventListener('click', () => applyDecoder({scl: +$('scl').value, sda: +$('sda').value}));
$('decode-clear').addEventListener('click', () => applyDecoder(null));
$('isolate-lanes').addEventListener('click', () => {
  isolate = !isolate;
  viewport.scrollTop = 0;
  render();
});
$('event-filter').addEventListener('input', renderEvents);

function showFrame(next, recordMode, settings = {}) {
  recordRevision++;
  mode = recordMode;
  frame = next;
  lanes = channels(frame.config.channel_mask);
  names = settings.names ?? liveNames;
  a = settings.a ?? frame.trigger_index;
  b = settings.b ?? null;
  view = settings.view ?? {first: 0, count: frame.words.length};
  setActive('a');
  const synthetic = frame.source === exampleSource;
  const label = synthetic ? 'I²C 模拟样例 · 非硬件采集' : sourceLabels.get(frame.source);
  $('record-source').textContent = recordMode === 'replay' ? `离线回放 · 原始来源：${label}` : label;
  $('record-source').dataset.mode = recordMode !== 'live' || frame.source === 'demo' ? 'offline' : 'connected';
  const timing = frame.source === externalSource ? '标称 ' : '';
  $('summary').value = `${lanes.length} 路 · ${frame.words.length} 样本 · ${timing}${rateText(frame.period_ns)} · ${synthetic ? '起点 #0' : `触发 #${frame.trigger_index}`}`;
  $('trigger').disabled = synthetic;
  $('empty').hidden = true;
  canvas.hidden = axis.hidden = $('navigator').hidden = false;
  viewport.scrollTop = 0;
  for (const id of ['fit', 'csv', 'vcd', 'session-save', 'marker-a', 'marker-b']) $(id).disabled = false;
  $('event-filter').value = '';
  loadNames();
  updateDecoderInputs();
  updateMeasurementInput(settings.lane);
  applyDecoder(settings.decoder ?? null, settings.isolate);
}

function save(text, ext, type = 'text/plain') {
  const url = URL.createObjectURL(new Blob([text], {type}));
  const link = document.createElement('a');
  link.href = url;
  link.download = `s9-${frame.source}.${ext}`;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
function fileStatus(text, error = false) {
  $('file-status').textContent = text;
  $('file-status').hidden = !text;
  $('file-status').classList.toggle('error', error);
}
$('csv').addEventListener('click', () => save(csv(frame, mode === 'replay'), 'csv'));
$('vcd').addEventListener('click', () => save(vcd(frame, mode === 'replay'), 'vcd'));
$('session-save').addEventListener('click', () => {
  try { save(JSON.stringify(makeSession(frame, {names, a, b, view, decoder, isolate, lane: +$('measure-lane').value})), 's9la', 'application/json'); }
  catch (error) { fileStatus(`保存失败：${error.message}`, true); }
});
$('session-open').addEventListener('click', () => $('session-file').click());
$('session-file').addEventListener('change', async () => {
  const file = $('session-file').files[0], revision = ++fileRevision;
  $('session-file').value = '';
  if (!file) return;
  try {
    if (file.size > sessionLimit) throw new Error('会话超过 64 KiB');
    const {frame: next, settings} = parseSession(await file.text());
    if (revision !== fileRevision) return;
    showFrame(next, 'replay', settings);
    fileStatus('已从本地打开会话，未向板端上传。');
  } catch (error) {
    if (revision === fileRevision) fileStatus(`打开失败：${error.message}`, true);
  }
});
$('example').addEventListener('click', () => {
  fileRevision++;
  const {frame: next, names, decoder} = exampleI2C();
  showFrame(next, 'example', {names, decoder});
  fileStatus('');
});

$('capture').addEventListener('submit', async event => {
  event.preventDefault();
  const status = $('status'), button = $('acquire');
  if (!backend || button.disabled) return;
  const hardware = backend.source !== 'demo';
  const external = backend.source === externalSource;
  const revision = recordRevision;
  button.disabled = true;
  status.classList.remove('error');
  status.textContent = hardware ? '正在等待 FPGA 采集…' : '正在生成模拟采样…';
  try {
    const request = {
      length: +$('length').value,
      pretrigger: +$('pretrigger').value,
      divider: external ? 0 : +$('decimation').value - 1,
      channel_mask: channelMask(),
      trigger_mask: Number.parseInt($('trigger-mask').value, 16),
      trigger_value: Number.parseInt($('trigger-value').value, 16),
    };
    const response = await fetch('/api/capture', {
      method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(request),
    });
    const payload = await response.json();
    if (!response.ok) throw new Error(payload.error || `HTTP ${response.status}`);
    const next = validateFrame(payload);
    if (next.source !== backend.source) throw new Error('返回的采集源与当前连接不符');
    if (Object.keys(request).some(key => next.config[key] !== request[key])) throw new Error('返回的采集参数与请求不符');
    if (external && next.period_ns !== externalPeriod(request.channel_mask))
      throw new Error('返回的标称时基与所选通道档位不符');
    if (revision !== recordRevision) {
      status.textContent = '采集已结束，未替换后来打开的记录。';
      return;
    }
    const keepDecoder = mode === 'live' && decoder && [decoder.scl, decoder.sda].every(lane => channels(request.channel_mask).includes(lane));
    showFrame(next, 'live', {decoder: keepDecoder ? decoder : null});
    fileStatus('');
    if (window.matchMedia('(max-width: 850px)').matches) $('scope-title').scrollIntoView();
    status.textContent = external ? '已读取 FPGA 外部输入波形' : hardware ? '已读取 FPGA 内部计数器波形' : '已生成模拟波形';
  } catch (error) {
    status.classList.add('error');
    status.textContent = `采集失败：${error.message}`;
  } finally {
    button.disabled = false;
  }
});
updateRate();
connect();
