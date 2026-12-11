import type { DayType } from './schedule';

export interface ScheduleInterval {
  startSlot: number; // 0..47
  endSlot: number;   // 1..48
}

type SlotStatus = 'on' | 'off' | 'maybe';
type ChangeKind = 'modified' | 'shifted' | 'split' | 'merged' | 'added' | 'removed' | 'rewritten';

interface IntervalChange {
  kind: ChangeKind;
  oldIntervals: ScheduleInterval[];
  newIntervals: ScheduleInterval[];
  sortStartSlot: number;
}

export interface FormattedScheduleNotification {
  title: string;
  body: string;
}

const MAX_DETAILED_CHANGES = 3;
const MAX_LISTED_INTERVALS = 5;
const MAX_SHIFT_GAP_SLOTS = 8; // 4 hours
const MAX_BODY_CHARS = 180;

export function formatSlot(slot: number): string {
  const totalMinutes = slot * 30;
  const hours = Math.floor(totalMinutes / 60);
  const minutes = totalMinutes % 60;
  return `${String(hours).padStart(2, '0')}:${String(minutes).padStart(2, '0')}`;
}

export function formatInterval(interval: ScheduleInterval): string {
  return `${formatSlot(interval.startSlot)}–${formatSlot(interval.endSlot)}`;
}

export function formatHours(totalMinutes: number): string {
  const abs = Math.abs(totalMinutes);
  return abs % 60 === 0 ? String(abs / 60) : (abs / 60).toFixed(1);
}

function decodeSlots(hash: string): SlotStatus[] {
  const slots: SlotStatus[] = [];
  for (let i = 0; i < 24; i++) {
    switch (hash[i]) {
      case '1': slots.push('off', 'off'); break;
      case '2': slots.push('off', 'on'); break;
      case '3': slots.push('on', 'off'); break;
      case '4': slots.push('maybe', 'maybe'); break;
      default: slots.push('on', 'on'); break;
    }
  }
  return slots;
}

export function extractIntervals(hash: string, target: SlotStatus = 'off'): ScheduleInterval[] {
  if (!/^[0-4]{24}$/.test(hash)) return [];
  const slots = decodeSlots(hash);
  const result: ScheduleInterval[] = [];
  let i = 0;
  while (i < slots.length) {
    if (slots[i] !== target) { i++; continue; }
    let j = i + 1;
    while (j < slots.length && slots[j] === target) j++;
    result.push({ startSlot: i, endSlot: j });
    i = j;
  }
  return result;
}

export function totalOutageMinutes(hash: string): number {
  return extractIntervals(hash, 'off').reduce((sum, iv) => sum + (iv.endSlot - iv.startSlot) * 30, 0);
}

function overlaps(a: ScheduleInterval, b: ScheduleInterval): boolean {
  return Math.max(a.startSlot, b.startSlot) < Math.min(a.endSlot, b.endSlot);
}

function intervalKey(iv: ScheduleInterval): string {
  return `${iv.startSlot}:${iv.endSlot}`;
}

