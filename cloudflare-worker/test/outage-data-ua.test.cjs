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

const { parseOutageDataUaPayload, fetchOutageDataUa } = require('../src/outage_data_ua.ts');
const { acceptEmergency, parseEmergencyAttentionText } = require('../src/emergency.ts');
const { ALL_GROUPS } = require('../src/schedule.ts');
const { ScheduleMonitor } = require('../src/monitor.ts');
const fcm = require('../src/fcm.ts');
const worker = require('../src/index.ts').default;

const realNow = Date.now;
const realFetch = global.fetch;
const realSendFcm = fcm.sendFcmTopicNotification;
let now, sent, snapshotSent;

beforeEach(() => {
  now = Date.parse('2026-12-20T10:00:00Z');
  Date.now = () => now;
  sent = [];
  snapshotSent = [];
  fcm.sendFcmTopicNotification = async (_, options) => {
    if (options.changeType === 'schedule_snapshot') {
      snapshotSent.push(structuredClone(options));
      return { success: true, messageId: 'snap-ok' };
    }
    sent.push(structuredClone(options));
    return { success: true, messageId: 'ok' };
  };
});

after(() => {
  Date.now = realNow;
  global.fetch = realFetch;
  fcm.sendFcmTopicNotification = realSendFcm;
});

function makeHours(status = 'yes') {
  return Object.fromEntries(Array.from({ length: 24 }, (_, i) => [String(i + 1), status]));
}

function makeOutageDataPayload({
  region = 'krem',
  today = Date.parse('2026-12-19T22:00:00Z') / 1000,
  update = '20.12.2026 11:00',
  status = 'yes',
  tomorrowStatus = null,
  ok = true,
  attention = { text: 'Ми проводимо технічні роботи, деякі сервіси тимчасово недоступні.' },
  groupCount = 60,
  lastUpdated = new Date(now - 60_000).toISOString(),
} = {}) {
  const groups = region === 'krem'
    ? ALL_GROUPS
    : Array.from({ length: groupCount }, (_, i) => `GPV${i + 1}.1`);
  const data = {
    [String(today)]: Object.fromEntries(groups.map(g => [g, makeHours(status)])),
  };
  if (tomorrowStatus) {
    data[String(today + 86400)] = Object.fromEntries(groups.map(g => [g, makeHours(tomorrowStatus)]));
  }
  return {
    regionId: region === 'krem' ? 'kyiv-region' : 'kyiv',
    lastUpdated,
    lastUpdateStatus: { status: ok ? 'parsed' : 'error', ok, code: ok ? 200 : 503, message: null },
    attention,
    fact: { today, update, data },
  };
}

function setupDo(region) {
  let record;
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
    setAlarm: async () => {},
    deleteAlarm: async () => {},
    transaction: async task => task(storage),
  };
  const env = {
    SCHEDULE_KV: { get: async () => null, put: async () => { throw new Error('KV forbidden'); } },
    FIREBASE_SERVICE_ACCOUNT: JSON.stringify({ project_id: 'test', client_email: 'test@example.com', private_key: 'test' }),
  };
  const monitor = new ScheduleMonitor({ storage }, env);
  return {
    monitor,
    record: () => record,
    send: async body => (await monitor.fetch(new Request('https://monitor.internal/process', {
      method: 'POST',
      body: JSON.stringify({ region, dryRun: false, ...body }),
    }))).json(),
  };
}

