const { test, beforeEach, after } = require('node:test');
const assert = require('node:assert/strict');
const ts = require('typescript');
const fs = require('node:fs');
const { webcrypto } = require('node:crypto');
global.crypto ??= webcrypto;
require.extensions['.ts'] = (module, filename) => module._compile(ts.transpileModule(
  fs.readFileSync(filename, 'utf8'),
  { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } },
).outputText, filename);

const { compareGroupIds, isValidGroupId, parseRegionParam } = require('../src/region.ts');
const { parseSnapshotForRegion, parseSnapshot, parseUpdateTime } = require('../src/schedule.ts');
const { extractEmergencyStatus, readEmergencyObservation } = require('../src/emergency.ts');
const { compactSnapshotV2, validateCompactSnapshotV2, fitsTopicPayload } = require('../src/snapshot.ts');
const { parseYasnoPlannedOutages, yasnoSlotsToHashAndMinutes } = require('../src/yasno.ts');
const fcm = require('../src/fcm.ts');
const { ScheduleMonitor } = require('../src/monitor.ts');
const worker = require('../src/index.ts').default;

const realNow = Date.now;
const realFetch = global.fetch;
let now, sent, snapshotSent, outcome, snapshotOutcome;

beforeEach(() => {
  now = Date.parse('2026-12-20T10:00:00Z');
  Date.now = () => now;
  sent = [];
  snapshotSent = [];
  outcome = { success: true, messageId: 'ok' };
  snapshotOutcome = { success: true, messageId: 'snap-ok' };
  fcm.sendFcmTopicNotification = async (_, options) => {
    if (options.changeType === 'schedule_snapshot') {
      snapshotSent.push(structuredClone(options));
      return snapshotOutcome;
    }
    sent.push(structuredClone(options));
    return outcome;
  };
});

after(() => {
  Date.now = realNow;
  global.fetch = realFetch;
});

function makeYasnoPayload({
  count = 60,
  updatedOn = '2026-12-20T09:45:01+00:00',
  todayStatus = 'ScheduleApplies',
  tomorrowStatus = 'WaitingForSchedule',
  tomorrowSlots = [],
  definiteSlot = { start: 510, end: 810, type: 'Definite' },
} = {}) {
  const payload = {};
  for (let i = 1; i <= count; i++) {
    const todaySlots = definiteSlot
      ? [
          ...(definiteSlot.start > 0 ? [{ start: 0, end: definiteSlot.start, type: 'NotPlanned' }] : []),
          definiteSlot,
          ...(definiteSlot.end < 1440 ? [{ start: definiteSlot.end, end: 1440, type: 'NotPlanned' }] : []),
        ]
      : [{ start: 0, end: 1440, type: 'NotPlanned' }];
    payload[`${i}.1`] = {
      today: {
        slots: todayStatus === 'ScheduleApplies' ? todaySlots : [],
        date: '2026-12-20T00:00:00+02:00',
        status: todayStatus,
      },
      tomorrow: {
        slots: tomorrowSlots,
        date: '2026-12-21T00:00:00+02:00',
        status: tomorrowStatus,
      },
      updatedOn,
    };
  }
  return payload;
}

function makeKemHtml({ count = 60, update = '20.12.2026 11:00', status = 'yes', stalePreset = true } = {}) {
  const hours = Object.fromEntries(Array.from({ length: 24 }, (_, i) => [String(i + 1), status]));
  const today = Date.parse('2026-12-19T22:00:00Z') / 1000;
  const day = Object.fromEntries(Array.from({ length: count }, (_, i) => [`GPV${i + 1}.1`, { ...hours }]));
  const fact = { today, update, data: { [today]: day } };
  const preset = stalePreset
    ? { data: { GPV1: {}, 'GPV1.2': {}, 'GPV6.2': {} }, sch_names: Object.fromEntries(Array.from({ length: 120 }, (_, i) => [`GPV${i + 1}.1`, `Черга ${i + 1}`])) }
    : {};
  return `<script>DisconSchedule.preset = ${JSON.stringify(preset)}; DisconSchedule.fact = ${JSON.stringify(fact)};</script>`;
}

