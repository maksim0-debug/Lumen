export type RegionId = 'krem' | 'kem';

export interface RegionConfig {
  readonly id: RegionId;
  readonly durableObjectName: string;
  readonly displayName: string;
  readonly operatorName: string;
  readonly shortBadge: string;
  readonly dtekUrl: string;
  readonly dtekHomeUrl: string;
  readonly yasnoPlannedUrl?: string;
  readonly outageDataUaRegionId?: string;
  readonly outageDataUaUrls?: readonly string[];
  readonly snapshotTopic: string;
  readonly snapshotCollapseKey: string;
  readonly emergencyTopic: string;
  readonly emergencyCollapseKey: string;
  readonly topicPrefix: string;
  readonly eventPrefix: string;
  readonly snapshotSchemaVersion: 1 | 2;
  readonly legacyKvImport: boolean;
  readonly legacyGroupFanout: boolean;
  readonly maxGroups: number;
}

export const REGION_CONFIGS: Readonly<Record<RegionId, RegionConfig>> = {
  krem: {
    id: 'krem',
    durableObjectName: 'dtek-krem',
    displayName: 'Київська область',
    operatorName: 'ДТЕК Київські регіональні електромережі',
    shortBadge: 'Обл.',
    dtekUrl: 'https://www.dtek-krem.com.ua/ua/shutdowns',
    dtekHomeUrl: 'https://www.dtek-krem.com.ua/ua',
    outageDataUaRegionId: 'kyiv-region',
    outageDataUaUrls: [
      'https://raw.githubusercontent.com/uapowerguardkit/outage-data-ua/main/data/kyiv-region.json',
      'https://raw.githubusercontent.com/osinniy/outage-data-ua-clean/main/data/kyiv-region.json',
    ],
    snapshotTopic: 'lumen_schedules_v1',
    snapshotCollapseKey: 'schedule_snapshot',
    emergencyTopic: 'emergency_alerts',
    emergencyCollapseKey: 'emergency_status',
    topicPrefix: '',
    eventPrefix: '',
    snapshotSchemaVersion: 1,
    legacyKvImport: true,
    legacyGroupFanout: true,
    maxGroups: 12,
  },
  kem: {
    id: 'kem',
    durableObjectName: 'dtek-kem',
    displayName: 'м. Київ',
    operatorName: 'ДТЕК Київські електромережі',
    shortBadge: 'Київ',
    dtekUrl: 'https://www.dtek-kem.com.ua/ua/shutdowns',
    dtekHomeUrl: 'https://www.dtek-kem.com.ua/ua',
    yasnoPlannedUrl: 'https://app.yasno.ua/api/blackout-service/public/shutdowns/regions/25/dsos/902/planned-outages',
    outageDataUaRegionId: 'kyiv',
    outageDataUaUrls: [
      'https://raw.githubusercontent.com/uapowerguardkit/outage-data-ua/main/data/kyiv.json',
      'https://raw.githubusercontent.com/osinniy/outage-data-ua-clean/main/data/kyiv.json',
    ],
    snapshotTopic: 'kem_lumen_schedules_v1',
    snapshotCollapseKey: 'schedule_snapshot_kem',
    emergencyTopic: 'kem_emergency_alerts',
    emergencyCollapseKey: 'emergency_status_kem',
    topicPrefix: 'kem_',
    eventPrefix: 'kem:',
    snapshotSchemaVersion: 2,
    legacyKvImport: false,
    legacyGroupFanout: false,
    maxGroups: 500,
  },
};

export const GROUP_ID_PATTERN = /^GPV([1-9]\d{0,2})\.([1-9]\d?)$/;

export function isValidRegionId(value: unknown): value is RegionId {
  return value === 'krem' || value === 'kem';
}

export function getRegionConfig(region: RegionId = 'krem'): RegionConfig {
  return REGION_CONFIGS[region];
}

export function isValidGroupId(group: string): boolean {
  return GROUP_ID_PATTERN.test(group);
}

export function compareGroupIds(a: string, b: string): number {
  const ma = GROUP_ID_PATTERN.exec(a);
  const mb = GROUP_ID_PATTERN.exec(b);
  if (!ma && !mb) return a.localeCompare(b);
  if (!ma) return 1;
  if (!mb) return -1;
  const majorDiff = Number(ma[1]) - Number(mb[1]);
  if (majorDiff !== 0) return majorDiff;
  return Number(ma[2]) - Number(mb[2]);
}

export function parseRegionParam(raw: string | null | undefined): RegionId | null {
  if (raw == null || raw.trim() === '') return 'krem';
  const normalized = raw.trim().toLowerCase();
  return isValidRegionId(normalized) ? normalized : null;
}

export function normalizeGroupId(raw: string): string {
  const trimmed = raw.trim().toUpperCase();
  if (trimmed.startsWith('GPV')) return trimmed;
  if (/^[1-9]\d{0,2}\.[1-9]\d?$/.test(trimmed)) return `GPV${trimmed}`;
  return trimmed;
}
