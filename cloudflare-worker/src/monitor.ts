import {
  acceptEmergency, EMERGENCY_MAX_AGE, formatRaionShortList, normalizeRaionList,
  readEmergencyObservation, retryDelay, type EmergencyObservation, type EmergencyState,
} from './emergency';
import { formatScheduleNotification } from './diff';
import { FcmMessageOptions, getServiceAccount, groupToTopic, sendFcmTopicNotification, type SnapshotReference } from './fcm';
import { getRegionConfig, isValidGroupId, isValidRegionId, parseRegionParam, type RegionId } from './region';
import {
  ALL_GROUPS, calendarDate, nextCalendarDate, parseSnapshotForRegion, parseUpdateTime,
  PayloadError, ScheduleDay, ScheduleSnapshot,
} from './schedule';
import type { Env } from './index';
import {
  compactSnapshot, compactSnapshotV2, JOURNAL_LIMIT, publicationKey,
  validateAnyCompactSnapshot, type AnyCompactSnapshot,
} from './snapshot';

export interface MonitoringReport {
  timestamp: string;
  region?: RegionId;
  status: string;
  source: string;
  dryRun: boolean;
  checkedGroups: number;
  changesDetected: string[];
  notificationsSent: string[];
  notificationsPlanned: string[];
  suppressedFlaps: string[];
  errors: string[];
  dtekUpdateStr?: string;
  isEmergency?: boolean;
  emergencyProcessed?: boolean;
  scheduleStatus?: string;
  warnings?: string[];
}
export interface MonitorProcessInput {
  html?: string;
  snapshot?: ScheduleSnapshot;
  emergency?: EmergencyObservation;
  source: string;
  dryRun: boolean;
  observedAt?: number;
  region?: RegionId;
  warnings?: string[];
}
interface PendingMessage {
  options: FcmMessageOptions;
  snapshotRef?: SnapshotReference;
  calendarDate: string;
  attempts: number;
  nextAttemptAt: number;
}
interface GroupState {
  dateKey: string;
  calendarDate: string;
  todayHash: string;
  outageMinutes: number;
  version: number;
  source: string;
  dtekUpdateStr: string;
  updatedAt: string;
  lastNotifiedAt?: string;
  deliveryFailed?: boolean;
  pending?: PendingMessage;
}
interface MonitorState {
  schemaVersion: 1;
  region?: RegionId;
  groups: Record<string, GroupState>;
  snapshot?: { calendarDate: string; version: number; fingerprint: string };
  emergency?: EmergencyState;
  pendingEmergency?: PendingMessage;
  publication?: AnyCompactSnapshot;
  pendingSnapshot?: PendingMessage;
  lastScheduleCheck?: number;
}
const STORAGE_KEY = 'monitor-v1';

function report(source: string, dryRun: boolean, region: RegionId): MonitoringReport {
  return {
    timestamp: new Date().toISOString(),
    ...(region !== 'krem' ? { region } : {}),
    status: dryRun ? 'dry_run_success' : 'success',
    source,
    dryRun,
    checkedGroups: 0,
    changesDetected: [],
    notificationsSent: [],
    notificationsPlanned: [],
    suppressedFlaps: [],
    errors: [],
  };
}
function keyFor(group: string, dayType: string): string {
  return `state_${dayType === 'tomorrow' ? 'tomorrow_' : ''}${group}`;
}

/** One writer per regional Durable Object: serialize across network awaits and storage writes. */
export class ScheduleMonitor {
  private tail: Promise<void> = Promise.resolve();
  constructor(private readonly state: DurableObjectState, private readonly env: Env) {}

  private enqueue<T>(task: () => Promise<T>): Promise<T> {
    const result = this.tail.then(task);
    this.tail = result.then(() => undefined, () => undefined);
    return result;
  }

  private async resolveStoredSnapshot(ref: SnapshotReference | undefined, fallback?: AnyCompactSnapshot): Promise<AnyCompactSnapshot | undefined> {
    if (!ref) return fallback;
    if (fallback && fallback.journalId === ref.journalId && fallback.sequence === ref.sequence) return fallback;
    const loaded = await this.state.storage.get<AnyCompactSnapshot>(publicationKey(ref.sequence));
    if (loaded && loaded.journalId === ref.journalId && loaded.sequence === ref.sequence) return loaded;
    return undefined;
  }