function setupDo(region) {
  let record, alarm, kvReads = 0;
  const publications = new Map();
  const storage = {
    get: async key => key === 'monitor-v1' ? record && structuredClone(record) : publications.get(key),
    put: async (key, value) => {
      if (key === 'monitor-v1') record = structuredClone(value);
      else publications.set(key, structuredClone(value));
    },
    delete: async key => publications.delete(key),
    list: async ({ prefix, start, limit }) => new Map([...publications.entries()]
      .filter(([key]) => key.startsWith(prefix) && key >= start)
      .sort(([a], [b]) => a.localeCompare(b))
      .slice(0, limit)),
    setAlarm: async value => { alarm = value; },
    deleteAlarm: async () => { alarm = undefined; },
    transaction: async task => task(storage),
  };
  const env = {
    SCHEDULE_KV: {
      get: async () => { kvReads++; return null; },
      put: async () => { throw new Error('KV writes forbidden'); },
    },
    FIREBASE_SERVICE_ACCOUNT: JSON.stringify({ project_id: 'test', client_email: 'test@example.com', private_key: 'test' }),
  };
  const monitor = new ScheduleMonitor({ storage }, env);
  return {
    monitor,
    storage,
    env,
    record: () => record,
    alarm: () => alarm,
    kvReads: () => kvReads,
    publications,
    send: async body => (await monitor.fetch(new Request('https://monitor.internal/process', {
      method: 'POST',
      body: JSON.stringify({ region, dryRun: false, ...body }),
    }))).json(),
  };
}

test('region parsing, group ID validation, and numeric sorting', () => {
  assert.equal(parseRegionParam(undefined), 'krem');
  assert.equal(parseRegionParam(''), 'krem');
  assert.equal(parseRegionParam('KEM'), 'kem');
  assert.equal(parseRegionParam('krem'), 'krem');
  assert.equal(parseRegionParam('odessa'), null);

  for (const valid of ['GPV1.1', 'GPV6.2', 'GPV10.1', 'GPV60.1', 'GPV100.12']) {
    assert.equal(isValidGroupId(valid), true, valid);
  }
  for (const invalid of ['GPV0.1', 'GPV1.0', 'GPV1000.1', '1.1', 'kem:GPV1.1', 'GPV1.1_v2']) {
    assert.equal(isValidGroupId(invalid), false, invalid);
  }
  assert.deepEqual(
    ['GPV10.1', 'GPV2.1', 'GPV60.1', 'GPV1.1', 'GPV9.1'].sort(compareGroupIds),
    ['GPV1.1', 'GPV2.1', 'GPV9.1', 'GPV10.1', 'GPV60.1'],
  );
});

test('yasno minute-slot conversion maps exact half-hours and outage minutes', () => {
  // 08:30–13:30 Definite -> hour 9 is second (3), hours 10..13 are no (1), hour 14 is first (2)
  const { hash, outageMinutes } = yasnoSlotsToHashAndMinutes('GPV1.1', [
    { start: 0, end: 510, type: 'NotPlanned' },
    { start: 510, end: 810, type: 'Definite' },
    { start: 810, end: 1440, type: 'NotPlanned' },
  ]);
  assert.equal(hash.length, 24);
  assert.equal(hash[8], '3');
  assert.equal(hash.slice(9, 13), '1111');
  assert.equal(hash[13], '2');
  assert.equal(outageMinutes, 300);

  // Unknown type and uncovered gap fail closed.
  assert.throws(() => yasnoSlotsToHashAndMinutes('GPV1.1', [{ start: 0, end: 1440, type: 'Mystery' }]), /Unknown Yasno slot type/);
  assert.throws(() => yasnoSlotsToHashAndMinutes('GPV1.1', [{ start: 0, end: 600, type: 'NotPlanned' }]), /incomplete Yasno day coverage/);
});

test('yasno planned-outages parses 60 groups, preserves exact seconds, and handles statuses', () => {
  const result = parseYasnoPlannedOutages(makeYasnoPayload(), now, now);
  assert.ok(result.snapshot);
  assert.equal(result.snapshot.region, 'kem');
  assert.equal(result.snapshot.days.length, 1);
  assert.equal(result.snapshot.days[0].groups.length, 60);
  assert.equal(result.snapshot.days[0].groups[0].group, 'GPV1.1');
  assert.equal(result.snapshot.days[0].groups[59].group, 'GPV60.1');
  assert.equal(parseUpdateTime(result.snapshot.updateStr), result.snapshot.updateAt);

  // Applied tomorrow is included.
  const withTomorrow = parseYasnoPlannedOutages(makeYasnoPayload({
    tomorrowStatus: 'ScheduleApplies',
    tomorrowSlots: [{ start: 0, end: 1440, type: 'Definite' }],
  }), now, now);
  assert.equal(withTomorrow.snapshot.days.length, 2);
  assert.equal(withTomorrow.snapshot.days[1].groups[0].hash, '1'.repeat(24));

  // WaitingForSchedule today does NOT invent all-yes schedule.
  assert.throws(() => parseYasnoPlannedOutages(makeYasnoPayload({ todayStatus: 'WaitingForSchedule' }), now, now), /not active/);

  // Partial tomorrow fails closed.
  const mixed = makeYasnoPayload();
  mixed['1.1'].tomorrow = { status: 'ScheduleApplies', date: '2026-12-21T00:00:00+02:00', slots: [{ start: 0, end: 1440, type: 'NotPlanned' }] };
  assert.throws(() => parseYasnoPlannedOutages(mixed, now, now), /Incomplete or unsupported/);

  // All-group EmergencyShutdowns emits confirmed Kyiv emergency observation without fake schedule.
  const emergency = parseYasnoPlannedOutages(makeYasnoPayload({ todayStatus: 'EmergencyShutdowns' }), now, now);
  assert.equal(emergency.snapshot, undefined);
  assert.equal(emergency.emergency.active, true);
  assert.equal(emergency.emergency.confirmed, true);
});

