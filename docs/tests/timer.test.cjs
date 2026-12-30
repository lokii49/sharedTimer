const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const script = fs.readFileSync(path.join(__dirname, '../t.html'), 'utf8').match(/<script>([\s\S]*?)<\/script>/)[1];
const epoch = 1800000000;
const phases = [
  { label: 'Work & focus 💫', kind: 'timer', duration: 60, alarmEnabled: true, vibrationEnabled: false },
  { label: 'Rest / tea', kind: 'timer', duration: 30, alarmEnabled: false, vibrationEnabled: true }
];
function page(extra = {}, env = {}) {
  let now = epoch;
  let callback;
  let intervalCount = 0;
  const classList = set => ({ toggle(name, value) { value ? set.add(name) : set.delete(name); }, has: name => set.has(name) });
  const elements = Object.fromEntries(['label', 'clock', 'status', 'phase', 'calendar', 'open', 'qrcard', 'qr', 'dhint', 'awake', 'full', 'dcaption', 'dbar', 'dbarfill',
    'celebrate', 'cmsg', 'cemoji', 'cfrom', 'confetti']
    .map(id => [id, { textContent: '', hidden: true, style: {}, children: [], classList: classList(new Set()), addEventListener() {},
      appendChild(node) { this.children.push(node); } }]));
  const classes = new Set();
  const appended = [];
  const listeners = {};
  const document = { title: '', getElementById: id => elements[id], body: { dataset: {}, style: {}, classList: classList(classes) },
    head: { appendChild(node) { appended.push(node); } }, createElement: tag => ({ tag, style: {} }),
    documentElement: {}, visibilityState: 'visible', addEventListener(type, fn) { listeners[type] = fn; } };
  const params = { id: 'test-id', label: 'Sequence', end: String(epoch + 60), dur: '60', kind: 'timer', ...extra };
  // Encoded the way the app's url() does (spaces %20, `+` %2B) — URLSearchParams'
  // toString writes spaces as `+`, which the app never sends and reads literally.
  // env.search: a raw query string, as the app's URLComponents would see it.
  const search = env.search !== undefined ? env.search
    : '?' + Object.entries(params).map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join('&');
  class TestDate extends Date { static now() { return now * 1000; } }
  const context = vm.createContext({ document, window: { location: { search, host: env.host || 'mirrornotes.org',
    origin: 'https://' + (env.host || 'mirrornotes.org'), pathname: env.pathname || '/timer' } }, Date: TestDate,
    setTimeout() { return 2; }, clearTimeout() {},
    ...(env.navigator ? { navigator: env.navigator } : {}),
    URLSearchParams, TextEncoder, Blob, URL: { createObjectURL() { return 'blob:calendar'; }, revokeObjectURL() {} }, setInterval(fn) { intervalCount++; callback = fn; return 1; }, clearInterval() { callback = null; } });
  vm.runInContext(script, context);
  return { context, elements, document, classes, appended, listeners, intervalCount, advance(seconds) { now = epoch + seconds; if (callback) callback(); } };
}
function seq(overrides = {}) {
  return JSON.stringify({ version: 1, sequence: { phases, loopCount: 3, phaseIndex: 0, loopIndex: 0, ...overrides } });
}
test('sequence changes phases and loops from its shared boundary', () => {
  const p = page({ seq: seq() });
  assert.equal(p.elements.label.textContent, phases[0].label);
  assert.equal(p.elements.phase.textContent, 'Phase 1 of 2 · Loop 1 of 3');
  p.advance(60);
  assert.equal(p.elements.label.textContent, phases[1].label);
  assert.equal(p.elements.phase.textContent, 'Phase 2 of 2 · Loop 1 of 3');
  p.advance(200);
  assert.equal(p.elements.phase.textContent, 'Phase 1 of 2 · Loop 3 of 3');
  p.advance(270);
  assert.equal(p.elements.phase.textContent, 'Sequence complete');
  assert.equal(p.elements.clock.textContent, '00:00');
  assert(p.classes.has('done'));
});
test('late opening catches up across several phase boundaries', () => {
  const p = page({ seq: seq(), end: String(epoch - 150) });
  assert.equal(p.elements.phase.textContent, 'Phase 1 of 2 · Loop 3 of 3');
  assert.equal(p.elements.clock.textContent, '00:30');
});
test('a future start with an end before it is invalid, like the app (core F3)', () => {
  const p = page({ seq: seq(), start: String(epoch + 3600), end: String(epoch + 60) });
  assert(p.elements.status.textContent.includes('invalid'));
});
test('a scheduled one-phase, one-loop sequence says "1 phase · 1 loop" (core F11)', () => {
  const one = JSON.stringify({ version: 1, sequence: { phases: [phases[0]], loopCount: 1, phaseIndex: 0, loopIndex: 0 } });
  const p = page({ seq: one, start: String(epoch + 120), end: String(epoch + 120 + phases[0].duration) });
  assert.equal(p.elements.phase.textContent, '1 phase · 1 loop');
});
test('paused sequence preserves its current phase and frozen time', () => {
  const p = page({ seq: seq({ phaseIndex: 1, loopIndex: 1 }), end: String(epoch - 100), paused: '25' });
  assert.equal(p.elements.phase.textContent, 'Phase 2 of 2 · Loop 2 of 3');
  assert.equal(p.elements.status.textContent, 'Paused');
  assert.equal(p.elements.clock.textContent, '00:25');
  assert.equal(p.intervalCount, 0);
});
test('scheduled sequence counts to start before showing phase time', () => {
  const p = page({ seq: seq(), start: String(epoch + 120), end: String(epoch + 180) });
  assert.equal(p.elements.phase.textContent, '2 phases · 3 loops');
  assert(p.elements.status.textContent.startsWith('Starts '));
  assert.equal(p.elements.clock.textContent, '02:00');
  p.advance(120);
  assert.equal(p.elements.phase.textContent, 'Phase 1 of 2 · Loop 1 of 3');
  assert.equal(p.elements.clock.textContent, '01:00');
});
test('plain running and paused links retain their display', () => {
  const p = page();
  assert.equal(p.elements.clock.textContent, '01:00');
  assert.equal(p.elements.phase.hidden, true);
  assert.equal(page({ paused: '80' }).elements.clock.textContent, '01:20');
});
test('expired links render without starting an interval or throwing', () => {
  // Over an hour past the end: no overtime count, so nothing left to tick.
  const p = page({ end: String(epoch - 3601) });
  assert.equal(p.elements.status.textContent, "Time's up");
  assert.equal(p.intervalCount, 0);
  const done = page({ seq: seq(), end: String(epoch - 1000) });
  assert.equal(done.elements.phase.textContent, 'Sequence complete');
  assert.equal(done.intervalCount, 0);
});
test('invalid definitions and unsupported versions fail clearly', () => {
  for (const value of ['bad', '{}', JSON.stringify({ version: 2, sequence: { phases, loopCount: 3, phaseIndex: 0, loopIndex: 0 } }), seq({ loopCount: 1e20 }), seq({ phases: [] }), seq({ phaseIndex: -1 })]) {
    const p = page({ seq: value });
    assert.equal(p.elements.clock.textContent, '--:--');
    assert.equal(p.intervalCount, 0);
    assert(p.elements.status.textContent.includes('invalid'));
  }
});
test('numbers parse strictly and out-of-range values are rejected like the app', () => {
  assert.equal(page({ end: String(epoch + 60) + 'abc' }).elements.status.textContent, 'No timer data in this link.');
  assert(page({ paused: '-5' }).elements.status.textContent.includes('invalid'));
  assert(page({ dur: '0' }).elements.status.textContent.includes('invalid'));
  assert.equal(page({ paused: '80' }).elements.clock.textContent, '01:20');
});
// Verdicts from the app's own TimerPayload.from(url:) (TimerModel.swift,
// TimerSequenceWire.swift and AnnualRecurrence.swift compiled with swiftc on macOS,
// fed these exact query strings, 2026-11-13). The page must accept exactly the same.
test('the page accepts exactly the links the app accepts', () => {
  const E = 4102444800;
  const ph = (o = {}) => ({ label: 'Work', kind: 'timer', duration: 60, alarmEnabled: true, vibrationEnabled: false, ...o });
  const sq = (ps, extra = {}) => encodeURIComponent(JSON.stringify({ version: 1, sequence: { phases: ps, loopCount: 2, phaseIndex: 0, loopIndex: 0, ...extra } }));
  const base = `id=a&label=L&end=${E}&dur=60`;
  const cases = [
    ['plain', base, true],
    ['no dur', `id=a&label=L&end=${E}`, true],
    ['end 1e300', 'id=a&label=L&end=1e300&dur=60', false],
    ['end inf', 'id=a&label=L&end=inf&dur=60', false],
    ['end %20n', `id=a&label=L&end=%20${E}&dur=60`, false],
    ['end +n', `id=a&label=L&end=+${E}&dur=60`, true],
    ['end hex', 'id=a&label=L&end=0xF486C380&dur=60', true],
    ['end 0X hex', 'id=a&label=L&end=0XF486C380&dur=60', false],
    ['end trailing %20', `id=a&label=L&end=${E}%20&dur=60`, false],
    ['end empty', 'id=a&label=L&end=&dur=60', false],
    ['dur 1e13', `id=a&label=L&end=${E}&dur=1e13`, false],
    ['dur 1e12', `id=a&label=L&end=${E}&dur=1e12`, true],
    ['dur nan', `id=a&label=L&end=${E}&dur=nan`, false],
    ['dur inf', `id=a&label=L&end=${E}&dur=inf`, false],
    ['dur abc', `id=a&label=L&end=${E}&dur=abc`, true],
    ['dur 0', `id=a&label=L&end=${E}&dur=0`, false],
    ['dur %2060', `id=a&label=L&end=${E}&dur=%2060`, true],
    ['paused 1e13', `${base}&paused=1e13`, false],
    ['paused 1e12', `${base}&paused=1e12`, true],
    ['paused -1', `${base}&paused=-1`, false],
    ['paused nan', `${base}&paused=NaN`, false],
    ['paused abc', `${base}&paused=abc`, true],
    ['ext 1e300', `${base}&ext=1e300`, true],
    ['no id', `label=L&end=${E}&dur=60`, false],
    ['empty id', `id=&label=L&end=${E}&dur=60`, false],
    ['id 513 bytes', `id=${'a'.repeat(513)}&label=L&end=${E}&dur=60`, false],
    ['id 512 bytes', `id=${'a'.repeat(512)}&label=L&end=${E}&dur=60`, true],
    ['no label', `id=a&end=${E}&dur=60`, false],
    ['label without =', `id=a&label&end=${E}&dur=60`, false],
    ['empty label', `id=a&label=&end=${E}&dur=60`, true],
    ['phase label U+0085', `${base}&seq=${sq([ph({ label: '\u0085' })])}`, false],
    ['phase label U+200B', `${base}&seq=${sq([ph({ label: '\u200B' })])}`, false],
    ['phase label U+FEFF', `${base}&seq=${sq([ph({ label: '\uFEFF' })])}`, true],
    ['phase label U+3000', `${base}&seq=${sq([ph({ label: '\u3000' })])}`, false],
    ['phase without kind', `${base}&seq=${sq([{ label: 'W', duration: 60, alarmEnabled: true, vibrationEnabled: true }])}`, true],
    ['phase without toggles', `${base}&seq=${sq([{ label: 'W', kind: 'countdown', duration: 60 }])}`, true],
    ['phase null kind', `${base}&seq=${sq([ph({ kind: null })])}`, true],
    ['phase bad kind', `${base}&seq=${sq([ph({ kind: 'bogus' })])}`, false],
    ['phase numeric toggle', `${base}&seq=${sq([ph({ alarmEnabled: 1 })])}`, false],
    ['phase string duration', `${base}&seq=${sq([ph({ duration: '60' })])}`, false],
    ['sequence without indices', `${base}&seq=${encodeURIComponent(JSON.stringify({ version: 1, sequence: { phases: [ph()] } }))}`, true],
    ['sequence loopCount 2.5', `${base}&seq=${sq([ph()], { loopCount: 2.5 })}`, false],
    ['start empty', `${base}&seq=${sq([ph()])}&start=`, false],
    ['start abc', `${base}&seq=${sq([ph()])}&start=abc`, false],
    ['start without =', `${base}&seq=${sq([ph()])}&start`, true],
    ['start past', `${base}&seq=${sq([ph()])}&start=1000`, true],
    ['start ignored without seq', `${base}&start=abc`, true],
  ];
  for (const [name, query, accepted] of cases) {
    const p = page({}, { search: '?' + query });
    const status = p.elements.status.textContent;
    const rendered = !status.includes('invalid') && status !== 'No timer data in this link.';
    assert.equal(rendered, accepted, `${name}: ${status}`);
    assert.equal(p.elements.open.hidden, !accepted, `${name}: Open in Timer`);
  }
  // Defaults the app fills in for a phase are what the page shows.
  const p = page({}, { search: `?${base}&seq=${sq([{ label: 'W', duration: 90 }])}` });
  assert.equal(p.elements.label.textContent, 'W');
  assert.equal(p.elements.phase.textContent, 'Phase 1 of 1 · Loop 1 of 2');
});
test('an extended sequence phase drains against its whole run, a later phase does not (core F9)', () => {
  const p = page({ display: '1', seq: seq(), end: String(epoch + 120), dur: '60', ext: '60' });
  p.advance(60);
  assert.equal(p.elements.dbarfill.style.width, '50.00%');
  p.advance(135);
  assert.equal(p.elements.phase.textContent, 'Phase 2 of 2 · Loop 1 of 3');
  assert.equal(p.elements.dbarfill.style.width, '50.00%');
});
test('sky stops match Sky.swift, and a link paused at 0 is mist like the app (core F8)', () => {
  const swift = fs.readFileSync(path.join(__dirname, '../../sharedTimer/Shared/Sky.swift'), 'utf8');
  const html = fs.readFileSync(path.join(__dirname, '../t.html'), 'utf8');
  const stops = text => [...text.matchAll(/Stop\(r: ([\d.]+), g: ([\d.]+), b: ([\d.]+)\)/g)].map(m => m.slice(1).map(v => Math.round(Number(v) * 255)));
  const block = (name, end) => { const i = swift.indexOf(`static let ${name} = `); return swift.slice(i, swift.indexOf(end, i)); };
  const web = name => JSON.parse('[' + new RegExp(`${name}:\\s*\\{ fresh: (\\[\\[.*?\\]\\]),\\s*drained: (\\[\\[.*?\\]\\])`).exec(html).slice(1).join(',') + ']');
  for (const name of ['ember', 'dusk', 'night']) {
    const s = stops(block(name, '\n    )'));
    assert.deepEqual(web(name), [s.slice(0, 3), s.slice(3)], name);
  }
  const mist = stops(block('mist', ']\n'));
  assert.deepEqual(web('mist'), [mist, mist]);
  const over = stops(block('overcast', ']\n'));
  assert.deepEqual(web('over'), [over, over]);
  const p = page({ end: String(epoch - 10), dur: '60', paused: '0' });
  assert(p.document.body.style.background.includes(`rgb(${mist[0].join(',')})`));
});
test('an extended link drains against the whole run without throwing', () => {
  const p = page({ end: String(epoch + 240), dur: '300', ext: '300' });
  assert.equal(p.elements.clock.textContent, '04:00');
  assert.equal(p.intervalCount, 1);
});
test('Unicode and HTML in phase labels remain plain text', () => {
  const p = page({ seq: seq({ phases: [{ ...phases[0], label: '<script>alert(1)</script> 💫' }] }) });
  assert.equal(p.elements.label.textContent, '<script>alert(1)</script> 💫');
});

