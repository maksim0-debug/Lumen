import { isValidGroupId, isValidRegionId, REGION_CONFIGS, type RegionId } from './region';
import { ALL_GROUPS, nextCalendarDate, parseUpdateTime, PayloadError, type ScheduleSnapshot } from './schedule';

export const SNAPSHOT_TOPIC = 'lumen_schedules_v1';
export const JOURNAL_LIMIT = 2048;
export interface CompactSnapshot {
  v: 1;
  journalId: string;
  sequence: number;
  todayDate: string;
  tomorrowDate: string;
  sourceVersion: number;
  sourceUpdatedAt: string;
  alerts: number;
  groups: Record<string, [string, string | null]>;
}
export interface CompactSnapshotV2 {
  v: 2;
  region: RegionId;
  journalId: string;
  sequence: number;
  todayDate: string;
  tomorrowDate: string;
  sourceVersion: number;
  sourceUpdatedAt: string;
  alerts: string[];
  groups: Record<string, [string, string | null]>;
}
export type AnyCompactSnapshot = CompactSnapshot | CompactSnapshotV2;
export const publicationKey = (sequence: number): string => `publication:${String(sequence).padStart(16, '0')}`;

export function compactSnapshot(value: ScheduleSnapshot, journalId: string, sequence: number): CompactSnapshot {
  const today = value.days[0];
  const tomorrow = value.days.find(day => day.dayType === 'tomorrow');
  return {
    v: 1, journalId, sequence, todayDate: today.calendarDate,
    tomorrowDate: nextCalendarDate(today.calendarDate), sourceVersion: value.updateAt,
    sourceUpdatedAt: value.updateStr, alerts: 0,
    groups: Object.fromEntries(today.groups.map(group => [group.group,
      [group.hash, tomorrow?.groups.find(other => other.group === group.group)?.hash ?? null]])),
  };
}

export function compactSnapshotV2(
  value: ScheduleSnapshot,
  region: RegionId,
  journalId: string,
  sequence: number,
  alerts: string[] = [],
): CompactSnapshotV2 {
  const today = value.days[0];
  const tomorrow = value.days.find(day => day.dayType === 'tomorrow');
  const tomorrowByGroup = new Map((tomorrow?.groups ?? []).map(group => [group.group, group.hash]));
  return {
    v: 2,
    region,
    journalId,
    sequence,
    todayDate: today.calendarDate,
    tomorrowDate: nextCalendarDate(today.calendarDate),
    sourceVersion: value.updateAt,
    sourceUpdatedAt: value.updateStr,
    alerts: [...new Set(alerts)],
    groups: Object.fromEntries(today.groups.map(group => [
      group.group,
      [group.hash, tomorrowByGroup.get(group.group) ?? null],
    ])),
  };
}

function validateSnapshotHeader(value: {
  journalId: string;
  sequence: number;
  todayDate: string;
  tomorrowDate: string;
  sourceVersion: number;
  sourceUpdatedAt: string;
}): void {
  if (typeof value.journalId !== 'string' || !/^[a-zA-Z0-9-]{1,64}$/.test(value.journalId) ||
      !Number.isSafeInteger(value.sequence) || value.sequence < 1 ||
      typeof value.todayDate !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value.todayDate) ||
      !Number.isFinite(Date.parse(`${value.todayDate}T00:00:00Z`)) ||
      new Date(`${value.todayDate}T00:00:00Z`).toISOString().slice(0, 10) !== value.todayDate ||
      value.tomorrowDate !== nextCalendarDate(value.todayDate) ||
      !Number.isSafeInteger(value.sourceVersion) || value.sourceVersion < 1 ||
      parseUpdateTime(value.sourceUpdatedAt) !== value.sourceVersion) {
    throw new PayloadError('Invalid compact snapshot');
  }
}

export function validateCompactSnapshot(value: CompactSnapshot): void {
  if (!value || value.v !== 1 || !Number.isInteger(value.alerts) || value.alerts < 0 || value.alerts > 0xffffff ||
      !value.groups || Object.keys(value.groups).length !== ALL_GROUPS.length) {
    throw new PayloadError('Invalid compact snapshot');
  }
  validateSnapshotHeader(value);
  let published: boolean | undefined;
  for (const group of ALL_GROUPS) {
    const pair = value.groups[group];
    if (!Array.isArray(pair) || pair.length !== 2 || typeof pair[0] !== 'string' || !/^[0-4]{24}$/.test(pair[0]) ||
        (pair[1] !== null && (typeof pair[1] !== 'string' || !/^[0-4]{24}$/.test(pair[1]))) ||
        (published !== undefined && published !== (pair[1] !== null))) throw new PayloadError('Incomplete compact snapshot');
    published = pair[1] !== null;
  }
}

export function validateCompactSnapshotV2(value: CompactSnapshotV2): void {
  if (!value || value.v !== 2 || !isValidRegionId(value.region) ||
      !Array.isArray(value.alerts) || !value.groups || typeof value.groups !== 'object') {
    throw new PayloadError('Invalid compact snapshot v2');
  }
  validateSnapshotHeader(value);
  const keys = Object.keys(value.groups);
  const maxGroups = REGION_CONFIGS[value.region].maxGroups;
  if (keys.length === 0 || keys.length > maxGroups) {
    throw new PayloadError('Invalid compact snapshot v2 group count');
  }
  let published: boolean | undefined;
  for (const group of keys) {
    if (!isValidGroupId(group)) throw new PayloadError(`Invalid group key in snapshot v2: ${group}`);
    const pair = value.groups[group];
    if (!Array.isArray(pair) || pair.length !== 2 || typeof pair[0] !== 'string' || !/^[0-4]{24}$/.test(pair[0]) ||
        (pair[1] !== null && (typeof pair[1] !== 'string' || !/^[0-4]{24}$/.test(pair[1]))) ||
        (published !== undefined && published !== (pair[1] !== null))) {
      throw new PayloadError('Incomplete compact snapshot v2');
    }
    published = pair[1] !== null;
  }
  for (const alertGroup of value.alerts) {
    if (typeof alertGroup !== 'string' || !Object.hasOwn(value.groups, alertGroup)) {
      throw new PayloadError('Invalid alert reference in compact snapshot v2');
    }
  }
}

export function validateAnyCompactSnapshot(value: AnyCompactSnapshot): void {
  if (!value || typeof value !== 'object') throw new PayloadError('Invalid compact snapshot');
  if (value.v === 2) return validateCompactSnapshotV2(value);
  return validateCompactSnapshot(value);
}

/** FCM topic limits include UTF-8 keys and values. Counting JSON is conservative. */
export function fitsTopicPayload(data: Record<string, string>): boolean {
  return new TextEncoder().encode(JSON.stringify(data)).length <= 2048;
}
