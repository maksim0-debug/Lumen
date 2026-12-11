const { test } = require('node:test');
const assert = require('node:assert/strict');
const ts = require('typescript');
const fs = require('node:fs');
require.extensions['.ts'] = (module, filename) => module._compile(ts.transpileModule(
  fs.readFileSync(filename, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText, filename);

const { formatScheduleNotification } = require('../src/diff.ts');
const { ALL_GROUPS, calendarDate, nextCalendarDate, parseUpdateTime } = require('../src/schedule.ts');
const { fitsTopicPayload } = require('../src/snapshot.ts');

const EMOJI_RE = /[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]/u;

function hashFromHours(offHours, maybeHours = []) {
  const arr = Array(24).fill('0');
  for (const h of maybeHours) arr[h] = '4';
  for (const h of offHours) arr[h] = '1';
  return arr.join('');
}

test('single modified outage formats exact before/after and total hours', () => {
  const oldHash = hashFromHours([8, 9, 14, 15, 16, 17]);
  const newHash = hashFromHours([8, 9, 14, 15]);
  const res = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'today',
    previousHash: oldHash,
    currentHash: newHash,
  });
  assert.equal(res.title, 'Сьогодні: світла +2 год (Група 2.1)');
  assert.equal(res.body, 'Змінено: 14:00–18:00 → 14:00–16:00\nУсього без світла: 4 год (було 6 год)');
  assert.equal(EMOJI_RE.test(res.title + res.body), false);
});

test('all outages cancelled produces clean outage-free message', () => {
  const res = formatScheduleNotification({
    group: 'GPV1.1',
    dayType: 'today',
    previousHash: hashFromHours([10, 11, 18, 19]),
    currentHash: '0'.repeat(24),
  });
  assert.equal(res.title, 'Сьогодні: усі відключення скасовано (Група 1.1)');
  assert.equal(res.body, 'Світло весь день (було 4 год без світла).');
});

test('first outages added on outage-free day lists intervals', () => {
  const res = formatScheduleNotification({
    group: 'GPV3.2',
    dayType: 'tomorrow',
    previousHash: '0'.repeat(24),
    currentHash: hashFromHours([14, 15, 16]),
  });
  assert.equal(res.title, 'Завтра: додано відключення (Група 3.2)');
  assert.equal(res.body, 'Додано: 14:00–17:00\nУсього без світла: 3 год');
});

test('single outage shifted with equal duration uses Перенесено', () => {
  const res = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'today',
    previousHash: hashFromHours([14, 15]),
    currentHash: hashFromHours([16, 17]),
  });
  assert.equal(res.title, 'Сьогодні: змінено час відключень (Група 2.1)');
  assert.equal(res.body, 'Перенесено: 14:00–16:00 → 16:00–18:00\nУсього без світла: 2 год (без змін)');
});

test('single outage split and 2 outages merged format cleanly', () => {
  const split = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'today',
    previousHash: hashFromHours([10, 11, 12, 13, 14, 15, 16, 17]),
    currentHash: hashFromHours([10, 11, 12, 15, 16, 17]),
  });
  assert.match(split.body, /Розділено: 10:00–18:00 → 10:00–13:00, 15:00–18:00/);

  const merged = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'today',
    previousHash: hashFromHours([10, 11, 12, 15, 16, 17]),
    currentHash: hashFromHours([10, 11, 12, 13, 14, 15, 16, 17]),
  });
  assert.match(merged.body, /Об'єднано: 10:00–13:00, 15:00–18:00 → 10:00–18:00/);
});

test('2-3 changes use bullet list while 4+ changes switch to new schedule summary', () => {
  const two = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'today',
    previousHash: hashFromHours([14, 15, 16, 17]),
    currentHash: hashFromHours([14, 15, 21, 22, 23]),
  });
  assert.match(two.body, /• 14:00–18:00 → 14:00–16:00/);
  assert.match(two.body, /• Додано: 21:00–24:00/);

  const mass = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'today',
    previousHash: hashFromHours([2, 6, 10, 14]),
    currentHash: hashFromHours([2, 3, 6, 7, 10, 11, 14, 15]),
  });
  assert.match(mass.body, /^Новий графік \(8 год, було 4 год\):/);
  assert.match(mass.body, /02:00–04:00, 06:00–08:00, 10:00–12:00, 14:00–16:00/);
});

test('tomorrow publication lists planned intervals or outage-free copy', () => {
  const pub = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'tomorrow',
    currentHash: hashFromHours([6, 7, 8, 15, 16, 17]),
    published: true,
  });
  assert.equal(pub.title, 'Опубліковано графік на завтра (Група 2.1)');
  assert.equal(pub.body, 'Без світла (6 год): 06:00–09:00, 15:00–18:00');

  const clear = formatScheduleNotification({
    group: 'GPV2.1',
    dayType: 'tomorrow',
    currentHash: '0'.repeat(24),
    published: true,
  });
  assert.equal(clear.title, 'Графік на завтра: без відключень (Група 2.1)');
  assert.equal(clear.body, 'Відключень не заплановано.');
});

test('worst-case multi-interval diff + full 12-group snapshot stays within 2048-byte FCM data budget', () => {
  const prev = '101010101010101010101010';
  const curr = '010101010101010101010101';
  const formatted = formatScheduleNotification({
    group: 'GPV6.2',
    dayType: 'tomorrow',
    previousHash: prev,
    currentHash: curr,
  });
  const today = calendarDate();
  const snapshot = {
    v: 1,
    journalId: '00000000-0000-4000-8000-000000000000',
    sequence: 12345,
    todayDate: today,
    tomorrowDate: nextCalendarDate(today),
    sourceVersion: parseUpdateTime('10.10.2026 10:00'),
    sourceUpdatedAt: '10.10.2026 10:00',
    alerts: 0xffffff,
    groups: Object.fromEntries(ALL_GROUPS.map(g => [g, [prev, curr]])),
  };
  const data = {
    group: 'GPV6.2',
    type: 'tomorrow_schedule_updated',
    click_action: 'FLUTTER_NOTIFICATION_CLICK',
    timestamp: String(Date.now()),
    eventId: `GPV6.2:${snapshot.tomorrowDate}:${snapshot.sourceVersion}:${curr}`,
    scheduleHash: curr,
    outageMinutes: '720',
    dayType: 'tomorrow',
    targetDate: snapshot.tomorrowDate,
    sourceVersion: String(snapshot.sourceVersion),
    schemaVersion: '2',
    title: formatted.title,
    body: formatted.body,
    snapshot: JSON.stringify(snapshot),
  };
  assert.equal(fitsTopicPayload(data), true,
    `Expected data with embedded snapshot to fit 2048 bytes, got ${Buffer.byteLength(JSON.stringify(data), 'utf8')}`);
  assert.equal(EMOJI_RE.test(formatted.title + formatted.body), false);
});
