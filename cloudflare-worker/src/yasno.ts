import type { EmergencyObservation } from './emergency';
import { compareGroupIds, isValidGroupId, normalizeGroupId, REGION_CONFIGS } from './region';
import {
  calendarDate,
  formatUpdateTime,
  nextCalendarDate,
  PayloadError,
  readLimitedBody,
  type GroupSchedule,
  type ScheduleDay,
  type ScheduleSnapshot,
} from './schedule';

export const YASNO_KYIV_PLANNED_URL = REGION_CONFIGS.kem.yasnoPlannedUrl!;
export const MAX_YASNO_BYTES = 512 * 1024;

export interface YasnoSlot {
  start: number;
  end: number;
  type: string;
}

export interface YasnoDay {
  slots?: YasnoSlot[];
  date?: string;
  status?: string;
}

export interface YasnoGroupEntry {
  today?: YasnoDay;
  tomorrow?: YasnoDay;
  updatedOn?: string;
}

export interface YasnoParseResult {
  snapshot?: ScheduleSnapshot;
  emergency?: EmergencyObservation;
  warnings: string[];
}

type HalfHourStatus = 'on' | 'off' | 'maybe';

function isObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function mapYasnoSlotType(rawType: string): HalfHourStatus {
  switch (rawType) {
    case 'NotPlanned':
      return 'on';
    case 'Definite':
      return 'off';
    case 'Probable':
    case 'Possible':
      return 'maybe';
    default:
      throw new PayloadError(`Unknown Yasno slot type: ${rawType}`, 'invalid_schedule');
  }
}

export function yasnoSlotsToHashAndMinutes(group: string, rawSlots: unknown): { hash: string; outageMinutes: number } {
  if (!Array.isArray(rawSlots) || rawSlots.length === 0) {
    throw new PayloadError(`${group}: missing Yasno slots`, 'invalid_schedule');
  }
  const halves = new Array<HalfHourStatus | undefined>(48);
  for (const item of rawSlots) {
    if (!isObject(item) || typeof item.type !== 'string') {
      throw new PayloadError(`${group}: malformed Yasno slot`, 'invalid_schedule');
    }
    const start = item.start;
    const end = item.end;
    if (typeof start !== 'number' || typeof end !== 'number' ||
        !Number.isInteger(start) || !Number.isInteger(end) ||
        start < 0 || end > 1440 || start >= end) {
      throw new PayloadError(`${group}: invalid Yasno slot bounds`, 'invalid_schedule');
    }
    const status = mapYasnoSlotType(item.type);
    const firstBucket = Math.floor(start / 30);
    const lastBucket = Math.ceil(end / 30);
    for (let bucket = firstBucket; bucket < lastBucket; bucket++) {
      const midpoint = bucket * 30 + 15;
      if (midpoint < start || midpoint >= end) continue;
      const existing = halves[bucket];
      if (existing === undefined ||
          status === 'off' ||
          (status === 'maybe' && existing === 'on')) {
        halves[bucket] = status;
      }
    }
  }
  let hash = '';
  let outageMinutes = 0;
  for (let hour = 0; hour < 24; hour++) {
    const first = halves[hour * 2];
    const second = halves[hour * 2 + 1];
    if (!first || !second) {
      throw new PayloadError(`${group}: incomplete Yasno day coverage at hour ${hour + 1}`, 'invalid_schedule');
    }
    if (first === 'off' && second === 'off') {
      hash += '1';
      outageMinutes += 60;
    } else if (first === 'off' && second === 'on') {
      hash += '2';
      outageMinutes += 30;
    } else if (first === 'on' && second === 'off') {
      hash += '3';
      outageMinutes += 30;
    } else if (first === 'maybe' || second === 'maybe') {
      hash += '4';
    } else {
      hash += '0';
    }
  }
  return { hash, outageMinutes };
}