  async fetch(request: Request): Promise<Response> {
    // Readers use a consistent storage transaction, independent of FCM network
    // delivery. A slow group send cannot stall every client's recovery API.
    if (request.method === 'GET') return this.readPublications(new URL(request.url));
    return this.enqueue(async () => {
      const input = await request.json() as MonitorProcessInput;
      const region: RegionId = isValidRegionId(input.region) ? input.region : 'krem';
      const regionConfig = getRegionConfig(region);
      const result = report(input.source, input.dryRun, region);
      if (input.warnings?.length) result.warnings = [...input.warnings];
      try {
        let snapshot: ScheduleSnapshot | undefined = input.snapshot;
        let scheduleError: unknown;
        if (!snapshot && typeof input.html === 'string') {
          try { snapshot = parseSnapshotForRegion(input.html, region); } catch (error) { scheduleError = error; }
        } else if (!snapshot && !input.emergency) {
          scheduleError = new PayloadError('No schedule payload provided', 'no_data_extracted');
        }
        const stored = await this.load(region);
        let next = structuredClone(stored);
        next.region = region;
        const stagedPublications: AnyCompactSnapshot[] = [];
        if (snapshot) {
          try {
            const pub = this.acceptSnapshot(next, stored, snapshot, result, region);
            if (pub) stagedPublications.push(pub);
          } catch (error) {
            scheduleError = error;
            next = structuredClone(stored);
            next.region = region;
            result.changesDetected = [];
            result.notificationsPlanned = [];
            result.errors = [];
          }
        }
        const observation = input.emergency
          ?? (typeof input.html === 'string' ? readEmergencyObservation(input.html, input.observedAt, region) : undefined);
        if (observation) {
          const emergency = acceptEmergency(stored.emergency, observation);
          // A retry of an already accepted observation is successful too. It
          // must not advance the confirmation clock or create another push.
          const acceptedReplay = emergency?.seenAt === observation.observedAt &&
            (emergency.cancellationSince !== undefined
              ? !observation.active : emergency.active === observation.active);
          result.emergencyProcessed = emergency !== stored.emergency || acceptedReplay;
          if (emergency) {
            next.emergency = emergency;
            result.isEmergency = emergency.active;
            if (emergency.changedAt !== stored.emergency?.changedAt &&
                (stored.emergency !== undefined || emergency.active)) {
              const label = `emergency_${emergency.active ? 'started' : 'cancelled'}`;
              result.changesDetected.push(label);
              result.notificationsPlanned.push(label);
              const regionScope = region === 'kem' ? ' у Києві' : '';
              const raionHint = region === 'krem' && emergency.active && emergency.affectedRaions?.length
                ? ` (${formatRaionShortList(emergency.affectedRaions)})`
                : '';
              const title = emergency.active
                ? (emergency.isPossible ? `Можливі екстрені відключення${regionScope}` : `Екстрені відключення${regionScope}`)
                : `Екстрені відключення скасовано${regionScope}`;
              const body = emergency.active
                ? (emergency.isPossible
                    ? `ДТЕК повідомляє про можливі або локальні відключення${regionScope}${raionHint}. Перевірте повідомлення на сайті ДТЕК.`
                    : `ДТЕК повідомляє про екстрені відключення${regionScope}. Можливі відхилення від графіків.`)
                : `ДТЕК повідомляє про скасування екстрених відключень${regionScope}.`;
              next.pendingEmergency = {
                calendarDate: calendarDate(),
                attempts: 0,
                nextAttemptAt: Date.now(),
                options: {
                  topic: regionConfig.emergencyTopic,
                  collapseKey: regionConfig.emergencyCollapseKey,
                  region,
                  group: 'EMERGENCY',
                  changeType: 'emergency_alert',
                  title,
                  body,
                  isEmergency: emergency.active,
                  observedAt: emergency.observedAt,
                  isPossible: emergency.isPossible ?? false,
                  noticeText: emergency.noticeText,
                  ...(emergency.active && emergency.scope ? { scope: emergency.scope } : {}),
                  ...(emergency.active && emergency.affectedRaions?.length ? { affectedRaions: emergency.affectedRaions } : {}),
                  expiresAt: emergency.observedAt + EMERGENCY_MAX_AGE,
                  eventId: `${regionConfig.eventPrefix}emergency:${emergency.changedAt}:${emergency.active}`,
                },
              };
            }
          }
        }
        if (scheduleError) {
          result.scheduleStatus = scheduleError instanceof PayloadError ? scheduleError.status : 'storage_error';
          const message = scheduleError instanceof Error ? scheduleError.message : String(scheduleError);
          if (result.emergencyProcessed) {
            result.status = input.dryRun ? 'dry_run_success' : 'emergency_only';
            result.warnings = [...(result.warnings ?? []), message];
          } else {
            result.status = result.scheduleStatus;
            result.errors.push(message);
          }
        }
        if (!input.dryRun && (!scheduleError || result.emergencyProcessed)) {
          // Keep lastScheduleCheck fresh when Yasno/upstream cleanly confirms
          // active emergency shutdowns (no schedule error) for the current day
          // so Android clients do not needlessly wake up WebView fallback.
          if (!snapshot && !scheduleError && result.emergencyProcessed &&
              next.emergency?.active && next.snapshot?.calendarDate === calendarDate()) {
            next.lastScheduleCheck = Date.now();
          }
          await this.persist(next, stagedPublications);
          await this.deliver(next, result, region);
        }
      } catch (error) {
        result.status = error instanceof PayloadError ? error.status : 'storage_error';
        result.errors.push(error instanceof Error ? error.message : String(error));
      }
      return Response.json(result);
    });
  }