test('parses valid KREM kyiv-region.json with today, tomorrow, and unconfirmed tech-works attention', () => {
  const payload = makeOutageDataPayload({ region: 'krem', status: 'no', tomorrowStatus: 'first' });
  const result = parseOutageDataUaPayload(payload, 'krem', now, now);

  assert.equal(result.snapshot.updateStr, '20.12.2026 11:00');
  assert.equal(result.snapshot.days.length, 2);
  assert.equal(result.snapshot.days[0].groups.length, 12);
  assert.equal(result.snapshot.days[0].groups[0].hash, '1'.repeat(24));
  assert.equal(result.snapshot.days[0].groups[0].outageMinutes, 1440);
  assert.equal(result.snapshot.days[1].groups[0].hash, '2'.repeat(24));
  assert.equal(result.snapshot.days[1].groups[0].outageMinutes, 720);
  assert.equal(result.emergency.active, false);
  // Mirror inactive notice (maintenance banner) must NEVER be confirmed=true.
  assert.equal(result.emergency.confirmed, false);
  assert.equal(result.emergency.observedAt, now - 60_000);
  assert.equal(result.emergency.sourceTrust, 'mirror');
});

test('clamps emergency.observedAt to payload.lastUpdated and omits stale emergency while keeping valid current-day schedule', () => {
  // uapowerguardkit only commits on diff, so lastUpdated is legitimately 2.5h old
  // during quiet hours while fact.today is still today.
  const quietLastUpdated = new Date(now - 150 * 60_000).toISOString();
  const payload = makeOutageDataPayload({
    region: 'krem',
    status: 'no',
    lastUpdated: quietLastUpdated,
    attention: { text: 'За наказом НЕК Укренерго введені екстрені відключення електроенергії.' },
  });
  const result = parseOutageDataUaPayload(payload, 'krem', now, now);

  assert.equal(result.snapshot.days[0].groups.length, 12);
  // Stale attention (> 15 min old) must NOT be re-stamped as observedAt = now.
  assert.equal(result.emergency, undefined);
});

test('parses valid KEM kyiv.json with 60 dynamic groups and global emergency attention', () => {
  const payload = makeOutageDataPayload({
    region: 'kem',
    status: 'second',
    attention: { text: 'За наказом НЕК Укренерго введені екстрені відключення електроенергії.\nГрафіки відключень при цьому не діють.' },
  });
  const result = parseOutageDataUaPayload(payload, 'kem', now, now);

  assert.equal(result.snapshot.region, 'kem');
  assert.equal(result.snapshot.days[0].groups.length, 60);
  assert.equal(result.snapshot.days[0].groups[0].group, 'GPV1.1');
  assert.equal(result.snapshot.days[0].groups[59].group, 'GPV60.1');
  assert.equal(result.emergency.active, true);
  assert.equal(result.emergency.isPossible, false);
  assert.equal(result.emergency.scope, 'global');
  assert.equal(result.emergency.sourceTrust, 'mirror');
});

test('extracts Kyiv Oblast raions from outage-data-ua attention.text', () => {
  const obs = parseEmergencyAttentionText(
    'У Бучанському та Броварському районах застосовано аварійні відключення.',
    now,
    'krem',
    'mirror',
  );
  assert.equal(obs.active, true);
  assert.equal(obs.isPossible, true);
  assert.equal(obs.scope, 'raions');
  assert.deepEqual(obs.affectedRaions, ['brovary', 'bucha']);
  assert.equal(obs.sourceTrust, 'mirror');

  const emptyObs = parseEmergencyAttentionText(null, now, 'krem', 'mirror');
  assert.equal(emptyObs.active, false);
  assert.equal(emptyObs.confirmed, false);
  assert.equal(emptyObs.sourceTrust, 'mirror');
});

test('acceptEmergency: direct(false) -> mirror(true) alerts immediately without 20-min block', () => {
  const directInactive = acceptEmergency(undefined, {
    active: false,
    observedAt: now,
    confirmed: true,
    noticeText: 'Технічні роботи',
  });
  assert.equal(directInactive.active, false);

  // 5 minutes later DTEK introduces emergency; mirror reports it -> MUST activate immediately!
  now += 5 * 60_000;
  const mirrorActivated = acceptEmergency(directInactive, {
    active: true,
    observedAt: now,
    confirmed: true,
    isPossible: false,
    scope: 'global',
    noticeText: 'Введені екстрені відключення електроенергії.',
    sourceTrust: 'mirror',
  });
  assert.equal(mirrorActivated.active, true);
  assert.equal(mirrorActivated.scope, 'global');
  assert.equal(mirrorActivated.changedAt, now);
});

