import assert from 'node:assert/strict';
import {decodeI2C, exampleI2C, makeSession, parseSession, measure, measureLane} from '../software/linux/static/analysis.mjs';

// Independent trace on sparse lanes including the sign bit. Bit cells have
// unequal durations to represent clock stretching and uneven duty cycle.
const scl = 31, sda = 7;
const words = [];
const add = (c, d, n = 2) => { for (let i = 0; i < n; i++) words.push(c * 2 ** scl + d * 2 ** sda); };
const pulse = d => { add(0, d, 5); add(1, d, 3); add(0, d); };
const byte = (value, nack) => {
  for (let i = 7; i >= 0; i--) pulse((value >> i) & 1);
  pulse(nack);
};
add(1, 1); add(1, 0); add(0, 0);
byte(0xa0, 0); byte(0x12, 0);
add(0, 1); add(1, 1); add(1, 0); add(0, 0);
byte(0xa1, 0); byte(0x5a, 1);
add(0, 0); add(1, 0); add(1, 1);
const events = decodeI2C(words, scl, sda);
assert.deepEqual(events.map(e => e.kind), ['start', 'address', 'data', 'restart', 'address', 'data', 'stop']);
assert.deepEqual(events.filter(e => e.kind === 'address').map(e => [e.address, e.direction, e.ack]),
  [[0x50, 'W', true], [0x50, 'R', true]]);
assert.deepEqual(events.filter(e => e.kind === 'data').map(e => [e.value, e.ack]), [[0x12, true], [0x5a, false]]);
assert.ok(events.every((e, i) => e.end >= e.start && (!i || e.start > events[i - 1].end)));
assert.deepEqual(decodeI2C(words.slice(5), scl, sda).map(e => e.kind), ['start', 'address', 'data', 'stop']);
assert.equal(decodeI2C(words.slice(0, 60), scl, sda).at(-1).kind, 'warning');
assert.equal(decodeI2C([2 ** scl + 128, 2 ** scl, 0, 2 ** scl + 128], scl, sda).at(-1).kind, 'warning');
assert.throws(() => decodeI2C(words, 31, 31));
words.length = 0;
add(1, 1); add(1, 0); add(0, 0);
byte(0xf4, 0); byte(0x55, 0);
add(0, 0); add(1, 0); add(1, 1);
assert.deepEqual(decodeI2C(words, scl, sda).map(e => e.kind), ['start', 'warning', 'stop']);
words.length = 0;
add(1, 1); add(1, 0); add(0, 0); pulse(1); add(0, 0); add(1, 0); add(1, 1);
assert.deepEqual(decodeI2C(words, scl, sda).map(e => e.kind), ['start', 'warning', 'stop']);

words.length = 0;
add(1, 1); add(1, 0); add(0, 0);
byte(0xa0, 1); byte(0x55, 0);
add(0, 0); add(1, 0); add(1, 1);
assert.deepEqual(decodeI2C(words, scl, sda).map(e => e.kind), ['start', 'address', 'warning', 'stop']);

const {frame, names, decoder} = exampleI2C();
assert.equal(frame.source, 'demo-i2c');
const example = decodeI2C(frame.words, decoder.scl, decoder.sda);
assert.ok(example.some(e => e.kind === 'data' && e.value === 0x5a && !e.ack));
assert.deepEqual(measure(frame, 10, 4), {samples: -6, ns: -6 * frame.period_ns});
// Window includes transitions after the left cursor through the right cursor.
const points = Array.from([0, 1, 1, 0, 1, 0], v => v * 2 ** 31);
assert.deepEqual(measureLane(points, 31, 0, 5), {rise: 2, fall: 2, duty: .6, highMin: 1, lowMin: 1});
assert.deepEqual(measureLane(points, 31, 4, 1), {rise: 1, fall: 1, duty: 2 / 3, highMin: null, lowMin: 1});
assert.equal(measureLane(points, 31, 4, 4), null);
const settings = {names, decoder, lane: 0, isolate: false, a: 0, b: 5, view: {first: 5, count: 20}};
const session = makeSession(frame, settings);
assert.deepEqual(parseSession(JSON.stringify(session)), session);
for (const corrupt of [s => { s.version = 2; }, s => { s.frame.words[0] = -1; },
  s => { s.frame.source = '<bogus>'; }, s => { s.frame.period_ns = 0; },
  s => { s.frame.trigger_index = 1050; }, s => { s.frame.config.channel_mask = 0; },
  s => { s.frame.config.length++; }, s => { s.settings.b = -2; },
  s => { s.settings.view.count = 10000; }, s => { s.settings.decoder.sda = 31; },
  s => { s.settings.names[1] = 42; }]) {
  const invalid = structuredClone(session); corrupt(invalid);
  assert.throws(() => parseSession(JSON.stringify(invalid)));
}
const live = structuredClone(session);
live.frame.source = 'fpga-counter-ddr';
live.frame.period_ns = 20;
assert.equal(parseSession(JSON.stringify(live)).frame.period_ns, 20);
live.frame.period_ns = 1;
assert.throws(() => parseSession(JSON.stringify(live)), /时基/);
live.frame.period_ns = 20;
live.frame.config.trigger_mask = 1;
assert.throws(() => parseSession(JSON.stringify(live)), /触发/);
assert.throws(() => parseSession(' '.repeat(65537)));
const {csv, vcd} = await import('../software/linux/static/waveform.mjs');
assert.match(csv(frame, true), /^index,time_from_start_ns,trigger,source,record_mode,D0,D1\n0,0,0,demo-i2c,replay,/);
assert.match(vcd(frame, true), /demo-i2c \(synthetic example\) \(offline replay\)/);
assert.doesNotMatch(vcd(frame, true), /wire 1 t trigger/);
console.log('PASS: I²C edges, framing, ACK/NACK, truncation and versioned sessions');
