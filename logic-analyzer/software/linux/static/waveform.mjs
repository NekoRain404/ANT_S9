export const externalSource = 'fpga-external-ddr';
export const exampleSource = 'demo-i2c';

export function channels(mask) {
  return Array.from({length: 32}, (_, i) => i).filter(i => (mask >>> i) & 1);
}

export const bit = (word, i) => (word >>> i) & 1;

export function csv(frame, replay = false) {
  const lanes = channels(frame.config.channel_mask);
  const nominal = frame.source === externalSource;
  const example = frame.source === exampleSource;
  const rows = [['index', example ? 'time_from_start_ns' : 'time_from_trigger_ns', 'trigger', 'source',
    ...(nominal ? ['timebase'] : []), ...(replay ? ['record_mode'] : []), ...lanes.map(i => `D${i}`)]];
  frame.words.forEach((word, index) => rows.push([
    index, (index - frame.trigger_index) * frame.period_ns,
    Number(!example && index === frame.trigger_index), frame.source, ...(nominal ? ['nominal'] : []),
    ...(replay ? ['replay'] : []), ...lanes.map(i => bit(word, i)),
  ]));
  return rows.map(row => row.join(',')).join('\n') + '\n';
}

export function vcd(frame, replay = false) {
  const lanes = channels(frame.config.channel_mask);
  const example = frame.source === exampleSource;
  const timing = frame.source === externalSource ? ' (nominal timebase)' : example ? ' (synthetic example)' : '';
  const mode = replay ? ' (offline replay)' : '';
  const rows = [
    `$comment ANT S9 Logic Analyzer: ${frame.source}${timing}${mode} $end`, '$timescale 1 ns $end',
    '$scope module s9_la $end', ...lanes.map(i => `$var wire 1 c${i} D${i} $end`),
    ...(example ? [] : ['$var wire 1 t trigger $end']), '$upscope $end', '$enddefinitions $end',
  ];
  let last = 0;
  frame.words.forEach((word, index) => {
    const trigger = Number(index === frame.trigger_index);
    const updates = lanes.filter(i => !index || bit(last, i) !== bit(word, i))
      .map(i => `${bit(word, i)}c${i}`);
    if (!example && (!index || trigger || index === frame.trigger_index + 1)) updates.push(`${trigger}t`);
    if (updates.length) {
      rows.push(`#${index * frame.period_ns}`);
      if (!index) rows.push('$dumpvars');
      rows.push(...updates);
      if (!index) rows.push('$end');
    }
    last = word;
  });
  rows.push(`#${frame.words.length * frame.period_ns}`);
  if (!example && frame.trigger_index === frame.words.length - 1) rows.push('0t');
  return rows.join('\n') + '\n';
}

export function zoomWindow(view, length, factor, anchor) {
  const count = Math.min(length, Math.max(1, Math.round(view.count * factor)));
  const first = Math.min(length - count, Math.max(0, Math.round(
    anchor - (anchor - view.first) / view.count * count,
  )));
  return {first, count};
}