  private acceptSnapshot(
    next: MonitorState,
    stored: MonitorState,
    snapshot: ScheduleSnapshot,
    result: MonitoringReport,
    region: RegionId,
  ): AnyCompactSnapshot | undefined {
    const regionConfig = getRegionConfig(region);
    result.dtekUpdateStr = snapshot.updateStr;
    const initialized = Object.keys(stored.groups).length > 0 || stored.snapshot !== undefined;
    const today = snapshot.days[0].calendarDate;
    const fingerprint = JSON.stringify(snapshot.days.map(day =>
      [day.calendarDate, day.groups.map(group => [group.group, group.hash])]));
    const latestTodayVersion = Math.max(
      stored.snapshot?.calendarDate === today ? stored.snapshot.version : 0,
      ...Object.values(stored.groups).filter(group => group.calendarDate === today).map(group => group.version), 0);
    if ((stored.snapshot && stored.snapshot.calendarDate > today) ||
        (latestTodayVersion > 0 && snapshot.updateAt < latestTodayVersion)) {
      result.checkedGroups = snapshot.days.reduce((sum, day) => sum + day.groups.length, 0);
      throw new PayloadError('Older schedule snapshot ignored', 'stale_snapshot');
    }
    if (stored.snapshot?.calendarDate === today && stored.snapshot.version === snapshot.updateAt &&
        stored.snapshot.fingerprint !== fingerprint) {
      throw new PayloadError('Different snapshots have the same DTEK update time', 'conflicting_version');
    }
    const alertedGroups: string[] = [];
    for (const day of snapshot.days) {
      this.acceptDay(next, day, snapshot, result, initialized, region, alertedGroups);
    }
    if (result.errors.length) throw new PayloadError(result.errors.join('; '), 'conflicting_version');
    if (!snapshot.days.some(day => day.dayType === 'tomorrow')) {
      for (const key of Object.keys(next.groups)) {
        if (key.startsWith('state_tomorrow_')) delete next.groups[key];
      }
    }
    next.snapshot = { calendarDate: today, version: snapshot.updateAt, fingerprint };
    next.lastScheduleCheck = Date.now();
    if (!stored.publication || stored.snapshot?.calendarDate !== today ||
        stored.snapshot.version !== snapshot.updateAt || stored.snapshot.fingerprint !== fingerprint) {
      const journalId = stored.publication?.journalId ?? crypto.randomUUID();
      const sequence = (stored.publication?.sequence ?? 0) + 1;
      const publication: AnyCompactSnapshot = region === 'kem'
        ? compactSnapshotV2(snapshot, region, journalId, sequence, alertedGroups)
        : compactSnapshot(snapshot, journalId, sequence);
      if (publication.v === 1) {
        for (const group of Object.values(next.groups)) {
          const options = group.pending?.options;
          if (options?.sourceVersion === publication.sourceVersion) {
            publication.alerts |= 1 << (ALL_GROUPS.indexOf(options.group) * 2 + (options.dayType === 'tomorrow' ? 1 : 0));
          }
        }
      }
      const snapshotRef: SnapshotReference = { journalId: publication.journalId, sequence: publication.sequence };
      next.publication = publication;
      next.pendingSnapshot = {
        calendarDate: today,
        attempts: 0,
        nextAttemptAt: Date.now(),
        snapshotRef,
        options: {
          topic: regionConfig.snapshotTopic,
          collapseKey: regionConfig.snapshotCollapseKey,
          region,
          group: 'ALL',
          changeType: 'schedule_snapshot',
          title: '',
          body: '',
          snapshotRef,
          eventId: `${regionConfig.eventPrefix}${publication.journalId}:${publication.sequence}`,
        },
      };
      // Store only a journal reference on pending per-group messages to avoid O(N^2) DO state amplification.
      if (regionConfig.legacyGroupFanout) {
        for (const group of Object.values(next.groups)) {
          const pending = group.pending;
          if (pending && pending.options.sourceVersion === publication.sourceVersion && !pending.snapshotRef) {
            pending.snapshotRef = snapshotRef;
          }
        }
      }
      return publication;
    }
    return undefined;
  }

