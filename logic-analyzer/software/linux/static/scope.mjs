import {bit, exampleSource} from './waveform.mjs';

const palette = ['#6ae6ba', '#85c9ff', '#d2acff', '#ffc875'];
export const rowHeight = 26;
const ruler = 27, annotation = 25;
export const geometry = width => {
  const left = width < 420 ? 72 : 110;
  return {left, span: Math.max(1, width - left - 12)};
};

function prepare(canvas, width, height) {
  const ratio = Math.min(3, window.devicePixelRatio || 1);
  canvas.width = Math.round(width * ratio);
  canvas.height = Math.round(height * ratio);
  // Explicit CSS height keeps the backing store and the pointer geometry aligned.
  if (canvas.id !== 'overview') canvas.style.height = `${height}px`;
  const ctx = canvas.getContext('2d');
  ctx.scale(ratio, ratio);
  ctx.font = '11px ui-monospace, monospace';
  ctx.textBaseline = 'middle';
  return ctx;
}

function line(ctx, x0, y0, x1, y1, color) {
  ctx.strokeStyle = color;
  ctx.beginPath(); ctx.moveTo(x0, y0); ctx.lineTo(x1, y1); ctx.stroke();
}

export function paintScope(canvas, axis, width, {frame, view, lanes, names, a, b, events, selected, timeText}) {
  const top = ruler + (events ? annotation : 0);
  const height = rowHeight * lanes.length + 5;
  const ctx = prepare(canvas, width, height), header = prepare(axis, width, top);
  const {left, span} = geometry(width);
  const dx = span / view.count, end = view.first + view.count;
  const x = index => left + (index - view.first) * dx;

  header.fillStyle = '#142131'; header.fillRect(0, 0, width, top);
  ctx.fillStyle = '#101d2a'; ctx.fillRect(0, 0, left, height);
  const divisions = Math.min(view.count, Math.max(1, Math.floor(span / 110)));
  for (let tick = 0; tick < divisions; tick++) {
    const index = view.first + Math.floor(view.count * tick / divisions), at = x(index);
    line(ctx, at, 0, at, height, '#2b3d51');
    line(header, at, ruler - 5, at, top, '#2b3d51');
    header.fillStyle = '#a4bacd';
    header.fillText(timeText((index - frame.trigger_index) * frame.period_ns), at + 3, 9);
  }
  header.fillStyle = '#9db2c7'; header.fillText('CH / NAME', 7, 9);
  if (b !== null) {
    const first = Math.max(view.first, Math.min(a, b) + .5);
    const last = Math.min(end, Math.max(a, b) + .5);
    ctx.fillStyle = '#85c9ff14';
    if (last > first) ctx.fillRect(x(first), 0, (last - first) * dx, height);
  }
  if (events) {
    header.fillStyle = '#d2acff'; header.fillText('I²C', 7, ruler + annotation / 2);
    for (const event of events) {
      if (event.end < view.first || event.start >= end) continue;
      const start = x(Math.max(view.first, event.start));
      const stop = x(Math.min(end, event.end + 1));
      const color = event === selected ? '#f7f1ff' : event.kind === 'warning' || event.ack === false ? '#ffc875' : '#d2acff';
      const w = Math.max(1, stop - start - 1);
      header.fillStyle = color + '37'; header.fillRect(start, ruler + 2, w, annotation - 4);
      header.fillStyle = color; header.fillRect(start, ruler + 2, w, 1);
      const label = event.start === event.end ? {start: 'S', restart: 'Sr', stop: 'P'}[event.kind] || '!' : event.label;
      if (header.measureText(label).width + 6 <= w) header.fillText(label, start + 3, ruler + annotation / 2);
    }
  }
  lanes.forEach((lane, index) => {
    const y = index * rowHeight, color = palette[lane % palette.length];
    if (index % 2) {
      ctx.fillStyle = '#90a4c00a'; ctx.fillRect(0, y, width, rowHeight);
    }
    line(ctx, 0, y, width, y, '#253548');
    ctx.fillStyle = color;
    ctx.fillText(`D${lane}`, 7, y + rowHeight / 2);
    if (names[lane]) {
      ctx.save();
      ctx.beginPath(); ctx.rect(34, y, left - 39, rowHeight); ctx.clip();
      ctx.fillStyle = '#b8ccdf'; ctx.fillText(names[lane], 34, y + rowHeight / 2);
      ctx.restore();
    }
    const level = i => y + (bit(frame.words[i], lane) ? 6 : 20);
    ctx.beginPath(); ctx.moveTo(left, level(view.first));
    for (let i = view.first; i < end; i++) {
      ctx.lineTo(x(i), level(i)); ctx.lineTo(x(i + 1), level(i));
    }
    ctx.strokeStyle = color; ctx.lineWidth = 1.3; ctx.stroke(); ctx.lineWidth = 1;
  });

  function marker(index, offset, color, dashed) {
    if (index === null || index < view.first || index >= end) return;
    const at = x(index + offset);
    for (const [target, from, to] of [[ctx, 0, height], [header, 16, top]]) {
      target.setLineDash(dashed ? [4, 4] : []);
      line(target, at, from, at, to, color);
      target.setLineDash([]);
    }
  }
  if (frame.source !== exampleSource) marker(frame.trigger_index, 0, '#ffc875', false);
  // If A and B coincide, alternate B dashes with the visible solid A line.
  marker(a, .5, '#85c9ff', false);
  marker(b, .5, '#d2acff', true);
}

export function paintOverview(canvas, frame, view, lanes) {
  // Derive the width from the content box, excluding the one-pixel border.
  const width = Math.max(1, canvas.clientWidth), height = 24;
  const ctx = prepare(canvas, width, height);
  const x = index => index * width / frame.words.length;
  ctx.fillStyle = '#0c1520'; ctx.fillRect(0, 0, width, height);
  ctx.fillStyle = '#85c9ff40'; ctx.fillRect(x(view.first), 0, x(view.count), height);
  // Count toggling lanes per sample; keep the peak when multiple samples share a pixel.
  const activity = new Uint8Array(width);
  for (let i = 1; i < frame.words.length; i++) {
    const toggled = frame.words[i] ^ frame.words[i - 1], bucket = Math.floor(x(i));
    const count = lanes.reduce((n, lane) => n + bit(toggled, lane), 0);
    activity[bucket] = Math.max(activity[bucket], count);
  }
  ctx.fillStyle = '#6ae6ba';
  activity.forEach((count, pixel) => {
    if (!count) return;
    const bar = Math.max(3, (height - 3) * count / lanes.length);
    ctx.fillRect(pixel, height - bar, 1, bar);
  });
  if (frame.source !== exampleSource) {
    const t = x(frame.trigger_index);
    line(ctx, t, 0, t, height, '#ffc875');
  }
}
