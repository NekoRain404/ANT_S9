import {bit, channels, exampleSource, externalSource} from './waveform.mjs';

export const sessionLimit = 64 * 1024;
export const nameLimit = 24;
const captureSources = new Set(['demo', 'fpga-counter', 'fpga-counter-ddr', externalSource, exampleSource]);
const uint = (v, min = 0, max = 0xffffffff) => Number.isInteger(v) && v >= min && v <= max;
const byteHex = value => '0x' + value.toString(16).toUpperCase().padStart(2, '0');

// Only decode after an observed START. Sample on SCL rising, then commit on
// falling: a START/STOP during that high interval replaces the pending bit.
// See NXP UM10204 §3.1.3–3.1.6. This is not an electrical timing checker.
export function decodeI2C(words, scl, sda) {
  if (!uint(scl, 0, 31) || !uint(sda, 0, 31) || scl === sda)
    throw new Error('请选择两路不同的 SCL 和 SDA');
  const events = [];
  const add = (kind, start, end, label, extra) => events.push({kind, start, end, label, ...extra});
  let state = null, pending = null, start = 0, count = 0, value = 0;
  for (let i = 1; i < words.length; i++) {
    const c = bit(words[i], scl), d = bit(words[i], sda);
    const prevC = bit(words[i - 1], scl), prevD = bit(words[i - 1], sda);
    if (c && prevC && d !== prevD) {
      if (!d || state) {
        if (count || state === 'address') add('warning', count ? start : i, count ? i - 1 : i, '字节不完整');
        add(d ? 'stop' : state ? 'restart' : 'start', i, i, d ? 'STOP' : state ? 'Repeated START' : 'START');
        state = d ? null : 'address';
      }
      pending = null; count = 0; value = 0;
    } else if (state && state !== 'skip' && c && !prevC) {
      if (d !== prevD) {
        add('warning', count ? start : i, i, 'SCL 上升与 SDA 同点变化，无法判定');
        state = 'skip'; pending = null; count = 0; value = 0;
      } else {
        pending = {i, d};
      }
    } else if (!c && prevC && pending) {
      if (state === 'nack') {
        add('warning', pending.i, i - 1, 'NACK 后观察到额外时钟，停止解码');
        state = 'skip'; pending = null;
        continue;
      }
      if (!count) start = pending.i;
      if (++count <= 8) {
        value = (value << 1) | pending.d;
      } else {
        const ack = !pending.d, suffix = ack ? 'ACK' : 'NACK';
        if (state === 'address') {
          if ((value & 0xf8) === 0xf0) {
            add('warning', start, i - 1, '10 位寻址未支持');
            state = 'skip';
          } else {
            const address = value >>> 1, direction = value & 1 ? 'R' : 'W';
            add('address', start, i - 1, `${byteHex(address)} ${direction} · ${suffix}`, {address, direction, ack});
            state = ack ? 'data' : 'nack';
          }
        } else {
          add('data', start, i - 1, `${byteHex(value)} · ${suffix}`, {value, ack});
          if (!ack) state = 'nack';
        }
        count = 0; value = 0;
      }
      pending = null;
    }
  }
  if (state && state !== 'skip') {
    const end = words.length - 1;
    add('warning', count ? start : pending?.i ?? end, end, '采集结束前未观察到 STOP');
  }
  return events;
}

export function exampleI2C() {
  const words = [];
  const hold = (c, d, n = 4) => { for (let i = 0; i < n; i++) words.push(c | (d << 1)); };
  const pulse = d => { hold(0, d); hold(1, d); hold(0, d, 2); };
  const byte = (value, nack = 0) => {
    for (let i = 7; i >= 0; i--) pulse(bit(value, i));
    pulse(nack);
  };
  hold(1, 1, 16); hold(1, 0); hold(0, 0);
  byte(0xa0); byte(0x12);
  hold(0, 1); hold(1, 1); hold(1, 0); hold(0, 0);
  byte(0xa1); byte(0x5a, 1);
  hold(0, 0); hold(1, 0); hold(1, 1, 16);
  const names = Array(32).fill('');
  [names[0], names[1]] = ['SCL', 'SDA'];
  return {frame: {source: exampleSource, period_ns: 1000, trigger_index: 0, words,
    config: {length: words.length, pretrigger: 0, divider: 0, channel_mask: 3, trigger_mask: 0, trigger_value: 0}},
  names, decoder: {scl: 0, sda: 1}};
}

export function measure(frame, a, b) {
  return {samples: b - a, ns: (b - a) * frame.period_ns};
}