function annualRule(overrides = {}) {
  return JSON.stringify({ version: 1, recurrence: { month: 2, day: 29, hour: 9, minute: 30, second: 0, timeZoneID: 'GMT', ...overrides } });
}
function evaluate(p, js) { return vm.runInContext(js, p.context); }
test('yearly links catch up missed years and keep paused occurrences frozen', () => {
  const p = page({ kind: 'countdown', annual: annualRule(), end: String(Date.parse('2020-02-29T09:30:00Z') / 1000) });
  assert.equal(p.elements.phase.textContent, 'Repeats yearly · GMT');
  assert(!p.classes.has('done'));
  assert.equal(evaluate(p, 'nextAnnual(recurrence, Date.parse("2029-02-28T09:30:00Z") / 1000)'), Date.parse('2030-02-28T09:30:00Z') / 1000);
  const paused = page({ kind: 'countdown', annual: annualRule(), end: String(epoch - 100), paused: '25' });
  assert.equal(paused.elements.clock.textContent, '00:25');
  assert.equal(paused.intervalCount, 0);
  assert(paused.elements.calendar.hidden);
});
test('yearly leap day and daylight-saving match the native calendar rules', () => {
  const p = page();
  const leap = JSON.parse(annualRule()).recurrence;
  p.context.rule = leap;
  assert.equal(evaluate(p, 'annualDate(rule, 2029)'), Date.parse('2029-02-28T09:30:00Z') / 1000);
  assert.equal(evaluate(p, 'annualDate(rule, 2032)'), Date.parse('2032-02-29T09:30:00Z') / 1000);
  p.context.rule = { ...leap, month: 3, day: 14, hour: 2, minute: 30, timeZoneID: 'America/New_York' };
  assert.equal(evaluate(p, 'annualDate(rule, 2027)'), Date.parse('2027-03-14T07:00:00Z') / 1000);
  p.context.rule = { ...leap, month: 11, day: 1, hour: 1, minute: 30, timeZoneID: 'America/New_York' };
  assert.equal(evaluate(p, 'annualDate(rule, 2026)'), Date.parse('2026-11-01T05:30:00Z') / 1000);
});
test('a seq, annual or repeat item with no "=" is rejected like the app does (core F1)', () => {
  for (const item of ['seq', 'annual', 'repeat']) {
    const p = page({}, { search: `?id=a&label=T&end=${epoch + 60}&dur=60&kind=countdown&${item}` });
    assert(p.elements.status.textContent.includes('invalid'), item);
  }
  // Only the first item counts, as in the app: a later bare "seq" after a real one is ignored.
  const later = page({}, { search: `?id=a&label=T&end=${epoch + 60}&dur=60&kind=timer&seq=${encodeURIComponent(seq())}&seq` });
  assert.equal(later.elements.phase.textContent, 'Phase 1 of 2 · Loop 1 of 3');
});
test('invalid annual links and mixed sequences are rejected', () => {
  for (const annual of [annualRule({ month: 13 }), annualRule({ day: 30 }), annualRule({ hour: 24 }), annualRule({ timeZoneID: 'No/Such_Zone' }), '{}', 'x'.repeat(2049)]) {
    const p = page({ kind: 'countdown', annual });
    assert(p.elements.status.textContent.includes('invalid'));
    assert(p.elements.calendar.hidden);
  }
  assert(page({ seq: seq(), annual: annualRule() }).elements.status.textContent.includes('invalid'));
  assert(page({ annual: annualRule() }).elements.status.textContent.includes('invalid'));
});
test('plain Calendar export is a UTC event with escaped and folded text', () => {
  const p = page({ kind: 'countdown' });
  p.context.title = 'Birthday 🎉 '.repeat(12) + '\r\nBEGIN:VEVENT;hello,world\\';
  const ics = evaluate(p, 'calendarICS(title, 1800000000, null, "test-id")');
  assert(ics.startsWith('BEGIN:VCALENDAR\r\nVERSION:2.0\r\n'));
  assert(ics.endsWith('END:VCALENDAR\r\n'));
  assert(ics.includes('DTSTART:20270115T080000Z\r\n'));
  assert.equal((ics.match(/\r\nBEGIN:VEVENT\r\n/g) || []).length, 1);
  assert(ics.includes('\\nBEGIN:VEVENT\\;hello\\,world\\\\'));
  assert(ics.split('\r\n').every(line => Buffer.byteLength(line) <= 75));
  assert(!ics.includes('RRULE:'));
});
test('annual Calendar export carries its time zone and leap-day recurrence', () => {
  const p = page();
  p.context.rule = JSON.parse(annualRule({ timeZoneID: 'America/New_York' })).recurrence;
  const ics = evaluate(p, 'calendarICS("Birthday", annualDate(rule, 2028), rule, "annual-id")');
  assert(ics.includes('BEGIN:VTIMEZONE\r\nTZID:America/New_York\r\n'));
  assert(ics.includes('BEGIN:DAYLIGHT\r\n'));
  assert(ics.includes('BEGIN:STANDARD\r\n'));
  assert(ics.includes('DTSTART;TZID=America/New_York:20280229T093000\r\n'));
  assert(ics.includes('RRULE:FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=-1\r\n'));
  assert(ics.split('\r\n').every(line => Buffer.byteLength(line) <= 75));
});
test('a shifted first occurrence does not shift subsequent Calendar anniversaries', () => {
  const p = page();
  p.context.rule = JSON.parse(annualRule()).recurrence;
  const ics = evaluate(p, 'calendarICS("Birthday", annualDate(rule, 2028) + 60, rule)');
  assert(ics.includes('DTSTART;TZID=GMT:20280229T093000\r\n'));
  assert(ics.includes('EXDATE:20280229T093000Z\r\n'));
  assert(ics.includes('RDATE:20280229T093100Z\r\n'));
});
test('Calendar download appears for countdowns and stays hidden for timers and pauses', () => {
  const countdown = page({ kind: 'countdown' });
  assert(!countdown.elements.calendar.hidden);
  assert.equal(countdown.elements.calendar.href, 'blob:calendar');
  assert(page().elements.calendar.hidden);
  assert(page({ kind: 'countdown', paused: '10' }).elements.calendar.hidden);
});
test('Calendar export explicitly includes anniversary times inside a daylight-saving gap', () => {
  const p = page();
  p.context.rule = JSON.parse(annualRule({ month: 3, day: 14, hour: 2, minute: 30, timeZoneID: 'America/New_York' })).recurrence;
  const ics = evaluate(p, 'calendarICS("Anniversary", annualDate(rule, 2026), rule)');
  assert(ics.includes('EXDATE:20270314T073000Z\r\n'));
  assert(ics.includes('RDATE:20270314T070000Z\r\n'));
  const initialGap = evaluate(p, 'calendarICS("Anniversary", annualDate(rule, 2027), rule)');
  assert(initialGap.includes('DTSTART;TZID=America/New_York:20280314T023000\r\n'));
  assert(initialGap.includes('RDATE:20270314T070000Z\r\n'));
  assert(!initialGap.includes('EXDATE:20280314T063000Z\r\n'));
});
test('Calendar export never excludes the valid time replacing a spring gap', () => {
  const p = page();
  p.context.rule = JSON.parse(annualRule({ month: 3, day: 14, hour: 2, minute: 0, timeZoneID: 'America/New_York' })).recurrence;
  const ics = evaluate(p, 'calendarICS("Anniversary", annualDate(rule, 2026), rule)');
  assert(ics.includes('RDATE:20270314T070000Z\r\n'));
  assert(!ics.includes('EXDATE:20270314T070000Z\r\n'));
});
test('Calendar export chooses the first autumn time without excluding it', () => {
  const p = page();
  p.context.rule = JSON.parse(annualRule({ month: 11, day: 1, hour: 1, minute: 30, timeZoneID: 'America/New_York' })).recurrence;
  const ics = evaluate(p, 'calendarICS("Anniversary", annualDate(rule, 2026), rule)');
  assert(ics.includes('RDATE:20261101T053000Z\r\n'));
  assert(ics.includes('EXDATE:20261101T063000Z\r\n'));
  assert(!ics.includes('EXDATE:20261101T053000Z\r\n'));
});
test('fixed-offset time zones from Calendar remain valid on the web and in export', () => {
  const p = page({ kind: 'countdown', annual: annualRule({ timeZoneID: 'GMT+0530' }) });
  assert(!p.elements.status.textContent.includes('invalid'));
  p.context.rule = JSON.parse(annualRule({ timeZoneID: 'GMT+0530' })).recurrence;
  assert.equal(evaluate(p, 'annualDate(rule, 2029)'), Date.parse('2029-02-28T04:00:00Z') / 1000);
  const ics = evaluate(p, 'calendarICS("Birthday", annualDate(rule, 2029), rule)');
  assert(ics.includes('TZID:GMT+0530\r\n'));
  assert(ics.includes('TZOFFSETTO:+0530\r\n'));
});
test('a finished plain timer counts up for an hour, then stops', () => {
  const p = page({});  // ends at epoch + 60
  p.advance(60 + 133);
  assert.equal(p.elements.clock.textContent, '+02:13');
  assert(p.classes.has('done') && p.classes.has('overtime'));
  p.advance(60 + 3600);
  assert.equal(p.elements.clock.textContent, '00:00');
  assert(!p.classes.has('overtime'));
});
test('sequences and paused timers never show overtime', () => {
  const s = page({ seq: seq(), end: String(epoch - 1000) });
  assert(!s.classes.has('overtime'));
  const paused = page({ paused: '0', end: String(epoch - 10) });
  assert(!paused.classes.has('overtime'));
});
test('Open in Timer goes through the old host on iPhone and to the App Store elsewhere', () => {
  const iphone = { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X)', platform: 'iPhone', maxTouchPoints: 5 };
  const onPhone = page({}, { navigator: iphone });
  assert.equal(onPhone.elements.open.hidden, false);
  assert(onPhone.elements.open.href.startsWith('https://lokii49.github.io/sharedTimer/t.html?'));
  assert(onPhone.elements.open.href.includes('end=' + (epoch + 60)));
  const oldHost = page({}, { navigator: iphone, host: 'lokii49.github.io' });
  assert.equal(oldHost.elements.open.href, 'https://apps.apple.com/app/apple-store/id6804558361?pt=128488188&ct=shared-timer-page&mt=8');
  const android = page({}, { navigator: { userAgent: 'Mozilla/5.0 (Linux; Android 15)', platform: 'Linux', maxTouchPoints: 5 } });
  assert.equal(android.elements.open.href, 'https://apps.apple.com/app/apple-store/id6804558361?pt=128488188&ct=shared-timer-page&mt=8');
  assert.equal(android.elements.open.textContent, 'Get Timer for iPhone');
  const invalid = page({ seq: 'bad' }, { navigator: iphone });
  assert.equal(invalid.elements.open.hidden, true);
});
test('weekly and monthly repeats follow their rule and export a matching RRULE', () => {
  const weekly = annualRule({ frequency: 'weekly', weekday: 3, month: 1, day: 5, hour: 9, minute: 0 });  // Tuesdays 09:00
  const p = page({ kind: 'countdown', repeat: weekly, end: String(Date.parse('2027-01-05T09:00:00Z') / 1000) });
  assert.equal(p.elements.phase.textContent, 'Repeats weekly · GMT');
  assert.equal(evaluate(p, 'nextAnnual(recurrence, Date.parse("2027-03-10T10:00:00Z") / 1000)'), Date.parse('2027-03-16T09:00:00Z') / 1000);
  const ics = evaluate(p, 'calendarICS("Standup", Date.parse("2027-03-16T09:00:00Z") / 1000, recurrence, "x")');
  assert(ics.includes('RRULE:FREQ=WEEKLY;BYDAY=TU'));

  const monthly = annualRule({ frequency: 'monthly', month: 1, day: 31, hour: 9, minute: 0 });
  const m = page({ kind: 'countdown', repeat: monthly, end: String(Date.parse('2027-01-31T09:00:00Z') / 1000) });
  assert.equal(evaluate(m, 'nextAnnual(recurrence, Date.parse("2027-02-01T00:00:00Z") / 1000)'), Date.parse('2027-02-28T09:00:00Z') / 1000);
  assert(evaluate(m, 'calendarICS("Rent", Date.parse("2027-02-28T09:00:00Z") / 1000, recurrence, "x")').includes('BYMONTHDAY=28,29,30,31;BYSETPOS=-1'));
});
test('an extended daily or weekly occurrence exports the rule series plus a moved date', () => {
  const daily = annualRule({ frequency: 'daily', month: 1, day: 4, hour: 9, minute: 0 });
  const p = page({ kind: 'countdown', repeat: daily, end: String(Date.parse('2027-01-04T09:15:00Z') / 1000) });
  const ics = evaluate(p, 'calendarICS("Standup", Date.parse("2027-01-04T09:15:00Z") / 1000, recurrence, "x")');
  assert(ics.includes('DTSTART;TZID=GMT:20270104T090000'), ics);
  assert(ics.includes('EXDATE:20270104T090000Z') && ics.includes('RDATE:20270104T091500Z'));
  // Unextended: no EXDATE/RDATE.
  const plain = evaluate(p, 'calendarICS("Standup", Date.parse("2027-01-05T09:00:00Z") / 1000, recurrence, "x")');
  assert(plain.includes('DTSTART;TZID=GMT:20270105T090000') && !plain.includes('EXDATE') && !plain.includes('RDATE'));
  // Weekly Tuesday 23:30 extended past midnight stays a Tuesday-23:30 series.
  const weekly = annualRule({ frequency: 'weekly', weekday: 3, month: 1, day: 5, hour: 23, minute: 30 });
  const w = page({ kind: 'countdown', repeat: weekly, end: String(Date.parse('2027-01-06T00:30:00Z') / 1000) });
  const wics = evaluate(w, 'calendarICS("Late", Date.parse("2027-01-06T00:30:00Z") / 1000, recurrence, "x")');
  assert(wics.includes('DTSTART;TZID=GMT:20270105T233000') && wics.includes('RDATE:20270106T003000Z'), wics);
});
test('a daily series whose first occurrence falls in a spring gap starts on the rule time', () => {
  // 02:30 doesn't exist in New York on 2027-03-14; the app moves it to 03:00 EDT (07:00Z).
  const daily = annualRule({ frequency: 'daily', month: 3, day: 13, hour: 2, minute: 30, timeZoneID: 'America/New_York' });
  const p = page({ kind: 'countdown', repeat: daily, end: String(Date.parse('2027-03-14T07:00:00Z') / 1000) });
  const ics = evaluate(p, 'calendarICS("Early", Date.parse("2027-03-14T07:00:00Z") / 1000, recurrence, "x")');
  assert(ics.includes('DTSTART;TZID=America/New_York:20270315T023000'), ics);
  // The moved first one is only an RDATE (it's before DTSTART, nothing to exclude);
  // later spring-forward days get their own correction.
  assert(ics.includes('RDATE:20270314T070000Z') && !ics.includes('EXDATE:20270314'), ics);
  assert(ics.includes('RDATE:20280312T070000Z') && ics.includes('EXDATE:20280312T073000Z'), ics);
});
test('a daily series corrects every later spring gap and autumn repeat, in UTC', () => {
  // 02:30 daily in New York: the app rings at 03:00 EDT (07:00Z) on spring-forward days.
  const gap = annualRule({ frequency: 'daily', month: 1, day: 4, hour: 2, minute: 30, timeZoneID: 'America/New_York' });
  const p = page({ kind: 'countdown', repeat: gap, end: String(Date.parse('2027-01-04T07:30:00Z') / 1000) });
  const ics = evaluate(p, 'calendarICS("Early", Date.parse("2027-01-04T07:30:00Z") / 1000, recurrence, "x")');
  assert(ics.includes('DTSTART;TZID=America/New_York:20270104T023000\r\n'), ics);
  for (const day of ['20270314', '20280312', '20290311']) {
    assert(ics.includes(`RDATE:${day}T070000Z\r\n`), day);
    // Both readings of the nonexistent 02:30 are excluded; the app's 03:00 is not.
    assert(ics.includes(`EXDATE:${day}T063000Z\r\n`) && ics.includes(`EXDATE:${day}T073000Z\r\n`), day);
    assert(!ics.includes(`EXDATE:${day}T070000Z`), day);
  }
  // Ordinary days and autumn (02:30 isn't repeated) get nothing.
  assert(!/(EXDATE|RDATE):2027031[35]/.test(ics) && !/(EXDATE|RDATE):20271107/.test(ics));
  // 01:30 daily: the fall-back day's first copy (EDT, 05:30Z) is the app's; the second goes.
  const repeat = annualRule({ frequency: 'daily', month: 1, day: 4, hour: 1, minute: 30, timeZoneID: 'America/New_York' });
  const r = page({ kind: 'countdown', repeat, end: String(Date.parse('2027-01-04T06:30:00Z') / 1000) });
  const rics = evaluate(r, 'calendarICS("Late", Date.parse("2027-01-04T06:30:00Z") / 1000, recurrence, "x")');
  for (const day of ['20271107', '20281105', '20291104']) {
    assert(rics.includes(`RDATE:${day}T053000Z\r\n`), day);
    assert(rics.includes(`EXDATE:${day}T063000Z\r\n`), day);
    assert(!rics.includes(`EXDATE:${day}T053000Z`), day);
  }
  assert(!/(EXDATE|RDATE):20270314/.test(rics), 'spring 01:30 exists');
  // Weekly only on its weekday; monthly only on its day.
  const weekly = annualRule({ frequency: 'weekly', weekday: 1, month: 1, day: 3, hour: 2, minute: 30, timeZoneID: 'America/New_York' }); // Sundays
  const w = page({ kind: 'countdown', repeat: weekly, end: String(Date.parse('2027-01-03T07:30:00Z') / 1000) });
  const wics = evaluate(w, 'calendarICS("Sun", Date.parse("2027-01-03T07:30:00Z") / 1000, recurrence, "x")');
  assert(wics.includes('RDATE:20280312T070000Z\r\n'));
  const tuesday = annualRule({ frequency: 'weekly', weekday: 3, month: 1, day: 5, hour: 2, minute: 30, timeZoneID: 'America/New_York' });
  const t = page({ kind: 'countdown', repeat: tuesday, end: String(Date.parse('2027-01-05T07:30:00Z') / 1000) });
  assert(!evaluate(t, 'calendarICS("Tue", Date.parse("2027-01-05T07:30:00Z") / 1000, recurrence, "x")').includes('RDATE'));
  const monthly = annualRule({ frequency: 'monthly', month: 1, day: 12, hour: 2, minute: 30, timeZoneID: 'America/New_York' });
  const m = page({ kind: 'countdown', repeat: monthly, end: String(Date.parse('2027-01-12T07:30:00Z') / 1000) });
  const mics = evaluate(m, 'calendarICS("12th", Date.parse("2027-01-12T07:30:00Z") / 1000, recurrence, "x")');
  assert(mics.includes('RDATE:20280312T070000Z\r\n') && !mics.includes('20270314T07'));
  assert(mics.split('\r\n').every(line => Buffer.byteLength(line) <= 75));
});
test('a link carrying both annual and repeat, or repeat on a timer, is invalid', () => {
  const weekly = annualRule({ frequency: 'weekly', weekday: 3 });
  assert.equal(page({ kind: 'countdown', annual: annualRule(), repeat: weekly }).elements.clock.textContent, '--:--');
  assert.equal(page({ kind: 'timer', repeat: weekly }).elements.clock.textContent, '--:--');
  assert.equal(page({ kind: 'countdown', repeat: annualRule({ frequency: 'yearly' }) }).elements.clock.textContent, '--:--');
});
test('a yearly occurrence moved into the next year keeps that year\'s anniversary in the export', () => {
  const p = page();
  p.context.rule = JSON.parse(annualRule({ month: 12, day: 31, hour: 9, minute: 0, timeZoneID: 'America/New_York' })).recurrence;
  // Dec 31 2026 09:00 extended by two days, into 2027.
  const ics = evaluate(p, 'calendarICS("NYE", annualDate(rule, 2026) + 2 * 86400, rule)');
  assert(ics.includes('DTSTART;TZID=America/New_York:20261231T090000\r\n'));
  assert(ics.includes('EXDATE:20261231T140000Z\r\n'));
  assert(ics.includes('RDATE:20270102T140000Z\r\n'));
  assert(!ics.includes('20271231'), 'Dec 31 2027 must stay in the series');
});
test('old links with a literal + in the recurrence time zone stay valid, like in the app', () => {
  // 1.0.4–1.0.6 sent `+` unescaped; the app reads it literally (URLComponents).
  const annual = encodeURIComponent(annualRule({ timeZoneID: 'GMT+0530' })).replace(/%2B/g, '+');
  const p = page({}, { search: `?id=a&label=C++&end=${epoch + 3600}&dur=3600&kind=countdown&annual=${annual}` });
  assert(!p.elements.status.textContent.includes('invalid'));
  assert.equal(p.elements.label.textContent, 'C++');
});
test('recurrence envelopes are judged like the app decodes them', () => {
  // Missing hour/minute/second default to 0 in the app (decodeIfPresent).
  const bare = JSON.stringify({ version: 1, recurrence: { month: 3, day: 1, timeZoneID: 'GMT' } });
  assert(!page({ kind: 'countdown', annual: bare }).elements.status.textContent.includes('invalid'));
  // A non-integer weekday fails the app's Int decode, whatever the frequency.
  assert(page({ kind: 'countdown', annual: annualRule({ weekday: 'x' }) }).elements.status.textContent.includes('invalid'));
  assert(page({ kind: 'countdown', annual: annualRule({ weekday: 2.5 }) }).elements.status.textContent.includes('invalid'));
  // null is absent to decodeIfPresent.
  assert(!page({ kind: 'countdown', annual: annualRule({ weekday: null, hour: null }) }).elements.status.textContent.includes('invalid'));
});