  private async readPublications(url: URL): Promise<Response> {
    const requestedRegion = parseRegionParam(url.searchParams.get('region'));
    const headers = { 'Cache-Control': 'no-store' };
    if (!requestedRegion) return Response.json({ error: 'Invalid region' }, { status: 400, headers });
    return this.state.storage.transaction(async storage => {
      const stored = await storage.get<MonitorState>(STORAGE_KEY);
      const latest = stored?.publication;
      if (latest) validateAnyCompactSnapshot(latest);
      if (url.pathname === '/api/v1/snapshot') {
        return Response.json({
          ...(requestedRegion !== 'krem' ? { region: requestedRegion } : {}),
          snapshot: latest ?? null,
          lastCheckedAt: stored?.lastScheduleCheck ?? null,
          emergency: stored?.emergency ?? null,
        }, { status: latest ? 200 : 503, headers });
      }
      const rawAfter = url.searchParams.get('after') ?? '0';
      const rawLimit = url.searchParams.get('limit') ?? '32';
      if (!/^\d{1,16}$/.test(rawAfter) || !/^\d{1,3}$/.test(rawLimit) ||
          !Number.isSafeInteger(Number(rawAfter)) || Number(rawLimit) < 1 || Number(rawLimit) > 64) {
        return Response.json({ error: 'Invalid pagination' }, { status: 400, headers });
      }
      const after = Number(rawAfter), limit = Number(rawLimit);
      const oldest = Math.max(1, (latest?.sequence ?? 0) - JOURNAL_LIMIT + 1);
      const reset = after > (latest?.sequence ?? 0) ||
        (url.searchParams.has('journalId') && url.searchParams.get('journalId') !== latest?.journalId);
      const gap = reset || (after !== 0 && after < oldest - 1) || (after === 0 && oldest > 1);
      const start = reset ? oldest : Math.max(oldest, after + 1);
      const entries = latest ? await storage.list<AnyCompactSnapshot>({
        prefix: 'publication:', start: publicationKey(start), limit: limit + 1,
      }) : new Map<string, AnyCompactSnapshot>();
      const publications = [...entries.values()].slice(0, limit);
      return Response.json({
        ...(requestedRegion !== 'krem' ? { region: requestedRegion } : {}),
        journalId: latest?.journalId ?? null,
        publications,
        gap,
        reset,
        oldestSequence: latest ? oldest : 0,
        latestSequence: latest?.sequence ?? 0,
        nextAfter: publications.at(-1)?.sequence ?? (reset ? 0 : after),
        hasMore: entries.size > limit,
      }, { headers });
    });
  }