// Count transitions in (left, right]. Duty integrates [left, right) sample
// intervals; pulse widths require both edges to be observed in the window.
export function measureLane(words, lane, a, b) {
  if (a === b) return null;
  const left = Math.min(a, b), right = Math.max(a, b);
  let rise = 0, fall = 0, high = 0, highMin = null, lowMin = null, edge = null;
  for (let i = left; i < right; i++) {
    const current = bit(words[i], lane), next = bit(words[i + 1], lane);
    high += current;
    if (current === next) continue;
    const at = i + 1, width = at - edge;
    if (next) {
      rise++;
      if (edge !== null) lowMin = Math.min(lowMin ?? width, width);
    } else {
      fall++;
      if (edge !== null) highMin = Math.min(highMin ?? width, width);
    }
    edge = at;
  }
  return {rise, fall, duty: high / (right - left), highMin, lowMin};
}

export function validateFrame(input) {
  const {source, period_ns, trigger_index, config, words} = input ?? {};
  if (!captureSources.has(source) || !uint(period_ns, 1) || !Array.isArray(words) ||
      !uint(words.length, 1, 1024) || !uint(trigger_index, 0, words.length - 1) || !config)
    throw new Error('无效波形：来源、时基或样本数不合法');
  if (source === exampleSource && trigger_index !== 0) throw new Error('样例起点必须是 #0');
  const {length, pretrigger, divider, channel_mask, trigger_mask, trigger_value} = config;
  if (length !== words.length || pretrigger !== trigger_index || !uint(divider, 0, 65535) ||
      !uint(channel_mask, 1) || !uint(trigger_mask) || !uint(trigger_value) ||
      (trigger_mask & ~channel_mask) || (trigger_value & ~trigger_mask) ||
      !words.every(w => uint(w) && !(w & ~channel_mask))) throw new Error('无效波形：采集参数或采样值不合法');
  if (((words[trigger_index] & trigger_mask) >>> 0) !== trigger_value) throw new Error('无效波形：触发点不匹配');
  if (source === externalSource) {
    const count = channels(channel_mask).length;
    if (divider !== 0 || period_ns !== (count <= 8 ? 5 : count <= 16 ? 10 : 20))
      throw new Error('无效波形：外部采集标称时基不匹配');
  } else if (source !== exampleSource && period_ns !== 20 * (divider + 1)) {
    throw new Error('无效波形：计数器采样时基与分频不匹配');
  }
  return {source, period_ns, trigger_index, config: {length, pretrigger, divider, channel_mask, trigger_mask, trigger_value}, words};
}

export function validateNames(names) {
  if (!Array.isArray(names) || names.length !== 32 || !names.every(
    name => typeof name === 'string' && name.length <= nameLimit && !/[\p{Cc}\p{Cf}]/u.test(name)))
    throw new Error('通道别名不合法');
  return names;
}

export function makeSession(input, settings) {
  const frame = validateFrame(input), size = frame.words.length;
  const {names, decoder, a, b, view, lane = channels(frame.config.channel_mask)[0], isolate = false} = settings ?? {};
  validateNames(names);
  if (!uint(lane, 0, 31) || !bit(frame.config.channel_mask, lane)) throw new Error('无效会话：测量通道不在采集中');
  if (!uint(a, 0, size - 1) || !(b === null || uint(b, 0, size - 1)) ||
      !view || !uint(view.count, 1, size) || !uint(view.first, 0, size - view.count))
    throw new Error('无效会话：视窗或游标超出范围');
  if (decoder !== null && (!decoder || !uint(decoder.scl, 0, 31) || !uint(decoder.sda, 0, 31) ||
      decoder.scl === decoder.sda || !bit(frame.config.channel_mask, decoder.scl) || !bit(frame.config.channel_mask, decoder.sda)))
    throw new Error('无效会话：I²C 通道不在采集中');
  if (typeof isolate !== 'boolean' || (isolate && !decoder)) throw new Error('无效会话：I²C 视图状态不合法');
  return {format: 'ant-s9-la', version: 1, frame, settings: {names, a, b, lane, isolate,
    view: {first: view.first, count: view.count}, decoder: decoder && {scl: decoder.scl, sda: decoder.sda}}};
}

export function parseSession(text) {
  if (typeof text !== 'string' || new TextEncoder().encode(text).length > sessionLimit) throw new Error('会话超过 64 KiB');
  const input = JSON.parse(text);
  if (input?.format !== 'ant-s9-la' || input.version !== 1) throw new Error('不支持的 ANT S9 会话版本');
  return makeSession(input.frame, input.settings);
}
