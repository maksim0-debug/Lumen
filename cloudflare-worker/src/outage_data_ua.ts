import { EMERGENCY_MAX_AGE, parseEmergencyAttentionText, type EmergencyObservation } from './emergency';
import { getRegionConfig, type RegionId } from './region';
import {
  parseFactObject,
  PayloadError,
  readLimitedBody,
  type ScheduleSnapshot,
} from './schedule';

export const MAX_OUTAGE_DATA_UA_BYTES = 1024 * 1024;
const MAX_LAST_UPDATED_FUTURE_MS = 5 * 60_000;
const MAX_LAST_UPDATED_AGE_MS = 36 * 3600_000;

export interface OutageDataUaParseResult {
  snapshot: ScheduleSnapshot;
  emergency?: EmergencyObservation;
  warnings: string[];
  sourceUrl?: string;
}

function isObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function parseLastUpdatedMs(payload: Record<string, unknown>, now: number): number | undefined {
  const raw = typeof payload.lastUpdated === 'string' && payload.lastUpdated.trim()
    ? payload.lastUpdated.trim()
    : (isObject(payload.lastUpdateStatus) && typeof payload.lastUpdateStatus.at === 'string'
        ? payload.lastUpdateStatus.at.trim()
        : '');
  if (!raw) {
    throw new PayloadError('Missing outage-data-ua lastUpdated timestamp', 'invalid_schedule');
  }
  const parsed = Date.parse(raw);
  if (!Number.isFinite(parsed) || parsed <= 0) {
    throw new PayloadError('Invalid outage-data-ua lastUpdated timestamp', 'invalid_schedule');
  }
  if (parsed > now + MAX_LAST_UPDATED_FUTURE_MS) {
    throw new PayloadError('outage-data-ua lastUpdated timestamp is in the future', 'invalid_schedule');
  }
  if (now - parsed > MAX_LAST_UPDATED_AGE_MS) {
    throw new PayloadError('outage-data-ua lastUpdated timestamp is too old', 'stale_snapshot');
  }
  return Math.floor(parsed);
}

function isTransportError(error: unknown): boolean {
  if (!(error instanceof Error)) return false;
  if (error instanceof PayloadError) return false;
  return error.name === 'AbortError' || error.name === 'TimeoutError' || error.name === 'TypeError';
}

/**
 * Validates and converts a JSON file published by `uapowerguardkit/outage-data-ua`
 * (or compatible mirrors such as `osinniy/outage-data-ua-clean`) into a canonical
 * Lumen [ScheduleSnapshot] and [EmergencyObservation].
 *
 * Note: `uapowerguardkit/outage-data-ua` only commits when schedule/attention
 * content changes, so `lastUpdated` can legitimately be hours old during quiet
 * periods while `fact.today` is still current. However, `emergency.observedAt`
 * is strictly clamped to `min(cdnObservedAt, lastUpdated)` so stale attention
 * banners never bypass `EMERGENCY_MAX_AGE` (15 minutes).
 */