  private async load(region: RegionId): Promise<MonitorState> {
    const stored = await this.state.storage.get<MonitorState>(STORAGE_KEY);
    if (stored) {
      if (stored.schemaVersion !== 1 || !stored.groups || typeof stored.groups !== 'object') {
        throw new Error('Unsupported or corrupt monitor state');
      }
      const effectiveRegion: RegionId = isValidRegionId(stored.region) ? stored.region : region;
      if (stored.publication) validateAnyCompactSnapshot(stored.publication);
      if (stored.snapshot && (!Number.isSafeInteger(stored.snapshot.version) || stored.snapshot.version < 0 ||
          !/^\d{4}-\d{2}-\d{2}$/.test(stored.snapshot.calendarDate) || typeof stored.snapshot.fingerprint !== 'string')) {
        throw new Error('Corrupt snapshot metadata');
      }
      for (const [key, group] of Object.entries(stored.groups)) {
        const bareGroup = key.replace(/^state_(tomorrow_)?/, '');
        const keyValid = key.startsWith('state_') && (effectiveRegion === 'kem'
          ? isValidGroupId(bareGroup)
          : ALL_GROUPS.some(g => key === keyFor(g, 'today') || key === keyFor(g, 'tomorrow')));
        if (!keyValid ||
            !group || !/^\d+$/.test(group.dateKey) || !/^\d{4}-\d{2}-\d{2}$/.test(group.calendarDate) ||
            !/^[0-4]{24}$/.test(group.todayHash) || !Number.isSafeInteger(group.version) || group.version < 0 ||
            !Number.isFinite(group.outageMinutes) || group.outageMinutes < 0 || group.outageMinutes > 1440 ||
            typeof group.source !== 'string' || typeof group.dtekUpdateStr !== 'string' ||
            typeof group.updatedAt !== 'string' ||
            (group.deliveryFailed !== undefined && typeof group.deliveryFailed !== 'boolean')) throw new Error('Corrupt group state');
        if (group.pending && (!Number.isSafeInteger(group.pending.attempts) || group.pending.attempts < 0 ||
            !Number.isFinite(group.pending.nextAttemptAt) || !group.pending.options ||
            !['today', 'tomorrow'].includes(group.pending.options.dayType ?? '') ||
            group.pending.calendarDate !== group.calendarDate || group.pending.options.scheduleHash !== group.todayHash ||
            group.pending.options.group !== bareGroup ||
            typeof group.pending.options.eventId !== 'string')) throw new Error('Corrupt notification outbox');
      }
      const emergency = stored.emergency;
      if (emergency && (typeof emergency.active !== 'boolean' ||
          (emergency.isPossible !== undefined && (typeof emergency.isPossible !== 'boolean' || (emergency.isPossible && !emergency.active))) ||
          (emergency.noticeText !== undefined && typeof emergency.noticeText !== 'string') ||
          (emergency.scope !== undefined && (!emergency.active || !['global', 'raions', 'oblast_partial'].includes(emergency.scope))) ||
          (emergency.affectedRaions !== undefined && (!emergency.active || normalizeRaionList(emergency.affectedRaions) === undefined)) ||
          (emergency.sourceTrust !== undefined && !['direct', 'mirror'].includes(emergency.sourceTrust)) ||
          (emergency.directSeenAt !== undefined && (!Number.isSafeInteger(emergency.directSeenAt) || emergency.directSeenAt <= 0 || emergency.directSeenAt > emergency.seenAt)) ||
          ![emergency.observedAt, emergency.changedAt, emergency.seenAt].every(value => Number.isSafeInteger(value) && value > 0) ||
          emergency.changedAt > emergency.observedAt || emergency.observedAt > emergency.seenAt ||
          (emergency.cancellationSince !== undefined && (!Number.isSafeInteger(emergency.cancellationSince) ||
            !emergency.active || emergency.cancellationSince < emergency.observedAt || emergency.cancellationSince > emergency.seenAt)))) {
        throw new Error('Corrupt emergency state');
      }
      const pending = stored.pendingEmergency;
      const expectedEmergencyTopic = getRegionConfig(effectiveRegion).emergencyTopic;
      if (pending && (!emergency || pending.options?.changeType !== 'emergency_alert' ||
          pending.options.topic !== expectedEmergencyTopic || typeof pending.options.isEmergency !== 'boolean' ||
          !Number.isSafeInteger(pending.options.observedAt) || !Number.isSafeInteger(pending.options.expiresAt) ||
          pending.options.observedAt! <= 0 || pending.options.expiresAt! <= pending.options.observedAt! ||
          pending.options.expiresAt! - pending.options.observedAt! > EMERGENCY_MAX_AGE ||
          !Number.isSafeInteger(pending.attempts) || pending.attempts < 0 || !Number.isFinite(pending.nextAttemptAt) ||
          typeof pending.options.eventId !== 'string')) {
        // Pre-upgrade outboxes had no trustworthy observation time or expiry.
        delete stored.pendingEmergency;
        console.warn('Discarded unverifiable legacy emergency outbox');
      }
      return stored;
    }
    const groups: Record<string, GroupState> = {};
    if (getRegionConfig(region).legacyKvImport) {
      // Import KV once for KREM; never write it again, eliminating competing KV writers.
      await Promise.all(['today', 'tomorrow'].flatMap(dayType => ALL_GROUPS.map(async group => {
        const key = keyFor(group, dayType);
        const raw = await this.env.SCHEDULE_KV.get(key);
        if (!raw) return;
        let legacy: Record<string, unknown>;
        try { legacy = JSON.parse(raw); } catch { return; }
        if (!legacy || typeof legacy !== 'object' || !/^\d+$/.test(String(legacy.dateKey)) ||
            !/^[0-4]{24}$/.test(String(legacy.todayHash)) ||
            typeof legacy.outageMinutes !== 'number' || legacy.outageMinutes < 0 || legacy.outageMinutes > 1440) return;
        const stamp = Number(legacy.dateKey) * 1000;
        if (!Number.isFinite(stamp) || Math.abs(stamp - Date.now()) > 7 * 86_400_000) return;
        let version = 0;
        const update = typeof legacy.dtekUpdateStr === 'string' ? legacy.dtekUpdateStr : '';
        try { version = parseUpdateTime(update); } catch { /* old deployments had no source timestamp */ }
        groups[key] = { dateKey: String(legacy.dateKey), calendarDate: calendarDate(stamp),
          todayHash: String(legacy.todayHash), outageMinutes: legacy.outageMinutes, version,
          dtekUpdateStr: update, source: 'legacy_kv', updatedAt: String(legacy.updatedAt ?? '') };
      })));
    }
    return { schemaVersion: 1, region, groups };
  }