function parseYasnoDateKey(rawDate: unknown, label: string): { dateKey: string; calendar: string } {
  if (typeof rawDate !== 'string' || !rawDate.trim()) {
    throw new PayloadError(`Missing Yasno ${label} date`, 'invalid_schedule');
  }
  const epochMs = Date.parse(rawDate);
  if (!Number.isFinite(epochMs)) {
    throw new PayloadError(`Invalid Yasno ${label} date`, 'invalid_schedule');
  }
  return { dateKey: String(Math.floor(epochMs / 1000)), calendar: calendarDate(epochMs) };
}

export function parseYasnoPlannedOutages(
  payload: unknown,
  now = Date.now(),
  observedAt = now,
): YasnoParseResult {
  if (!isObject(payload)) {
    throw new PayloadError('Yasno payload must be a JSON object', 'invalid_schedule');
  }
  const warnings: string[] = [];
  const entries: Array<[string, YasnoGroupEntry]> = [];
  for (const [rawKey, value] of Object.entries(payload)) {
    const group = normalizeGroupId(rawKey);
    if (!isValidGroupId(group)) continue;
    if (!isObject(value)) {
      throw new PayloadError(`${group}: malformed Yasno entry`, 'invalid_schedule');
    }
    entries.push([group, value as YasnoGroupEntry]);
  }
  entries.sort(([a], [b]) => compareGroupIds(a, b));
  if (entries.length === 0 || entries.length > REGION_CONFIGS.kem.maxGroups) {
    throw new PayloadError(`Invalid Yasno group count: ${entries.length}`, 'invalid_schedule');
  }

  let updateAt = 0;
  let emergencyCount = 0;
  const todayStatuses = new Set<string>();
  const tomorrowStatuses = new Set<string>();
  const todayDates = new Set<string>();
  const tomorrowDates = new Set<string>();
  const currentKyivDate = calendarDate(now);
  const expectedTomorrow = nextCalendarDate(currentKyivDate);

  for (const [group, entry] of entries) {
    if (typeof entry.updatedOn === 'string' && entry.updatedOn.trim()) {
      const parsed = Date.parse(entry.updatedOn);
      if (Number.isFinite(parsed) && parsed > updateAt) updateAt = parsed;
    }
    const todayStatus = typeof entry.today?.status === 'string' ? entry.today.status.trim() : '';
    todayStatuses.add(todayStatus);
    if (todayStatus === 'EmergencyShutdowns') emergencyCount++;
    if (entry.today?.date) {
      todayDates.add(parseYasnoDateKey(entry.today.date, `${group} today`).calendar);
    }
    const tomorrowStatus = typeof entry.tomorrow?.status === 'string' ? entry.tomorrow.status.trim() : '';
    if (tomorrowStatus) tomorrowStatuses.add(tomorrowStatus);
    if (entry.tomorrow?.date) {
      tomorrowDates.add(parseYasnoDateKey(entry.tomorrow.date, `${group} tomorrow`).calendar);
    }
  }

  // Only emit a confirmed Yasno emergency observation when all groups agree,
  // avoiding false global alerts from transient mixed updates.
  const emergency: EmergencyObservation | undefined = emergencyCount === entries.length
    ? {
        active: true,
        observedAt,
        confirmed: true,
        isPossible: false,
        noticeText: 'За даними Yasno у Києві діють екстрені відключення.',
      }
    : undefined;

  if (emergencyCount > 0 && emergencyCount < entries.length) {
    warnings.push(`Partial Yasno EmergencyShutdowns status (${emergencyCount}/${entries.length})`);
  }

  if (todayStatuses.size !== 1 || !todayStatuses.has('ScheduleApplies')) {
    if (emergency) {
      return { emergency, warnings: ['Yasno reports EmergencyShutdowns; hourly schedule skipped'] };
    }
    const list = [...todayStatuses].join(', ') || 'missing';
    throw new PayloadError(`Yasno today schedule is not active (status: ${list})`, 'schedule_not_active');
  }

  if (updateAt <= 0) {
    throw new PayloadError('Missing or invalid Yasno updatedOn timestamp', 'invalid_schedule');
  }
  if (updateAt > now + 4 * 3600_000) {
    throw new PayloadError('Yasno updatedOn timestamp is too far in the future', 'invalid_schedule');
  }

  if (todayDates.size !== 1 || !todayDates.has(currentKyivDate)) {
    throw new PayloadError('Yasno today schedule is not for the current Kyiv day', 'stale_snapshot');
  }

  const todayGroups: GroupSchedule[] = [];
  let todayDateKey = '';
  for (const [group, entry] of entries) {
    const info = parseYasnoDateKey(entry.today!.date, `${group} today`);
    if (!todayDateKey) todayDateKey = info.dateKey;
    const { hash, outageMinutes } = yasnoSlotsToHashAndMinutes(group, entry.today!.slots);
    todayGroups.push({ group, hash, outageMinutes });
  }

  const days: ScheduleDay[] = [
    { dayType: 'today', dateKey: todayDateKey, calendarDate: currentKyivDate, groups: todayGroups },
  ];

  const hasAnyTomorrowEntry = entries.some(([, entry]) => entry.tomorrow !== undefined && entry.tomorrow !== null);
  if (hasAnyTomorrowEntry) {
    const allWaiting = tomorrowStatuses.size === 1 && tomorrowStatuses.has('WaitingForSchedule')
      && entries.every(([, entry]) => !entry.tomorrow?.slots || entry.tomorrow.slots.length === 0);
    const allApplied = tomorrowStatuses.size === 1 && tomorrowStatuses.has('ScheduleApplies');
    if (allApplied) {
      if (tomorrowDates.size !== 1 || !tomorrowDates.has(expectedTomorrow)) {
        throw new PayloadError('Yasno tomorrow schedule date does not match next Kyiv day', 'invalid_schedule');
      }
      const tomorrowGroups: GroupSchedule[] = [];
      let tomorrowDateKey = '';
      for (const [group, entry] of entries) {
        const info = parseYasnoDateKey(entry.tomorrow!.date, `${group} tomorrow`);
        if (!tomorrowDateKey) tomorrowDateKey = info.dateKey;
        const { hash, outageMinutes } = yasnoSlotsToHashAndMinutes(group, entry.tomorrow!.slots);
        tomorrowGroups.push({ group, hash, outageMinutes });
      }
      days.push({
        dayType: 'tomorrow',
        dateKey: tomorrowDateKey,
        calendarDate: expectedTomorrow,
        groups: tomorrowGroups,
      });
    } else if (!allWaiting) {
      const list = [...tomorrowStatuses].join(', ') || 'missing';
      throw new PayloadError(`Incomplete or unsupported Yasno tomorrow status: ${list}`, 'invalid_schedule');
    }
  }

  const snapshot: ScheduleSnapshot = {
    region: 'kem',
    updateStr: formatUpdateTime(updateAt, true),
    updateAt,
    days,
  };
  return { snapshot, warnings };
}

export async function fetchYasnoPlannedOutages(
  fetchImpl: typeof fetch = fetch,
  url = YASNO_KYIV_PLANNED_URL,
): Promise<YasnoParseResult> {
  const startedAt = Date.now();
  const response = await fetchImpl(url, {
    signal: AbortSignal.timeout(15_000),
    headers: {
      Accept: 'application/json',
      'Cache-Control': 'no-cache, no-store',
    },
  });
  if (!response.ok) {
    throw new Error(`Yasno HTTP ${response.status}`);
  }
  const body = await readLimitedBody(response.body, MAX_YASNO_BYTES);
  let parsed: unknown;
  try {
    parsed = JSON.parse(body);
  } catch {
    throw new PayloadError('Yasno response is not valid JSON', 'invalid_schedule');
  }
  const dateHeader = Date.parse(response.headers.get('Date') ?? '');
  const ageHeader = Number(response.headers.get('Age') ?? 0);
  const observedAt = Math.min(
    startedAt - (Number.isFinite(ageHeader) && ageHeader >= 0 ? ageHeader * 1000 : 0),
    Number.isFinite(dateHeader) ? dateHeader : startedAt,
  );
  return parseYasnoPlannedOutages(parsed, startedAt, observedAt);
}