test('acceptEmergency: direct(true) -> mirror(true) preserves directSeenAt and blocks premature mirror(false) cancellation', () => {
  const directActive = acceptEmergency(undefined, {
    active: true,
    observedAt: now,
    confirmed: true,
    isPossible: false,
    noticeText: 'Екстрені відключення з головної сторінки ДТЕК',
    scope: 'global',
  });
  assert.equal(directActive.active, true);
  assert.equal(directActive.directSeenAt, now);

  // 5 minutes later mirror agrees with same active state -> MUST preserve directSeenAt and direct trust!
  now += 5 * 60_000;
  const afterMirrorSame = acceptEmergency(directActive, {
    active: true,
    observedAt: now,
    confirmed: true,
    isPossible: false,
    scope: 'global',
    noticeText: 'Екстрені відключення',
    sourceTrust: 'mirror',
  });
  assert.equal(afterMirrorSame.active, true);
  assert.equal(afterMirrorSame.directSeenAt, directActive.directSeenAt);
  assert.notEqual(afterMirrorSame.sourceTrust, 'mirror');

  // 5 minutes later (still within 20 min of directSeenAt), mirror reports inactive or weaker scope -> BLOCKED!
  now += 5 * 60_000;
  const afterMirrorCancel = acceptEmergency(afterMirrorSame, {
    active: false,
    observedAt: now,
    confirmed: false,
    noticeText: 'Технічні роботи',
    sourceTrust: 'mirror',
  });
  assert.equal(afterMirrorCancel, afterMirrorSame);
  assert.equal(afterMirrorCancel.active, true);

  const afterMirrorWeaken = acceptEmergency(afterMirrorSame, {
    active: true,
    observedAt: now,
    confirmed: true,
    isPossible: true,
    scope: 'raions',
    affectedRaions: ['bucha'],
    sourceTrust: 'mirror',
  });
  assert.equal(afterMirrorWeaken, afterMirrorSame);
  assert.equal(afterMirrorWeaken.scope, 'global');

  // 21 minutes after directSeenAt (PC is off), mirror unconfirmed inactive starts cancellation window,
  // and second observation 40s later completes cancellation cleanly.
  now = directActive.directSeenAt + 21 * 60_000;
  const pendingCancel = acceptEmergency(afterMirrorSame, {
    active: false,
    observedAt: now,
    confirmed: false,
    sourceTrust: 'mirror',
  });
  assert.equal(pendingCancel.active, true);
  assert.equal(pendingCancel.cancellationSince, now);

  now += 40_000;
  const cancelled = acceptEmergency(pendingCancel, {
    active: false,
    observedAt: now,
    confirmed: false,
    sourceTrust: 'mirror',
  });
  assert.equal(cancelled.active, false);
});

test('rejects invalid regionId, ok: false, missing/future/ancient lastUpdated, stale today, and malformed payloads', () => {
  assert.throws(
    () => parseOutageDataUaPayload(makeOutageDataPayload({ region: 'kem' }), 'krem', now, now),
    /region mismatch/,
  );
  assert.throws(
    () => parseOutageDataUaPayload(makeOutageDataPayload({ ok: false }), 'krem', now, now),
    /not ok/,
  );
  assert.throws(
    () => parseOutageDataUaPayload(makeOutageDataPayload({ lastUpdated: '' }), 'krem', now, now),
    /Missing outage-data-ua lastUpdated/,
  );
  assert.throws(
    () => parseOutageDataUaPayload(makeOutageDataPayload({ lastUpdated: new Date(now + 20 * 60_000).toISOString() }), 'krem', now, now),
    /future/,
  );
  assert.throws(
    () => parseOutageDataUaPayload(makeOutageDataPayload({ lastUpdated: new Date(now - 48 * 3600_000).toISOString() }), 'krem', now, now),
    /too old/,
  );
  const yesterday = Date.parse('2026-12-18T22:00:00Z') / 1000;
  assert.throws(
    () => parseOutageDataUaPayload(makeOutageDataPayload({ today: yesterday }), 'krem', now, now),
    /current Kyiv day/,
  );
  assert.throws(() => parseOutageDataUaPayload(null, 'krem', now, now), /JSON object/);
});