test('a multi-day clock is sized to fit on one line', () => {
  const short = page({ end: String(epoch + 300), dur: '300' });
  assert.equal(short.elements.clock.textContent, '05:00');
  assert.match(short.elements.clock.style.fontSize, /\/ 3\.10\)\)$/);
  const long = page({ end: String(epoch + 99 * 86400 + 7 * 3600), dur: '8640000', kind: 'countdown' });
  assert.equal(long.elements.clock.textContent, '99d 07:00:00');
  assert.match(long.elements.clock.style.fontSize, /\/ 7\.44\)\)$/);
  // Rewritten only when the length changes.
  long.elements.clock.style.fontSize = 'kept';
  long.advance(1);
  assert.equal(long.elements.clock.style.fontSize, 'kept');
});

test('display=1 shows the timer for a room and loads the QR library; the normal page does neither', () => {
  const plain = page();
  assert(!plain.classes.has('display'));
  assert.equal(plain.appended.length, 0);
  assert.equal(plain.elements.dhint.hidden, true);
  assert.equal(plain.elements.qrcard.hidden, true);
  assert(plain.elements.clock.style.fontSize.startsWith('min(clamp(56px'));

  const shown = page({ display: '1' });
  assert(shown.classes.has('display'));
  assert.equal(shown.elements.dhint.hidden, false);
  assert.deepEqual(shown.appended.map(node => node.src), ['timer-qr.js']);
  assert.equal(shown.elements.clock.style.fontSize, 'min(16vw, 30vh, calc((88vw - var(--qrspace, 0px)) / 3.10))');
  assert.equal(shown.elements.clock.textContent, '01:00');

  // Upright, the day count gets its own line: marked here, stacked by the portrait CSS.
  const days = page({ display: '1', kind: 'countdown', end: String(epoch + 99 * 86400 + 60), dur: '8640000' });
  assert.equal(days.elements.clock.textContent, '99d 00:01:00');
  assert(days.elements.clock.classList.has('has-days'));
  assert(!shown.elements.clock.classList.has('has-days'));
  assert(!page({ kind: 'countdown', end: String(epoch + 99 * 86400), dur: '8640000' }).elements.clock.classList.has('has-days'));

  // The line under the digits gives the day and time a room needs.
  assert.match(days.elements.status.textContent, /2027/);
  assert.match(days.elements.status.textContent, /\d:\d\d/);
  assert.match(shown.elements.status.textContent, /^Ends \d/);
  assert.equal(page({ kind: 'countdown', end: String(epoch + 99 * 86400) }).elements.status.textContent.length, 10);

  // The caption word and Corner's progress line, like the app's; none on the normal page.
  assert.equal(shown.elements.dcaption.textContent, 'Timer');
  assert.equal(shown.elements.dcaption.hidden, false);
  assert.equal(shown.elements.dbar.hidden, false);
  assert.equal(shown.elements.dbarfill.style.width, '0.00%');
  shown.advance(30);
  assert.equal(shown.elements.dbarfill.style.width, '50.00%');
  assert.equal(days.elements.dcaption.textContent, 'Countdown');
  assert.equal(page({ display: '1', paused: '15' }).elements.dbarfill.style.width, '75.00%');
  const over = page({ display: '1', end: String(epoch - 30) });
  assert.equal(over.elements.dcaption.textContent, "Time's up");
  assert.equal(over.elements.dbar.hidden, true);
  assert.equal(plain.elements.dcaption.hidden, true);
  assert.equal(plain.elements.dbar.hidden, true);

  // qr=0 (the app's TV link for a view-only share or with the switch off): no code.
  const noCode = page({ display: '1', qr: '0' });
  assert.equal(noCode.elements.qrcard.hidden, true);
  assert(noCode.classes.has('noqr'));
  assert.equal(noCode.appended.length, 0);

  // Anything but display=1 is the normal page; an invalid link gets no QR code.
  assert(!page({ display: '0' }).classes.has('display'));
  assert.equal(page({ display: '1', end: 'soon' }).appended.length, 0);
});
test('the display QR link drops display and ckshare and keeps every other byte', () => {
  const search = '?id=a&label=C++%20bake%20sale&display=1&end=1800000060&ckshare=https%3A%2F%2Fwww.icloud.com%2Fshare%2Fx&kind=countdown';
  const p = page({}, { search });
  assert.equal(p.context.displayQRURL(p.context.window.location),
    'https://mirrornotes.org/timer?id=a&label=C++%20bake%20sale&end=1800000060&kind=countdown');
  const old = page({}, { search: '?id=a&label=T&end=1800000060&display=1', host: 'lokii49.github.io', pathname: '/sharedTimer/t.html' });
  assert.equal(old.context.displayQRURL(old.context.window.location), 'https://lokii49.github.io/sharedTimer/t.html?id=a&label=T&end=1800000060');
  // Past the app's 1,200-byte limit there is no code at all.
  const long = page({}, { search: '?id=a&end=1800000060&label=' + 'x'.repeat(1200) + '&display=1' });
  assert.equal(long.context.displayQRURL(long.context.window.location), null);
  assert.equal(long.appended.length, 0);
});