  private acceptDay(
    stored: MonitorState,
    day: ScheduleDay,
    snapshot: ScheduleSnapshot,
    result: MonitoringReport,
    initialized: boolean,
    region: RegionId,
    alertedGroups: string[],
  ): void {
    const regionConfig = getRegionConfig(region);
    for (const schedule of day.groups) {
      const { group, hash, outageMinutes } = schedule;
      const key = keyFor(group, day.dayType);
      const direct = stored.groups[key];
      const rollover = day.dayType === 'today' ? stored.groups[keyFor(group, 'tomorrow')] : undefined;
      const previous = rollover?.calendarDate === day.calendarDate &&
        (direct?.calendarDate !== day.calendarDate || rollover.version > direct.version) ? rollover : direct;
      result.checkedGroups++;
      if (previous && (previous.calendarDate > day.calendarDate ||
          (previous.calendarDate === day.calendarDate && previous.version > snapshot.updateAt))) {
        result.suppressedFlaps.push(`${group} (${day.dayType}): older DTEK version ignored`);
        continue;
      }
      const sameDay = previous?.calendarDate === day.calendarDate;
      if (sameDay && previous.version === snapshot.updateAt && previous.todayHash !== hash) {
        result.errors.push(`${group} (${day.dayType}): different schedules have the same DTEK update time`);
        continue;
      }
      const changed = previous !== undefined ? (sameDay ? previous.todayHash !== hash : day.dayType === 'tomorrow')
        : initialized && day.dayType === 'tomorrow';
      const next: GroupState = { dateKey: day.dateKey, calendarDate: day.calendarDate, todayHash: hash,
        outageMinutes, version: snapshot.updateAt, source: result.source, dtekUpdateStr: snapshot.updateStr,
        updatedAt: result.timestamp, lastNotifiedAt: sameDay ? previous?.lastNotifiedAt : undefined,
        deliveryFailed: sameDay ? previous?.deliveryFailed : undefined,
        pending: sameDay && previous === direct && previous?.todayHash === hash ? previous.pending : undefined };
      if (changed) {
        const published = !sameDay;
        const label = `${group} (${day.dayType}${published ? ' published' : ''})`;
        result.changesDetected.push(label);
        alertedGroups.push(group);
        if (regionConfig.legacyGroupFanout) {
          result.notificationsPlanned.push(label);
          const formatted = formatScheduleNotification({
            group,
            dayType: day.dayType,
            currentHash: hash,
            previousHash: published ? undefined : previous?.todayHash,
            published,
            recoveryFallback: !published && Boolean(previous?.pending || previous?.deliveryFailed),
          });
          const options: FcmMessageOptions = {
            topic: groupToTopic(group, day.dayType, false, region),
            region,
            group,
            dayType: day.dayType,
            title: formatted.title,
            body: formatted.body,
            changeType: published ? 'tomorrow_published' : day.dayType === 'tomorrow' ? 'tomorrow_schedule_updated' : 'schedule_updated',
            scheduleHash: hash,
            outageMinutes,
            eventId: `${regionConfig.eventPrefix}${group}:${day.calendarDate}:${snapshot.updateAt}:${hash}`,
            targetDate: day.calendarDate,
            sourceVersion: snapshot.updateAt,
          };
          next.pending = { options, calendarDate: day.calendarDate, attempts: 0, nextAttemptAt: Date.now() };
        }
      }
      stored.groups[key] = next;
    }
  }