test('KEM HTML parser discovers active queues from fact.data only and ignores stale preset keys', () => {
  const parsed = parseSnapshotForRegion(makeKemHtml({ count: 60, stalePreset: true }), 'kem', now);
  assert.equal(parsed.region, 'kem');
  assert.equal(parsed.days[0].groups.length, 60);
  assert.equal(parsed.days[0].groups.some(g => g.group === 'GPV1.2'), false);
  assert.equal(parsed.days[0].groups.some(g => g.group === 'GPV60.1'), true);

  // Midnight rollover fact.data: [] fails closed.
  const today = Date.parse('2026-12-19T22:00:00Z') / 1000;
  assert.throws(
    () => parseSnapshotForRegion(`<script>DisconSchedule.fact=${JSON.stringify({ today, update: '20.12.2026 00:01', data: [] })};</script>`, 'kem', now),
    /Missing schedule data/,
  );

  // KREM strict 12-group contract remains untouched.
  assert.throws(() => parseSnapshot(makeKemHtml({ count: 60 }), now), /expected exactly|Incomplete|missing/);
});

test('emergency parser handles SSR aria-hidden modals and detects Kyiv city-wide phrasing', () => {
  // Real DTEK Micromodal SSR HTML marks active emergency modals aria-hidden="true" before JS opens them.
  const maintenanceModal = '<html><body><div id="modal-attention" class="m-attention" aria-hidden="true">Ми проводимо технічні роботи, деякі сервіси тимчасово недоступні.</div><script>DisconSchedule.fact = null;</script></body></html>';
  assert.equal(extractEmergencyStatus(maintenanceModal), false);

  const ssrEmergencyModal = '<html><body><div id="modal-attention" class="m-attention micromodal-slide" aria-hidden="true">Введені екстрені відключення по всьому Києву.</div></body></html>';
  const obs = readEmergencyObservation(ssrEmergencyModal, now);
  assert.equal(obs.active, true);
  assert.equal(obs.isPossible, false);

  const cityWide = '<div id="modal-attention">Введені екстрені відключення по всьому місту.</div>';
  assert.equal(readEmergencyObservation(cityWide, now).isPossible, false);

  const allKyivDistricts = '<div id="modal-attention">Введені екстрені відключення в усіх районах Києва.</div>';
  assert.equal(readEmergencyObservation(allKyivDistricts, now).isPossible, false);

  const districtOnly = '<div id="modal-attention">Введені екстрені відключення у Деснянському районі.</div>';
  assert.equal(readEmergencyObservation(districtOnly, now).isPossible, true);
});

test('CompactSnapshotV2 supports 60 groups and 60 simultaneous alerts without 24-bit ceiling', () => {
  const parsed = parseYasnoPlannedOutages(makeYasnoPayload({ count: 60 }), now, now).snapshot;
  const all60 = parsed.days[0].groups.map(g => g.group);
  const v2 = compactSnapshotV2(parsed, 'kem', 'kem-journal', 1, all60);
  assert.equal(v2.v, 2);
  assert.equal(v2.region, 'kem');
  assert.equal(v2.alerts.length, 60);
  validateCompactSnapshotV2(v2);

  const invalidAlert = { ...v2, alerts: ['GPV99.1'] };
  assert.throws(() => validateCompactSnapshotV2(invalidAlert), /Invalid alert reference/);
});