test('fetchOutageDataUa falls back to mirror on ok:false, cancels non-200 bodies, and short-circuits same-host transport errors', async () => {
  const requested = [];
  let cancelledBody = false;
  const fakeFetch = async url => {
    requested.push(String(url));
    if (String(url).includes('uapowerguardkit')) {
      return {
        ok: false,
        status: 503,
        body: { cancel: async () => { cancelledBody = true; } },
      };
    }
    return Response.json(makeOutageDataPayload({ region: 'krem', ok: true, status: 'first' }));
  };
  const result = await fetchOutageDataUa('krem', fakeFetch);
  assert.equal(requested.length, 2);
  assert.equal(cancelledBody, true);
  assert.ok(requested[0].includes('uapowerguardkit/outage-data-ua'));
  assert.ok(requested[1].includes('osinniy/outage-data-ua-clean'));
  assert.equal(result.snapshot.days[0].groups[0].hash, '2'.repeat(24));
  assert.ok(result.warnings.some(w => w.includes('used mirror')));

  // Same-host transport error (TypeError / AbortError) MUST short-circuit without waiting a second timeout.
  const transportUrls = [];
  await assert.rejects(
    () => fetchOutageDataUa('krem', async url => {
      transportUrls.push(String(url));
      throw new TypeError('DNS failed');
    }),
    /skipped \(same host transport error\)/,
  );
  assert.equal(transportUrls.length, 1);
});

test('newer desktop snapshot is never rolled back by older outage-data-ua snapshot', async () => {
  const doCtx = setupDo('krem');
  const newer = parseOutageDataUaPayload(
    makeOutageDataPayload({ region: 'krem', update: '20.12.2026 11:30', status: 'no' }),
    'krem', now, now,
  );
  const r1 = await doCtx.send({ snapshot: newer.snapshot, source: 'desktop_bridge' });
  assert.equal(r1.status, 'success');

  const older = parseOutageDataUaPayload(
    makeOutageDataPayload({ region: 'krem', update: '20.12.2026 11:00', status: 'yes' }),
    'krem', now, now,
  );
  const r2 = await doCtx.send({ snapshot: older.snapshot, source: 'outage_data_ua' });
  assert.equal(r2.status, 'stale_snapshot');
  assert.equal(doCtx.record().groups['state_GPV1.1'].todayHash, '1'.repeat(24));
});

test('worker /check isolates DO failures from upstream fallback and returns 503 on upstream_not_ok', async () => {
  const requested = [];
  let doCalls = 0;
  const failingDoEnv = {
    ADMIN_KEY: 'test-key',
    SCHEDULE_MONITOR: {
      idFromName: name => name,
      get: () => ({
        fetch: async () => {
          doCalls++;
          return new Response('DO overloaded', { status: 503 });
        },
      }),
    },
  };

  global.fetch = async url => {
    const s = String(url);
    requested.push(s);
    if (s.includes('kyiv-region.json')) {
      return Response.json(makeOutageDataPayload({ region: 'krem', status: 'no' }));
    }
    throw new Error(`Unexpected fallback URL: ${s}`);
  };

  // When DO returns 503 after successful outage-data-ua fetch, Worker MUST NOT fall back to DTEK direct fetch!
  const resp = await worker.fetch(
    new Request('https://w.test/check?region=krem', { headers: { 'X-Admin-Key': 'test-key' } }),
    failingDoEnv, {},
  );
  assert.equal(resp.status, 503);
  assert.equal(doCalls, 1);
  assert.ok(!requested.some(u => u.includes('dtek-krem.com.ua')));

  // When Yasno fails and both KEM mirrors return ok:false -> HTTP 503 (never 400).
  global.fetch = async url => {
    const s = String(url);
    if (s.includes('yasno.ua')) return new Response('Down', { status: 503 });
    return Response.json(makeOutageDataPayload({ region: 'kem', ok: false }));
  };
  const kem503 = await worker.fetch(
    new Request('https://w.test/check?region=kem', { headers: { 'X-Admin-Key': 'test-key' } }),
    failingDoEnv, {},
  );
  assert.equal(kem503.status, 503);
});