  private async persist(stored: MonitorState, stagedPublications: AnyCompactSnapshot[] = []): Promise<void> {
    const pending = [
      ...(stored.pendingSnapshot ? [stored.pendingSnapshot.nextAttemptAt] : []),
      ...Object.values(stored.groups).flatMap(g => g.pending ? [g.pending.nextAttemptAt] : []),
      ...(stored.pendingEmergency ? [Math.min(stored.pendingEmergency.nextAttemptAt,
        stored.pendingEmergency.options.expiresAt!)] : []),
    ];
    await this.state.storage.transaction(async transaction => {
      await transaction.put(STORAGE_KEY, stored);
      for (const publication of stagedPublications) {
        const key = publicationKey(publication.sequence);
        if (!await transaction.get(key)) await transaction.put(key, publication);
        if (publication.sequence > JOURNAL_LIMIT) {
          await transaction.delete(publicationKey(publication.sequence - JOURNAL_LIMIT));
        }
      }
      if (stored.publication && stagedPublications.length === 0) {
        const key = publicationKey(stored.publication.sequence);
        if (!await transaction.get(key)) await transaction.put(key, stored.publication);
        if (stored.publication.sequence > JOURNAL_LIMIT) {
          await transaction.delete(publicationKey(stored.publication.sequence - JOURNAL_LIMIT));
        }
      }
      if (pending.length > 0) await transaction.setAlarm(Math.max(Date.now() + 1000, Math.min(...pending)));
      else await transaction.deleteAlarm();
    });
  }

  private async deliverSnapshot(stored: MonitorState, result: MonitoringReport, region: RegionId): Promise<void> {
    const account = getServiceAccount(this.env.FIREBASE_SERVICE_ACCOUNT);
    if (stored.pendingSnapshot && stored.pendingSnapshot.nextAttemptAt <= Date.now()) {
      const message = stored.pendingSnapshot;
      const snapshot = region === 'kem'
        ? undefined
        : await this.resolveStoredSnapshot(message.snapshotRef, stored.publication);
      const sendOptions: FcmMessageOptions = {
        ...message.options,
        region,
        ...(message.snapshotRef ? { snapshotRef: message.snapshotRef } : {}),
        ...(snapshot ? { snapshot } : {}),
      };
      const outcome = account ? await sendFcmTopicNotification(account, sendOptions)
        : { success: false, error: 'FIREBASE_SERVICE_ACCOUNT is missing or invalid' };
      if (outcome.success || outcome.retryable === false) {
        if (outcome.success && region === 'kem') {
          result.notificationsSent.push(`SNAPSHOT -> ${message.options.topic} (${outcome.messageId})`);
        }
        delete stored.pendingSnapshot;
        if (!outcome.success) {
          result.errors.push(`snapshot: ${outcome.error}`);
          result.status = 'delivery_failed';
        }
      } else {
        message.nextAttemptAt = Date.now() + retryDelay(++message.attempts);
        result.errors.push(`snapshot: ${outcome.error}`);
      }
    }
  }