// Warn the room (1.0.18, the app's RoomWarning): `warn=<amber>,<red>` under display=1.
test('warn turns the display sky amber, then red, with the words, only while running', () => {
  const p = page({ display: '1', warn: '300,60', end: String(epoch + 600), dur: '600' });
  assert(!p.document.body.style.background.includes('rgb(242,163,58)'), 'not yet: 10 min left');
  p.advance(301);
  assert(p.document.body.style.background.includes('rgb(242,163,58)'), 'amber at 4:59');
  assert.equal(p.elements.status.textContent, '5 min left');
  p.advance(541);
  assert(p.document.body.style.background.includes('rgb(255,74,74)'), 'red at 0:59');
  assert.equal(p.elements.status.textContent, '1 min left');
  p.advance(700);
  assert(!p.document.body.style.background.includes('rgb(255,74,74)'), 'finished keeps the overcast sky');
  // Paused, the normal page, and malformed pairs: no warning.
  const paused = page({ display: '1', warn: '300,60', paused: '30' });
  assert(!paused.document.body.style.background.includes('rgb(255,74,74)'));
  assert.equal(paused.elements.status.textContent, 'Paused');
  const normal = page({ warn: '300,60', end: String(epoch + 30) });
  assert(!normal.document.body.style.background.includes('rgb(255,74,74)'));
  for (const bad of ['60,300', '60,60', '300,0', '300', '300,60,1', '1e3,60', '-300,60', '99999,60'])
    assert(!page({ display: '1', warn: bad, end: String(epoch + 30) }).document.body.style.background.includes('rgb(255,74,74)'), bad);
  // A short run is red from its start; 30 s reads in seconds.
  const plank = page({ display: '1', warn: '120,30', end: String(epoch + 25), dur: '45' });
  assert.equal(plank.elements.status.textContent, '30 sec left');
});
test('the display QR link drops warn too', () => {
  const p = page({}, { search: '?id=a&label=T&end=1800000060&display=1&qr=1&warn=300,60' });
  assert.equal(p.context.displayQRURL(p.context.window.location), 'https://mirrornotes.org/timer?id=a&label=T&end=1800000060');
});

