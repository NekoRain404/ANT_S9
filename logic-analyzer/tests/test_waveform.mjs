import assert from 'node:assert/strict';
import {channels, csv, vcd, zoomWindow} from '../software/linux/static/waveform.mjs';

const frame = {
  source: 'demo', period_ns: 40, trigger_index: 1,
  config: {channel_mask: 0x80000001}, words: [0, 0x80000001, 0x80000000],
};
assert.deepEqual(channels(frame.config.channel_mask), [0, 31]);
assert.equal(csv(frame), 'index,time_from_trigger_ns,trigger,source,D0,D31\n0,-40,0,demo,0,0\n1,0,1,demo,1,1\n2,40,0,demo,0,1\n');
const output = vcd(frame);
assert.match(output, /\$timescale 1 ns \$end/);
assert.match(output, /\$var wire 1 c31 D31 \$end/);
assert.match(output, /#0\n\$dumpvars\n0c0\n0c31\n0t\n\$end\n#40\n1c0\n1c31\n1t\n#80\n0c0\n0t\n#120\n$/);
assert.deepEqual(zoomWindow({first: 0, count: 100}, 100, .5, 50), {first: 25, count: 50});
assert.deepEqual(zoomWindow({first: 96, count: 4}, 100, 2, 100), {first: 92, count: 8});
assert.deepEqual(zoomWindow({first: 0, count: 1}, 1, .5, 0), {first: 0, count: 1});
console.log('PASS: unsigned channel lanes, CSV/VCD trigger and timestamps, viewport bounds');