  private async deliver(stored: MonitorState, result: MonitoringReport, region: RegionId): Promise<void> {
    const account = getServiceAccount(this.env.FIREBASE_SERVICE_ACCOUNT);
    // Synchronization must not add a network timeout before urgent alerts.
    const snapshotDelivery = this.deliverSnapshot(stored, result, region);
    if (stored.pendingEmergency && (stored.pendingEmergency.options.expiresAt! <= Date.now() ||
        stored.pendingEmergency.options.isEmergency !== stored.emergency?.active ||
        (stored.pendingEmergency.options.isPossible ?? false) !== (stored.emergency?.isPossible ?? false) ||
        stored.pendingEmergency.options.scope !== stored.emergency?.scope ||
        (stored.pendingEmergency.options.affectedRaions ?? []).join(',') !== (stored.emergency?.affectedRaions ?? []).join(',') ||
        Date.now() - (stored.emergency?.observedAt ?? 0) > EMERGENCY_MAX_AGE)) {
      delete stored.pendingEmergency;
    }
    if (stored.pendingEmergency && stored.pendingEmergency.nextAttemptAt <= Date.now()) {
      const outcome = account ? await sendFcmTopicNotification(account, stored.pendingEmergency.options)
        : { success: false, error: 'FIREBASE_SERVICE_ACCOUNT is missing or invalid' };
      if (outcome.success) {
        result.notificationsSent.push(`EMERGENCY -> ${stored.pendingEmergency.options.topic} (${outcome.messageId})`);
        delete stored.pendingEmergency;
      } else {
        result.errors.push(`EMERGENCY: ${outcome.error}`);
        if (outcome.retryable === false) {
          delete stored.pendingEmergency;
          result.status = 'delivery_failed';
        } else {
          stored.pendingEmergency.attempts++;
          stored.pendingEmergency.nextAttemptAt = Date.now() + retryDelay(stored.pendingEmergency.attempts);
        }
      }
    }
    if (getRegionConfig(region).legacyGroupFanout) {
      const pending = Object.entries(stored.groups).filter(([, g]) => g.pending);
      for (let start = 0; start < pending.length; start += 4) {
        await Promise.all(pending.slice(start, start + 4).map(async ([, group]) => {
          const message = group.pending!;
          const today = calendarDate();
          const expected = message.options.dayType === 'tomorrow' ? nextCalendarDate(today) : today;
          if (message.calendarDate !== expected) { delete group.pending; return; }
          if (message.nextAttemptAt > Date.now()) return;
          const snapshot = await this.resolveStoredSnapshot(message.snapshotRef, stored.publication);
          const sendOptions: FcmMessageOptions = {
            ...message.options,
            region,
            ...(snapshot ? { snapshot } : {}),
          };
          const outcome = account ? await sendFcmTopicNotification(account, sendOptions)
            : { success: false, error: 'FIREBASE_SERVICE_ACCOUNT is missing or invalid' };
          if ('deliveredModes' in outcome && outcome.deliveredModes) {
            message.options.deliveredModes = outcome.deliveredModes;
          }
          if (outcome.success) {
            result.notificationsSent.push(`${message.options.group} -> ${message.options.topic} (${outcome.messageId})`);
            group.lastNotifiedAt = new Date().toISOString();
            delete group.deliveryFailed;
            delete group.pending;
          } else {
            result.errors.push(`${message.options.group}: ${outcome.error}`);
            if (outcome.retryable === false) {
              delete group.pending;
              group.deliveryFailed = true;
              result.status = 'delivery_failed';
            } else {
              message.attempts++;
              message.nextAttemptAt = Date.now() + retryDelay(message.attempts);
            }
          }
        }));
      }
    }
    await snapshotDelivery;
    await this.persist(stored);
    if (Object.values(stored.groups).some(g => g.pending) || stored.pendingEmergency || stored.pendingSnapshot) result.status = 'delivery_pending';
  }

  async alarm(): Promise<void> {
    await this.enqueue(async () => {
      const existing = await this.state.storage.get<MonitorState>(STORAGE_KEY);
      const region: RegionId = isValidRegionId(existing?.region) ? existing.region : 'krem';
      const stored = await this.load(region);
      await this.deliver(stored, report('retry_alarm', false, region), region);
    });
  }
}