function diffIntervals(oldIntervals: ScheduleInterval[], newIntervals: ScheduleInterval[]): IntervalChange[] {
  const oldSet = new Set(oldIntervals.map(intervalKey));
  const newSet = new Set(newIntervals.map(intervalKey));
  const remOld = oldIntervals.filter(iv => !newSet.has(intervalKey(iv)));
  const remNew = newIntervals.filter(iv => !oldSet.has(intervalKey(iv)));
  if (remOld.length === 0 && remNew.length === 0) return [];

  const visitedOld = Array<boolean>(remOld.length).fill(false);
  const visitedNew = Array<boolean>(remNew.length).fill(false);
  const unmatchedOld: ScheduleInterval[] = [];
  const unmatchedNew: ScheduleInterval[] = [];
  const changes: IntervalChange[] = [];

  for (let i = 0; i < remOld.length; i++) {
    if (visitedOld[i]) continue;
    const compOld: ScheduleInterval[] = [];
    const compNew: ScheduleInterval[] = [];
    const queue = [i];
    visitedOld[i] = true;
    while (queue.length > 0) {
      const oIdx = queue.pop()!;
      const oVal = remOld[oIdx];
      compOld.push(oVal);
      for (let j = 0; j < remNew.length; j++) {
        if (visitedNew[j] || !overlaps(oVal, remNew[j])) continue;
        visitedNew[j] = true;
        compNew.push(remNew[j]);
        for (let k = 0; k < remOld.length; k++) {
          if (!visitedOld[k] && overlaps(remOld[k], remNew[j])) {
            visitedOld[k] = true;
            queue.push(k);
          }
        }
      }
    }
    if (compNew.length === 0) {
      unmatchedOld.push(...compOld);
    } else {
      compOld.sort((a, b) => a.startSlot - b.startSlot);
      compNew.sort((a, b) => a.startSlot - b.startSlot);
      const kind: ChangeKind = compOld.length === 1 && compNew.length === 1 ? 'modified'
        : compOld.length === 1 ? 'split'
        : compNew.length === 1 ? 'merged' : 'rewritten';
      changes.push({
        kind,
        oldIntervals: compOld,
        newIntervals: compNew,
        sortStartSlot: Math.min(compOld[0].startSlot, compNew[0].startSlot),
      });
    }
  }

  for (let j = 0; j < remNew.length; j++) {
    if (!visitedNew[j]) unmatchedNew.push(remNew[j]);
  }

  if (unmatchedOld.length === 1 && unmatchedNew.length === 1) {
    const oldOne = unmatchedOld[0];
    const newOne = unmatchedNew[0];
    const gap = oldOne.endSlot <= newOne.startSlot
      ? newOne.startSlot - oldOne.endSlot
      : oldOne.startSlot - newOne.endSlot;
    if ((oldOne.endSlot - oldOne.startSlot) === (newOne.endSlot - newOne.startSlot) || gap <= MAX_SHIFT_GAP_SLOTS) {
      changes.push({
        kind: 'shifted',
        oldIntervals: [oldOne],
        newIntervals: [newOne],
        sortStartSlot: Math.min(oldOne.startSlot, newOne.startSlot),
      });
      unmatchedOld.length = 0;
      unmatchedNew.length = 0;
    }
  }

  for (const oldOne of unmatchedOld) {
    changes.push({ kind: 'removed', oldIntervals: [oldOne], newIntervals: [], sortStartSlot: oldOne.startSlot });
  }
  for (const newOne of unmatchedNew) {
    changes.push({ kind: 'added', oldIntervals: [], newIntervals: [newOne], sortStartSlot: newOne.startSlot });
  }

  changes.sort((a, b) => a.sortStartSlot - b.sortStartSlot);
  return changes;
}

function joinIntervals(intervals: ScheduleInterval[]): string {
  if (intervals.length <= MAX_LISTED_INTERVALS) {
    return intervals.map(formatInterval).join(', ');
  }
  const head = intervals.slice(0, MAX_LISTED_INTERVALS).map(formatInterval).join(', ');
  return `${head} та ще ${intervals.length - MAX_LISTED_INTERVALS}`;
}

function formatChangeLine(change: IntervalChange, prefixed: boolean): string {
  switch (change.kind) {
    case 'modified': {
      const core = `${formatInterval(change.oldIntervals[0])} → ${formatInterval(change.newIntervals[0])}`;
      return prefixed ? `Змінено: ${core}` : core;
    }
    case 'shifted':
      return `Перенесено: ${formatInterval(change.oldIntervals[0])} → ${formatInterval(change.newIntervals[0])}`;
    case 'split': {
      const core = `${formatInterval(change.oldIntervals[0])} → ${joinIntervals(change.newIntervals)}`;
      return prefixed ? `Розділено: ${core}` : core;
    }
    case 'merged': {
      const core = `${joinIntervals(change.oldIntervals)} → ${formatInterval(change.newIntervals[0])}`;
      return prefixed ? `Об'єднано: ${core}` : core;
    }
    case 'added':
      return `Додано: ${formatInterval(change.newIntervals[0])}`;
    case 'removed':
      return `Скасовано: ${formatInterval(change.oldIntervals[0])}`;
    case 'rewritten':
      return `Оновлено: ${joinIntervals(change.newIntervals)}`;
  }
}

function clampBody(text: string, fallback: string): string {
  if (text.length <= MAX_BODY_CHARS) return text;
  if (fallback.length <= MAX_BODY_CHARS) return fallback;
  return `${fallback.slice(0, MAX_BODY_CHARS - 1)}…`;
}