export function parseOutageDataUaPayload(
  payload: unknown,
  region: RegionId = 'krem',
  now = Date.now(),
  cdnObservedAt = now,
): OutageDataUaParseResult {
  if (!isObject(payload)) {
    throw new PayloadError('outage-data-ua payload must be a JSON object', 'invalid_schedule');
  }
  const regionConfig = getRegionConfig(region);
  const expectedRegionId = regionConfig.outageDataUaRegionId;
  if (expectedRegionId && payload.regionId !== expectedRegionId) {
    throw new PayloadError(
      `outage-data-ua region mismatch (expected ${expectedRegionId})`,
      'invalid_schedule',
    );
  }
  const warnings: string[] = [];
  if (isObject(payload.lastUpdateStatus) && payload.lastUpdateStatus.ok === false) {
    throw new PayloadError(
      `outage-data-ua upstream parse not ok (code: ${String(payload.lastUpdateStatus.code ?? 'unknown')})`,
      'upstream_not_ok',
    );
  }
  const lastUpdatedMs = parseLastUpdatedMs(payload, now)!;
  const snapshot = parseFactObject(payload.fact, region, now);

  // Clamp emergency observation time to actual payload commit/scrape time so
  // an unchanged/frozen repo never re-stamps an old notice as "observed now".
  const emergencyObservedAt = Math.floor(Math.min(cdnObservedAt, lastUpdatedMs));
  let emergency: EmergencyObservation | undefined;
  if (now - emergencyObservedAt <= EMERGENCY_MAX_AGE) {
    const rawAttention = payload.attention;
    if (rawAttention === null || rawAttention === undefined) {
      emergency = parseEmergencyAttentionText(null, emergencyObservedAt, region, 'mirror');
    } else if (isObject(rawAttention)) {
      const text = typeof rawAttention.text === 'string' ? rawAttention.text : null;
      emergency = parseEmergencyAttentionText(text, emergencyObservedAt, region, 'mirror');
    } else if (typeof rawAttention === 'string') {
      emergency = parseEmergencyAttentionText(rawAttention, emergencyObservedAt, region, 'mirror');
    } else {
      warnings.push('Ignored malformed attention block in outage-data-ua payload');
    }
  }

  return { snapshot, emergency, warnings };
}

/**
 * Fetches `outage-data-ua` JSON for [region], cascading through configured
 * mirrors (primary `uapowerguardkit/outage-data-ua`, backup `osinniy/outage-data-ua-clean`).
 */
export async function fetchOutageDataUa(
  region: RegionId = 'krem',
  fetchImpl: typeof fetch = fetch,
  urls: readonly string[] = getRegionConfig(region).outageDataUaUrls ?? [],
): Promise<OutageDataUaParseResult> {
  if (urls.length === 0) {
    throw new PayloadError(`No outage-data-ua URLs configured for region ${region}`, 'invalid_region');
  }
  const failures: string[] = [];
  let lastError: unknown;

  for (let index = 0; index < urls.length; index++) {
    const url = urls[index];
    try {
      const startedAt = Date.now();
      const response = await fetchImpl(url, {
        signal: AbortSignal.timeout(12_000),
        headers: {
          Accept: 'application/json',
          'Cache-Control': 'no-cache',
        },
      });
      if (!response.ok) {
        await response.body?.cancel().catch(() => undefined);
        throw new Error(`HTTP ${response.status}`);
      }
      const body = await readLimitedBody(response.body, MAX_OUTAGE_DATA_UA_BYTES);
      let parsed: unknown;
      try {
        parsed = JSON.parse(body);
      } catch {
        throw new PayloadError('outage-data-ua response is not valid JSON', 'invalid_schedule');
      }
      const dateHeader = Date.parse(response.headers.get('Date') ?? '');
      const ageHeader = Number(response.headers.get('Age') ?? 0);
      const cdnObservedAt = Math.floor(Math.min(
        startedAt - (Number.isFinite(ageHeader) && ageHeader >= 0 ? ageHeader * 1000 : 0),
        Number.isFinite(dateHeader) ? dateHeader : startedAt,
      ));
      const result = parseOutageDataUaPayload(parsed, region, startedAt, cdnObservedAt);
      if (index > 0) {
        result.warnings.push(`Primary outage-data-ua source failed (${failures.join('; ')}); used mirror`);
      }
      return { ...result, sourceUrl: url };
    } catch (error) {
      lastError = error;
      const message = error instanceof Error ? error.message : String(error);
      failures.push(`source[${index}]: ${message}`);
      // Avoid waiting double full timeouts when consecutive mirrors share the
      // same host (e.g. raw.githubusercontent.com) and failed at transport level.
      if (isTransportError(error) && index + 1 < urls.length) {
        try {
          if (new URL(url).host === new URL(urls[index + 1]).host) {
            failures.push(`source[${index + 1}]: skipped (same host transport error)`);
            break;
          }
        } catch {
          // Ignore malformed URL host comparison and continue fallback.
        }
      }
    }
  }

  const summary = `All outage-data-ua sources failed for ${region}: ${failures.join('; ')}`;
  if (lastError instanceof PayloadError) {
    throw new PayloadError(summary, lastError.status);
  }
  throw new Error(summary);
}