test('worker /check uses outage-data-ua for KREM and falls back to outage-data-ua for KEM when Yasno fails', async () => {
  const captured = [];
  const requested = [];
  const env = {
    ADMIN_KEY: 'test-key',
    SCHEDULE_MONITOR: {
      idFromName: name => name,
      get: name => ({
        fetch: async (_url, init) => {
          captured.push({ doName: name, body: JSON.parse(init.body) });
          return Response.json({ status: 'success', errors: [], checkedGroups: 12 });
        },
      }),
    },
  };

  global.fetch = async url => {
    const s = String(url);
    requested.push(s);
    if (s.includes('kyiv-region.json')) {
      return Response.json(makeOutageDataPayload({ region: 'krem', status: 'no' }));
    }
    if (s.includes('yasno.ua')) {
      return new Response('Service Unavailable', { status: 503 });
    }
    if (s.includes('kyiv.json')) {
      return Response.json(makeOutageDataPayload({ region: 'kem', status: 'second' }));
    }
    throw new Error(`Unexpected URL: ${s}`);
  };

  const kremResp = await worker.fetch(
    new Request('https://w.test/check?region=krem', { headers: { 'X-Admin-Key': 'test-key' } }),
    env, {},
  );
  assert.equal(kremResp.status, 200);
  assert.equal(captured[0].doName, 'dtek-krem');
  assert.equal(captured[0].body.source, 'outage_data_ua');
  assert.ok(!requested.some(u => u.includes('dtek-krem.com.ua')), 'KREM must not hit DTEK directly when JSON succeeds');

  const kemResp = await worker.fetch(
    new Request('https://w.test/check?region=kem', { headers: { 'X-Admin-Key': 'test-key' } }),
    env, {},
  );
  assert.equal(kemResp.status, 200);
  assert.equal(captured[1].doName, 'dtek-kem');
  assert.equal(captured[1].body.source, 'outage_data_ua_fallback');
  assert.ok(captured[1].body.warnings.some(w => w.includes('Yasno API unavailable')));
});

test('confirmed emergency-only update refreshes lastScheduleCheck for current day so Android skips WebView', async () => {
  const doCtx = setupDo('kem');
  const initial = parseOutageDataUaPayload(
    makeOutageDataPayload({ region: 'kem', status: 'yes' }),
    'kem', now, now,
  );
  await doCtx.send({ snapshot: initial.snapshot, source: 'yasno_api' });
  const initialCheck = doCtx.record().lastScheduleCheck;
  assert.equal(initialCheck, now);

  // 10 minutes later Yasno confirms EmergencyShutdowns (no snapshot, no error).
  now += 10 * 60_000;
  const r2 = await doCtx.send({
    emergency: {
      active: true,
      observedAt: now,
      confirmed: true,
      isPossible: false,
      noticeText: 'За даними Yasno у Києві діють екстрені відключення.',
    },
    warnings: ['Yasno reports EmergencyShutdowns; hourly schedule skipped'],
    source: 'yasno_api',
  });
  assert.equal(r2.status, 'success');
  assert.equal(doCtx.record().lastScheduleCheck, now);
});