export function formatScheduleNotification(params: {
  group: string;
  dayType: DayType;
  currentHash: string;
  previousHash?: string;
  published?: boolean;
  recoveryFallback?: boolean;
}): FormattedScheduleNotification {
  const { group, dayType, currentHash, previousHash, published = false, recoveryFallback = false } = params;
  const name = group.replace('GPV', 'Група ');
  const dayLabel = dayType === 'tomorrow' ? 'Завтра' : 'Сьогодні';
  const dayLower = dayType === 'tomorrow' ? 'завтра' : 'сьогодні';
  const newOff = extractIntervals(currentHash, 'off');
  const newMinutes = totalOutageMinutes(currentHash);
  const newHours = formatHours(newMinutes);

  if (published || !previousHash || !/^[0-4]{24}$/.test(previousHash)) {
    if (newOff.length === 0) {
      return {
        title: `Графік на ${dayLower}: без відключень (${name})`,
        body: 'Відключень не заплановано.',
      };
    }
    const list = joinIntervals(newOff);
    const body = clampBody(`Без світла (${newHours} год): ${list}`, `Заплановано ${newHours} год без світла.`);
    return {
      title: `Опубліковано графік на ${dayLower} (${name})`,
      body,
    };
  }

  if (recoveryFallback) {
    const body = newOff.length === 0
      ? `Оновлений графік на ${dayLower}: відключень не заплановано.`
      : clampBody(
          `Оновлений графік на ${dayLower} (${newHours} год): ${joinIntervals(newOff)}`,
          `Оновлений графік на ${dayLower}: без світла ${newHours} год.`,
        );
    return {
      title: `${dayLabel}: графік оновлено (${name})`,
      body,
    };
  }

  const oldOff = extractIntervals(previousHash, 'off');
  const oldMinutes = totalOutageMinutes(previousHash);
  const oldHours = formatHours(oldMinutes);
  const delta = newMinutes - oldMinutes;

  // All outages cancelled.
  if (oldOff.length > 0 && newOff.length === 0) {
    return {
      title: `${dayLabel}: усі відключення скасовано (${name})`,
      body: `Світло весь день (було ${oldHours} год без світла).`,
    };
  }

  // First outages added on an outage-free day.
  if (oldOff.length === 0 && newOff.length > 0) {
    const list = joinIntervals(newOff);
    return {
      title: `${dayLabel}: додано відключення (${name})`,
      body: clampBody(`Додано: ${list}\nУсього без світла: ${newHours} год`, `Додано відключення: ${newHours} год.`),
    };
  }

  const changes = diffIntervals(oldOff, newOff);

  // Grey-zone (maybe) only change.
  if (changes.length === 0) {
    const oldMaybe = extractIntervals(previousHash, 'maybe');
    const newMaybe = extractIntervals(currentHash, 'maybe');
    const body = newMaybe.length === 0 && oldMaybe.length > 0
      ? clampBody(`Скасовано можливі відключення: ${joinIntervals(oldMaybe)}`, 'Скасовано можливі відключення.')
      : newMaybe.length > 0
        ? clampBody(`Можливі відключення: ${joinIntervals(newMaybe)}`, 'Оновлено можливі відключення.')
        : `Оновлено графік на ${dayLower}.`;
    return {
      title: `${dayLabel}: оновлено можливі відключення (${name})`,
      body,
    };
  }

  const title = delta === 0
    ? `${dayLabel}: змінено час відключень (${name})`
    : `${dayLabel}: світла ${delta < 0 ? '+' : '−'}${formatHours(delta)} год (${name})`;

  const summaryLine = oldMinutes === newMinutes
    ? `Усього без світла: ${newHours} год (без змін)`
    : `Усього без світла: ${newHours} год (було ${oldHours} год)`;

  const fallbackNewSchedule = clampBody(
    `Новий графік (${newHours} год, було ${oldHours} год):\n${joinIntervals(newOff)}`,
    `Новий графік: ${newHours} год без світла (було ${oldHours} год).`,
  );

  const hasRewrite = changes.some(c => c.kind === 'rewritten');

  if (changes.length === 1 && !hasRewrite) {
    const change = changes[0];
    const line1 = formatChangeLine(change, true);
    const line2 = change.kind === 'removed' && newOff.length > 0 && newOff.length <= 3
      ? `Залишилось: ${joinIntervals(newOff)} (${newHours} год)`
      : summaryLine;
    return {
      title,
      body: clampBody(`${line1}\n${line2}`, fallbackNewSchedule),
    };
  }

  if (changes.length <= MAX_DETAILED_CHANGES && !hasRewrite) {
    const lines = [
      ...changes.map(c => `• ${formatChangeLine(c, false)}`),
      summaryLine,
    ];
    return {
      title,
      body: clampBody(lines.join('\n'), fallbackNewSchedule),
    };
  }

  return { title, body: fallbackNewSchedule };
}