test('KEM FCM sends pointer-only snapshot push, isolates topics/collapse keys, and refuses legacy topics', async () => {
  delete require.cache[require.resolve('../src/fcm.ts')];
  const realFcm = require('../src/fcm.ts');
  const key = await crypto.subtle.generateKey(
    { name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' },
    true, ['sign', 'verify'],
  );
  const account = {
    project_id: 'test',
    client_email: 'test@example.com',
    private_key: '-----BEGIN PRIVATE KEY-----\n' +
      Buffer.from(await crypto.subtle.exportKey('pkcs8', key.privateKey)).toString('base64') +
      '\n-----END PRIVATE KEY-----',
  };
  const payloads = [];
  global.fetch = async (url, init) => {
    if (String(url).includes('oauth2')) return Response.json({ access_token: 'tok', expires_in: 3600 });
    payloads.push(JSON.parse(init.body));
    return Response.json({ name: 'projects/test/messages/1' });
  };

  // Topic helper prefixes KEM only.
  assert.equal(realFcm.groupToTopic('GPV1.1', 'today', true, 'krem'), 'group_gpv1_1_v2');
  assert.equal(realFcm.groupToTopic('GPV18.1', 'tomorrow', true, 'kem'), 'kem_group_gpv18_1_v2_tomorrow');

  // Pointer-only KEM snapshot push.
  const snapRes = await realFcm.sendFcmTopicNotification(account, {
    topic: 'kem_lumen_schedules_v1',
    region: 'kem',
    group: 'ALL',
    changeType: 'schedule_snapshot',
    title: '',
    body: '',
    snapshotRef: { journalId: 'kem-j1', sequence: 42 },
  });
  assert.equal(snapRes.success, true);
  assert.equal(payloads[0].message.android.collapse_key, 'schedule_snapshot_kem');
  assert.equal(payloads[0].message.data.region, 'kem');
  assert.equal(payloads[0].message.data.snapshot, undefined);
  assert.equal(payloads[0].message.data.snapshotSequence, '42');
  assert.equal(payloads[0].message.data.snapshotJournal, 'kem-j1');
  assert.equal(fitsTopicPayload(payloads[0].message.data), true);

  // Safety rail refuses legacy KREM topics for KEM.
  const refused = await realFcm.sendFcmTopicNotification(account, {
    topic: 'lumen_schedules_v1',
    region: 'kem',
    group: 'ALL',
    changeType: 'schedule_snapshot',
    title: '',
    body: '',
    snapshotRef: { journalId: 'kem-j1', sequence: 42 },
  });
  assert.equal(refused.success, false);
  assert.equal(refused.retryable, false);

  // Diagnostic KEM group push uses v2 topic only (no legacy topic).
  const diag = await realFcm.sendFcmTopicNotification(account, {
    topic: 'kem_group_gpv60_1_v2',
    region: 'kem',
    group: 'GPV60.1',
    dayType: 'today',
    changeType: 'test',
    testAudience: 'group',
    title: 'Test',
    body: 'Body',
    eventId: 'kem:test:1',
  });
  assert.equal(diag.success, true);
  assert.equal(payloads[1].message.condition, "'kem_group_gpv60_1_v2' in topics && 'lumen_diagnostics_v1' in topics");
  assert.equal(payloads[1].message.data.region, 'kem');

  // Single-mode KEM schedule send emits 1 request only.
  const beforeCount = payloads.length;
  const hash = '0'.repeat(24);
  const single = await realFcm.sendFcmTopicNotification(account, {
    topic: 'kem_group_gpv60_1_v2',
    region: 'kem',
    group: 'GPV60.1',
    dayType: 'today',
    changeType: 'schedule_updated',
    scheduleHash: hash,
    targetDate: '2026-12-20',
    sourceVersion: 1797759901000,
    eventId: `kem:GPV60.1:2026-12-20:1797759901000:${hash}`,
    title: 't',
    body: 'b',
  });
  assert.equal(single.success, true);
  assert.deepEqual(single.deliveredModes, ['client']);
  assert.equal(payloads.length - beforeCount, 1);
  assert.equal(payloads.at(-1).message.topic, 'kem_group_gpv60_1_v2');
});

test('KEM DO skips legacy KV, emits 1 pointer push for 60 groups, and enforces timestamp precedence across sources', async () => {
  const s = setupDo('kem');
  const firstYasno = parseYasnoPlannedOutages(makeYasnoPayload({ updatedOn: '2026-12-20T09:00:00+00:00' }), now, now).snapshot;
  const baseline = await s.send({ snapshot: firstYasno, source: 'yasno_api' });
  assert.equal(baseline.status, 'success');
  assert.equal(baseline.region, 'kem');
  assert.equal(baseline.checkedGroups, 60);
  assert.equal(s.kvReads(), 0);
  assert.equal(snapshotSent.length, 1);
  assert.equal(snapshotSent[0].topic, 'kem_lumen_schedules_v1');
  assert.equal(snapshotSent[0].snapshot, undefined);
  assert.deepEqual(snapshotSent[0].snapshotRef, { journalId: s.record().publication.journalId, sequence: 1 });
  assert.equal(sent.length, 0);

  // Change all 60 groups -> still only 1 pointer-only snapshot push, zero per-group pending messages!
  const secondYasno = parseYasnoPlannedOutages(makeYasnoPayload({
    updatedOn: '2026-12-20T09:30:00+00:00',
    definiteSlot: { start: 600, end: 900, type: 'Definite' },
  }), now, now).snapshot;
  const update = await s.send({ snapshot: secondYasno, source: 'yasno_api' });
  assert.equal(update.status, 'success');
  assert.equal(update.changesDetected.length, 60);
  assert.equal(update.notificationsPlanned.length, 0);
  assert.equal(snapshotSent.length, 2);
  assert.equal(sent.length, 0);
  assert.equal(s.record().publication.v, 2);
  assert.equal(s.record().publication.alerts.length, 60);
  assert.ok(Object.values(s.record().groups).every(g => g.pending === undefined));

  // Older DTEK desktop_bridge HTML cannot revert newer Yasno schedule.
  const staleHtml = await s.send({ html: makeKemHtml({ update: '20.12.2026 11:15' }), source: 'desktop_bridge' });
  assert.equal(staleHtml.status, 'stale_snapshot');

  // Newer DTEK desktop_bridge HTML IS accepted.
  const newerHtml = await s.send({ html: makeKemHtml({ update: '20.12.2026 11:45', status: 'no' }), source: 'desktop_bridge' });
  assert.equal(newerHtml.status, 'success');
  assert.equal(s.record().publication.sequence, 3);

  // Read-only snapshot API returns v2 snapshot with region='kem'.
  const snapResp = await (await s.monitor.fetch(new Request('https://monitor.internal/api/v1/snapshot?region=kem'))).json();
  assert.equal(snapResp.region, 'kem');
  assert.equal(snapResp.snapshot.v, 2);
  assert.equal(snapResp.snapshot.sequence, 3);
});

test('Worker routes ?region=krem|kem to separate DOs, rejects invalid region, and runs dual cron independently', async () => {
  const routed = [];
  const env = {
    ADMIN_KEY: 'test-key',
    FIREBASE_SERVICE_ACCOUNT: JSON.stringify({ project_id: 'test', client_email: 'test@example.com', private_key: 'test' }),
    SCHEDULE_MONITOR: {
      idFromName: name => name,
      get: name => ({
        fetch: async url => {
          routed.push({ doName: name, url: String(url) });
          return Response.json({ status: 'success', errors: [], checkedGroups: 12 });
        },
      }),
    },
  };

  assert.equal((await worker.fetch(new Request('https://w.test/api/v1/snapshot?region=invalid'), env, {})).status, 400);
  assert.equal((await worker.fetch(new Request('https://w.test/api/v1/snapshot'), env, {})).status, 200);
  assert.equal(routed.at(-1).doName, 'dtek-krem');
  assert.equal((await worker.fetch(new Request('https://w.test/api/v1/snapshot?region=kem'), env, {})).status, 200);
  assert.equal(routed.at(-1).doName, 'dtek-kem');

  // Group test push for KEM GPV60.1 targets kem_group_gpv60_1_v2_tomorrow.
  const testResp = await worker.fetch(
    new Request('https://w.test/test-push?region=kem&group=GPV60.1&dayType=tomorrow', {
      method: 'POST', headers: { 'X-Admin-Key': 'test-key' },
    }), env, {},
  );
  assert.equal(testResp.status, 200);
  assert.equal(sent.at(-1).topic, 'kem_group_gpv60_1_v2_tomorrow');
  assert.equal(sent.at(-1).region, 'kem');

  // Dual cron isolation: KREM fails network, KEM still fetches Yasno and commits to dtek-kem.
  routed.length = 0;
  global.fetch = async url => {
    if (String(url).includes('dtek-krem')) throw new Error('KREM WAF timeout');
    return Response.json(makeYasnoPayload());
  };
  await worker.scheduled({}, env, {});
  assert.deepEqual(routed.map(r => r.doName), ['dtek-kem']);
});