test('the display QR is drawn in Timer\'s style and grows for long links', () => {
  const p = page({});
  vm.runInContext(fs.readFileSync(path.join(__dirname, '../timer-qr.js'), 'utf8') + ';this.qrcode = qrcode;', p.context);
  const qr = p.context.qrcode;
  qr.stringToBytes = qr.stringToBytesFuncs['UTF-8'];
  const make = url => { const c = qr(0, 'M'); c.addData(url, 'Byte'); c.make(); return c; };
  const short = make('https://mirrornotes.org/timer?id=a&label=Pasta&end=1800000060&dur=600&kind=timer');
  const svg = p.context.qrSVG(short);
  const n = short.getModuleCount();
  assert(svg.startsWith('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + (n + 2) + ' ' + (n + 2) + '"'));
  assert(svg.includes('fill="#E8743A"'), 'the drawn tile when the icon is missing');
  // With the app icon: drawn in the middle, clipped to its rounded shape; no drawn tile.
  const withIcon = p.context.qrSVG(short, 'data:image/png;base64,iVBORw0KGgo=');
  assert(withIcon.includes('<image href="data:image/png;base64,iVBORw0KGgo="'), 'the app icon');
  assert(withIcon.includes('clip-path="url(#ic)"'));
  assert(!withIcon.includes('#E8743A'));
  assert.equal((svg.match(/fill-rule="evenodd"/g) || []).length, 3, 'three finder squares');
  // Every dark module outside the finders and the logo is one dot.
  let hole = Math.floor(n * 0.22); if (hole % 2 === 0) hole += 1;
  const h0 = (n - hole) >> 1;
  let expected = 0;
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) {
    const finder = (r < 7 && c < 7) || (r < 7 && c >= n - 7) || (r >= n - 7 && c < 7);
    const logo = r >= h0 && r < h0 + hole && c >= h0 && c < h0 + hole;
    if (short.isDark(r, c) && !finder && !logo) expected++;
  }
  assert.equal((svg.match(/<circle /g) || []).length, expected);
  // Size: an ordinary link keeps the card's own size; a long one gets 3 px a module.
  assert(p.context.qrMinPx(n) <= 200);
  const long = make('https://mirrornotes.org/timer?id=a&end=1800000060&label=' + 'x'.repeat(1100));
  assert(p.context.qrMinPx(long.getModuleCount()) > 380);
  assert.equal(p.context.qrMinPx(200), 420);
});

// Celebrations (Glass Room stage 9): `cel`, Celebration.swift's envelope.
function cel(c) { return JSON.stringify({ version: 1, celebration: { message: 'Happy New Year 2027!', emoji: ['🎆', '🥂', '✨'], effect: 'confetti', floating: true, zone: 'Europe/London', from: 'Sam', ...c } }); }
function inZone(zone, fn) {
  const saved = process.env.TZ;
  process.env.TZ = zone;
  try { return fn(); } finally { if (saved === undefined) delete process.env.TZ; else process.env.TZ = saved; }
}
test('a floating celebration ends at the same wall-clock time on this browser’s clock', () => inZone('Asia/Kolkata', () => {
  // 08:00 in London the next day (epoch is 2027-01-15 08:00 UTC) is 08:00 in Kolkata: 18:30 from now.
  const p = page({ kind: 'countdown', end: String(epoch + 86400), dur: '86400', cel: cel() });
  assert.equal(p.elements.clock.textContent, '18:30:00');
  assert.equal(p.elements.celebrate.hidden, true);
}));
test('a fixed celebration is the same instant everywhere', () => inZone('Asia/Kolkata', () => {
  const p = page({ kind: 'countdown', end: String(epoch + 86400), dur: '86400', cel: cel({ floating: false }) });
  assert.equal(p.elements.clock.textContent, '1d 00:00:00');
}));
test('a paused floating celebration keeps its time left', () => inZone('Asia/Kolkata', () => {
  const p = page({ kind: 'countdown', end: String(epoch + 86400), dur: '86400', paused: '600', cel: cel() });
  assert.equal(p.elements.clock.textContent, '10:00');
}));
test('at zero the celebration shows its words and drops confetti once', () => inZone('Europe/London', () => {
  const p = page({ kind: 'countdown', end: String(epoch + 5), dur: '60', cel: cel() });
  assert.equal(p.elements.celebrate.hidden, true);
  p.advance(6);
  assert.equal(p.elements.celebrate.hidden, false);
  assert.equal(p.elements.cmsg.textContent, 'Happy New Year 2027!');
  assert.equal(p.elements.cemoji.textContent, '🎆 🥂 ✨');
  assert.equal(p.elements.cfrom.textContent, 'From Sam');
  assert.equal(p.elements.confetti.children.length, 60);
  p.advance(7);
  assert.equal(p.elements.confetti.children.length, 60);
}));
test('the moment leads at zero: a bright sky and its words, no "Time\'s up"', () => inZone('Europe/London', () => {
  const p = page({ kind: 'countdown', label: 'New Year', end: String(epoch + 5), dur: '60', display: '1', warn: '30,10', cel: cel({ effect: 'fireworks' }) });
  assert(!p.classes.has('moment'));
  assert.equal(p.elements.dcaption.textContent, 'Countdown');
  p.advance(6);
  assert(p.classes.has('moment') && !p.classes.has('next'));
  assert(p.document.body.style.background.includes('#FFB36B'));
  assert.equal(p.elements.status.textContent, '');
  assert.equal(p.elements.dcaption.hidden, true);
  assert.equal(p.elements.dbar.hidden, true);
  assert.equal(p.elements.label.hidden, false);
  // Opened the next day: still the moment, never the grey sky.
  const late = page({ kind: 'countdown', end: String(epoch - 86400), dur: '60', cel: cel({ floating: false }) });
  assert(late.classes.has('moment'));
  assert.equal(late.intervalCount, 0);
}));
test('a celebration with no message shows its name in its place', () => inZone('Europe/London', () => {
  const p = page({ kind: 'countdown', label: 'Launch', end: String(epoch + 5), dur: '60', cel: cel({ message: '', emoji: [] }) });
  p.advance(6);
  assert.equal(p.elements.celebrate.hidden, false);
  assert.equal(p.elements.cmsg.textContent, 'Launch');
  assert.equal(p.elements.label.hidden, true);
}));
test('a plain countdown and a paused celebration keep their finish', () => inZone('Europe/London', () => {
  const plain = page({ kind: 'countdown', end: String(epoch + 5), dur: '60', display: '1' });
  plain.advance(6);
  assert(!plain.classes.has('moment') && plain.classes.has('overtime'));
  assert.equal(plain.elements.dcaption.textContent, "Time's up");
  const paused = page({ kind: 'countdown', end: String(epoch - 5), dur: '60', paused: '0', cel: cel() });
  assert(!paused.classes.has('moment'));
}));
test('fireworks draw on a canvas and never with Reduce Motion', () => inZone('Europe/London', () => {
  for (const [reduced, drawn] of [[false, 1], [true, 0]]) {
    const p = page({ kind: 'countdown', end: String(epoch + 5), dur: '60', cel: cel({ effect: 'fireworks' }) });
    let frames = 0;
    p.context.requestAnimationFrame = () => { frames++; };
    p.context.window.matchMedia = () => ({ matches: reduced });
    p.document.createElement = tag => ({ tag, style: {}, getContext: () => ({}) });
    p.advance(6);
    assert.equal(p.elements.confetti.children.length, drawn);
    assert.equal(frames, drawn);
  }
}));
test('an unreadable celebration leaves a plain countdown', () => {
  for (const bad of ['{nope', cel({ floating: true, zone: null }), cel({ emoji: ['🎆', '🥂', '✨', '🎉'] }), cel({ zone: 'Mars/Base' })]) {
    const p = page({ kind: 'countdown', end: String(epoch + 5), dur: '60', cel: bad });
    assert.equal(p.elements.status.textContent.includes('invalid'), false);
    p.advance(6);
    assert.equal(p.elements.celebrate.hidden, true);
    assert.equal(p.elements.status.textContent, "Time's up");
  }
});
test('a yearly celebration shows its moment for the hour after each occurrence (1.0.16)', () => inZone('Europe/London', () => {
  // Christmas-like: yearly at 08:00:05 on 15 Jan in London, 5 s from now.
  const rule = annualRule({ month: 1, day: 15, hour: 8, minute: 0, second: 5, timeZoneID: 'Europe/London' });
  const p = page({ kind: 'countdown', annual: rule, end: String(epoch + 5), dur: '60', cel: cel({ message: 'Merry Christmas!' }) });
  assert.equal(p.elements.celebrate.hidden, true);
  p.advance(6);
  assert.equal(p.elements.celebrate.hidden, false);
  assert.equal(p.elements.cmsg.textContent, 'Merry Christmas!');
  assert.equal(p.elements.confetti.children.length, 60);
  assert(p.elements.clock.textContent.startsWith('364d'));
  // Its words lead for the hour, then the countdown to the next one is back.
  assert(p.classes.has('moment') && p.classes.has('next'));
  p.advance(3700);
  assert(!p.classes.has('moment') && !p.classes.has('next'));
  assert.equal(p.elements.celebrate.hidden, true);
  assert.equal(p.elements.label.hidden, false);
  // Opened within the hour, a link whose end is the occurrence that just passed.
  const late = page({ kind: 'countdown', annual: rule, end: String(epoch - 600), dur: '60', cel: cel() });
  assert.equal(late.elements.celebrate.hidden, false);
  // A daily one made after today's occurrence never had today's moment.
  const daily = JSON.stringify({ version: 1, recurrence: { month: 1, day: 15, hour: 7, minute: 30, second: 0, timeZoneID: 'Europe/London', frequency: 'daily' } });
  const fresh = page({ kind: 'countdown', repeat: daily, end: String(epoch + 86400 - 1800), dur: '86000', cel: cel() });
  assert.equal(fresh.elements.celebrate.hidden, true);
}));
test('a repeat that moved on is sized by its new run, like the app (1.0.16)', () => {
  const html = fs.readFileSync(path.join(__dirname, '../t.html'), 'utf8');
  const fresh = name => JSON.parse(new RegExp(`${name}:\\s*\\{ fresh: (\\[\\[.*?\\]\\])`).exec(html)[1]);
  const daily = JSON.stringify({ version: 1, recurrence: { month: 1, day: 1, hour: 7, minute: 0, second: 0, timeZoneID: 'GMT', frequency: 'daily' } });
  // Made with 10 minutes to go, opened a day later: the next occurrence is 23 h away.
  const p = page({ kind: 'countdown', repeat: daily, end: String(epoch - 3600 - 86400), dur: '600' });
  assert(p.document.body.style.background.includes(`rgb(${fresh('dusk')[0].join(',')})`));
});
test('a celebration whose floating is not true or false is unreadable, as in the app', () => {
  const p = page({ kind: 'countdown', end: String(epoch + 5), dur: '60', cel: cel({ floating: 1 }) });
  p.advance(6);
  assert.equal(p.elements.celebrate.hidden, true);
});
test('a floating end in this browser’s spring gap moves to the first minute that exists', () => inZone('America/New_York', () => {
  const p = page({ kind: 'countdown', end: String(Date.parse('2027-03-14T02:30:00Z') / 1000), dur: '86400', cel: cel({ zone: 'GMT' }) });
  assert.equal(evaluate(p, 'endSeconds'), Date.parse('2027-03-14T07:00:00Z') / 1000);
}));
test('a timer never shows a celebration', () => {
  const p = page({ kind: 'timer', end: String(epoch + 5), dur: '60', cel: cel() });
  p.advance(6);
  assert.equal(p.elements.celebrate.hidden, true);
});

test('the App Store link carries the campaign tag only with a provider number', () => {
  const p = page();
  assert.equal(p.context.storeURL('shared-timer-page', '123456789'), 'https://apps.apple.com/app/apple-store/id6804558361?pt=123456789&ct=shared-timer-page&mt=8');
  // The Smart App Banner carries the same provider number under its own campaign name.
  const html = fs.readFileSync(path.join(__dirname, '../t.html'), 'utf8');
  assert(html.includes('affiliate-data=pt=' + p.context.storeURL('x').match(/pt=(\d+)/)[1] + '&amp;ct=shared-timer-banner"'));
  assert.equal(p.context.storeURL('shared-timer-page', ''), 'https://apps.apple.com/app/id6804558361');
  assert.equal(p.context.storeURL('shared-timer-page', 'x&y'), 'https://apps.apple.com/app/id6804558361');
});
