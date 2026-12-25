import { parse, type DefaultTreeAdapterTypes } from 'parse5';
import type { RegionId } from './region';

export const EMERGENCY_TOPIC = 'emergency_alerts';
export const EMERGENCY_MAX_AGE = 15 * 60_000;
const CONFIRMATION_DELAY = 30_000;
const CONFIRMATION_WINDOW = 20 * 60_000;
type Node = DefaultTreeAdapterTypes.Node;
const IGNORED_ELEMENTS = new Set(['script', 'style', 'template', 'noscript']);

export const KYIV_OBLAST_RAIONS = [
  'bila_tserkva',
  'boryspil',
  'brovary',
  'bucha',
  'vyshhorod',
  'obukhiv',
  'fastiv',
] as const;
export type KyivOblastRaionId = (typeof KYIV_OBLAST_RAIONS)[number];
export type EmergencyScope = 'global' | 'raions' | 'oblast_partial';
export type EmergencySourceTrust = 'direct' | 'mirror';

const VALID_RAIONS = new Set<string>(KYIV_OBLAST_RAIONS);
const VALID_SCOPES = new Set<string>(['global', 'raions', 'oblast_partial']);
const VALID_SOURCE_TRUST = new Set<string>(['direct', 'mirror']);

const RAION_SHORT_NAMES: Record<KyivOblastRaionId, string> = {
  bila_tserkva: 'Білоцерківський р-н',
  boryspil: 'Бориспільський р-н',
  brovary: 'Броварський р-н',
  bucha: 'Бучанський р-н',
  vyshhorod: 'Вишгородський р-н',
  obukhiv: 'Обухівський р-н',
  fastiv: 'Фастівський р-н',
};

export interface EmergencyObservation {
  active: boolean;
  observedAt: number;
  confirmed?: boolean;
  isPossible?: boolean;
  noticeText?: string;
  scope?: EmergencyScope;
  affectedRaions?: KyivOblastRaionId[];
  sourceTrust?: EmergencySourceTrust;
}
export interface EmergencyState extends EmergencyObservation {
  changedAt: number;
  seenAt: number;
  cancellationSince?: number;
  directSeenAt?: number;
}

export function normalizeRaionList(raw: unknown): KyivOblastRaionId[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const set = new Set<KyivOblastRaionId>();
  for (const item of raw) {
    if (typeof item !== 'string' || !VALID_RAIONS.has(item)) return undefined;
    set.add(item as KyivOblastRaionId);
  }
  return KYIV_OBLAST_RAIONS.filter(r => set.has(r));
}

export function formatRaionShortList(raions: readonly KyivOblastRaionId[] | undefined): string {
  if (!raions?.length) return '';
  const ordered = KYIV_OBLAST_RAIONS.filter(r => raions.includes(r));
  if (ordered.length === 1) return RAION_SHORT_NAMES[ordered[0]];
  if (ordered.length === 2) {
    return `${RAION_SHORT_NAMES[ordered[0]].replace(' р-н', '')} та ${RAION_SHORT_NAMES[ordered[1]].replace(' р-н', '')} р-ни`;
  }
  if (ordered.length === 3) {
    return `${RAION_SHORT_NAMES[ordered[0]].replace(' р-н', '')}, ${RAION_SHORT_NAMES[ordered[1]].replace(' р-н', '')} та ${RAION_SHORT_NAMES[ordered[2]].replace(' р-н', '')} р-ни`;
  }
  return `${ordered.length} райони області`;
}

function sameRaions(
  a: readonly KyivOblastRaionId[] | undefined,
  b: readonly KyivOblastRaionId[] | undefined,
): boolean {
  const listA = a ?? [];
  const listB = b ?? [];
  return listA.length === listB.length && listA.every((v, i) => v === listB[i]);
}

function children(node: Node): Node[] { return 'childNodes' in node ? node.childNodes : []; }
function text(node: Node): string {
  if ('value' in node) return node.value;
  if ('tagName' in node && (IGNORED_ELEMENTS.has(node.tagName) || ['button', 'svg'].includes(node.tagName))) return '';
  const content = children(node).map(text).join('');
  return 'tagName' in node && ['p', 'div', 'br', 'li', 'h2', 'h3', 'h4', 'h5', 'h6'].includes(node.tagName) ? `${content}\n` : content;
}
function elements(root: Node): DefaultTreeAdapterTypes.Element[] {
  const result: DefaultTreeAdapterTypes.Element[] = [];
  const pending = [root];
  while (pending.length) {
    const node = pending.pop()!;
    if ('tagName' in node) result.push(node);
    if (!('tagName' in node) || !IGNORED_ELEMENTS.has(node.tagName)) pending.push(...children(node));
  }
  return result;
}
function attribute(node: DefaultTreeAdapterTypes.Element, name: string): string {
  return node.attrs.find(attr => attr.name === name)?.value ?? '';
}

const NUMERIC_DOT = /(?<=\d)\.(?=\d)/g;
const ABBREVIATION_DOT = /(^|[\s(,«"—–-])(м|с|смт|с-ще|вул|пров|просп|пр-т|бульв|б-р|буд|кв)\.(?=\s*[а-яіїєґ0-9])/g;
const EMERGENCY = /(?<![а-яіїєґ])(?:екстрен[а-яіїєґ]*|аварі(?:йн[а-яіїєґ]*(?:-(?:відновлювальн|ремонтн)[а-яіїєґ]*)?|[яюїйє][а-яіїєґ]*))(?:\s+(?:відключен|вимкнен|знеструмлен|робот)[а-яіїєґ]*)?/;
const CANCELLATION_WORDS = /(?:скасован[а-яіїєґ]*|відмінен[а-яіїєґ]*|припинен[а-яіїєґ]*|ліквідован[а-яіїєґ]*|усунут[а-яіїєґ]*|усунен[а-яіїєґ]*|завершен[а-яіїєґ]*|не діють|не застосовуються|не застосовують|не вводяться|не запроваджуються|не введен[а-яіїєґ]*|не запроваджен[а-яіїєґ]*|немає|відсутн[а-яіїєґ]*)/.source;
const CANCELLATION_FILLER = /(?:(?:електроенергії|наслідк[а-яіїєґ]*|повністю|вже|було|були|наразі|більше|(?:в|у|на)\s+(?:(?:електро)?мереж|ліні|підстанці|енергооб['’ʼ]?єкт)[а-яіїєґ]*)\s+)*/.source;
const CANCELLED = new RegExp(`${CANCELLATION_WORDS}\\s+${CANCELLATION_FILLER}${EMERGENCY.source}|${EMERGENCY.source}\\s+${CANCELLATION_FILLER}${CANCELLATION_WORDS}`, 'g');
const HYPOTHETICAL = /(?<![а-яіїєґ])(?:якщо|(?:у|в)\s+(?:разі|випадку)|чи\s+є|уникн|запобіг|не допуст|недопущ|будуть)/;
const STANDARD = /(?:введені|введено|запроваджені|запроваджено|застосовуються|діють)\s+екстрені відключення|екстрені відключення\s+(?:введені|введено|запроваджені|запроваджено|діють|застосовуються)/;
const LOCAL = /район|частин|частков|окрем|громад|населен|вулиц|адрес|локаль/;
const OTHER_RAIONS_CATCHALL = /(?<![а-яіїєґ])(?:(?:в|у|та|і|й)\s+інших\s+(?:район|громад|населен)|решт[іау]\s+(?:област|район)|та\s+інших(?:\s+район)?)/;
const WHOLE = /(?:всій|усій|всю|усю)\s+област|(?:всіх|усіх)\s+(?:район|громад)|(?:всьому|усьому)\s+(?:києв|міст)|по\s+(?:(?:всьому|усьому)\s+)?(?:києву|місту)/;
const UNCERTAIN = /можлив|можуть|може/;
const UNSCHEDULED_OUTAGE = /(?<![а-яіїєґ])(?:знеструмлен[а-яіїєґ]*|без\s+(?:світла|електропостачання|електроенергії)|пошкоджен[а-яіїєґ]*\s+(?:(?:електро)?мереж|ліні|підстанці|енергооб['’ʼ]?єкт)[а-яіїєґ]*)/;
const OUTAGE_RESOLVED = /(?<![а-яіїєґ])(?:(?:відновлен|заживлен|ліквідован|усунут|усунен|скасован|завершен)[оіаей](?![а-яіїєґ])|повернул[иао](?![а-яіїєґ])|немає|відсутн[а-яіїєґ]*|планов[а-яіїєґ]*)/;
const SCHEDULES_SUSPENDED = /(?<![а-яіїєґ])графік[а-яіїєґ]*(?:\s+[а-яіїєґ'’ʼ-]+){0,4}\s+не\s+(?:діють|застосовуються|застосовують|працюють)/;

const NOTICE_RAION_PATTERNS: ReadonlyArray<readonly [RegExp, readonly KyivOblastRaionId[]]> = [
  [/(?<![а-яіїєґ])білоцерківськ[а-яіїєґ]*/, ['bila_tserkva']],
  [/(?<![а-яіїєґ])бориспільськ[а-яіїєґ]*/, ['boryspil']],
  [/(?<![а-яіїєґ])броварськ[а-яіїєґ]*/, ['brovary']],
  [/(?<![а-яіїєґ])бучанськ[а-яіїєґ]*/, ['bucha']],
  [/(?<![а-яіїєґ])вишгородськ[а-яіїєґ]*/, ['vyshhorod']],
  [/(?<![а-яіїєґ])обухівськ[а-яіїєґ]*/, ['obukhiv']],
  [/(?<![а-яіїєґ])фастівськ[а-яіїєґ]*/, ['fastiv']],
];

const VASYLKIV_HROMADA = /(?<![а-яіїєґ])васильківськ[а-яіїєґ]*\s+(?:міськ[а-яіїєґ]*\s+)?громад/g;

const NOTICE_LEGACY_AND_HROMADA_PATTERNS: ReadonlyArray<readonly [RegExp, readonly KyivOblastRaionId[]]> = [
  [/(?<![а-яіїєґ])(?:володарськ|рокитнянськ|сквирськ|ставищенськ|таращанськ|тетіївськ|узинськ|гребінківськ)[а-яіїєґ]*/, ['bila_tserkva']],
  [/(?<![а-яіїєґ])(?:переяслав(?:-хмельницьк|ськ)|яготинськ|вороньківськ|золочівськ|пристоличн)[а-яіїєґ]*/, ['boryspil']],
  [/(?<![а-яіїєґ])(?:баришівськ|згурівськ|березанськ|великодимерськ|калитянськ|зазимськ)[а-яіїєґ]*/, ['brovary']],
  [/(?<![а-яіїєґ])(?:бородянськ|макарівськ|ірпінськ|гостомельськ|вишневськ|білогородськ|борщагівськ|дмитрівськ|коцюбинськ|немішаївськ|пісківськ)[а-яіїєґ]*/, ['bucha']],
  [/(?<![а-яіїєґ])(?:іванківськ|поліськ|димерськ|славутицьк|пірнівськ|петрівськ)[а-яіїєґ]*/, ['vyshhorod']],
  [/(?<![а-яіїєґ])(?:богуславськ|кагарлицьк|миронівськ|ржищівськ|козинськ|феодосіївськ)[а-яіїєґ]*/, ['obukhiv']],
  [/(?<![а-яіїєґ])(?:боярськ|глевахівськ|гатненськ|чабанівськ|бишівськ|кожанськ|калинівськ)[а-яіїєґ]*/, ['fastiv']],
  [/(?<![а-яіїєґ])васильківськ[а-яіїєґ]*/, ['obukhiv', 'fastiv', 'bila_tserkva']],
  [/(?<![а-яіїєґ])києво-св(?:ятошинськ)?[а-яіїєґ]*\.?/, ['bucha', 'fastiv', 'obukhiv']],
];

const NOTICE_CITY_PATTERNS: ReadonlyArray<readonly [RegExp, readonly KyivOblastRaionId[]]> = [
  [/(?<![а-яіїєґ])біл[аіїуо][а-яіїєґ]*\s+церкв[аиіуою](?![а-яіїєґ])/, ['bila_tserkva']],
  [/(?<![а-яіїєґ])(?:сквир[аиіу]|таращ[аіу]|теті[їє]в[аіу]?|узин[аіу]?|володар(?:к[аиу]|ц[і])|рокитн[ео][а-яіїєґ]*|ставищ[еаі]|гребінк[аиіу]|фурс[иах]?)(?![а-яіїєґ])/, ['bila_tserkva']],
  [/(?<![а-яіїєґ])(?:борисп[оі]л[ьяюі]|переяслав[аіу]?(?:-хмельницьк[а-яіїєґ]*)?|яготин[аіу]?)(?![а-яіїєґ])/, ['boryspil']],
  [/(?<![а-яіїєґ])(?:бровар[иіа][а-яіїєґ]*|березан[ьіію]|баришів(?:к[аиу]|ц[і])|згурів(?:к[аиу]|ц[і])|велик[аіїуо][а-яіїєґ]*\s+димер(?:к[аиу]|ц[і]))(?![а-яіїєґ])/, ['brovary']],
  [/(?<![а-яіїєґ])(?:буч[аіу](?![а-яіїєґ])|ірп[еі]н[ьяію]|вишнев[ео][а-яіїєґ]*|гостомел[ьяію]|ворзел[ьяію]|коцюбинськ[ео][а-яіїєґ]*|бородян(?:к[аиу]|ц[і])|макар[оі]в[аіу]?|немішаєв[еаіо]?|пісків(?:к[аиу]|ц[і])|борщагів(?:к[аиу]|ц[і]))(?![а-яіїєґ])/, ['bucha']],
  [/(?<![а-яіїєґ])(?:вишгород[аіу]?|славутич[аіу]?|димер[аіу]?|іванк[оі]в[аіу]?|красятич[аіу]?)(?![а-яіїєґ])/, ['vyshhorod']],
  [/(?<![а-яіїєґ])(?:обух[оі]в[аіу]?|васильк[оі]в[аіу]?|богуслав[аіу]?|кагарлик[аіу]?|миронів(?:к[аиу]|ц[і])|ржищ[еі]в[аіу]?|україн(?:к[аиу]|ц[і])|козин[аіу]?)(?![а-яіїєґ])/, ['obukhiv']],
  [/(?<![а-яіїєґ])(?:фаст[оі]в[аіу]?|бояр(?:к[аиу]|ц[і])|глевах[аиу]|глевас[і]|чабан[иіа][а-яіїєґ]*|гатенськ[а-яіїєґ]*|гатн[ео][а-яіїєґ]*|крюківщин[аиіу]|кожан(?:к[аиу]|ц[і]))(?![а-яіїєґ])/, ['fastiv']],
];

export function extractMentionedRaions(sentence: string): KyivOblastRaionId[] {
  const normalized = sentence.toLowerCase().replace(/i/g, 'і').replace(/[’ʼ`ʹ′]/g, "'").replace(/\s+/g, ' ').trim();
  if (!normalized) return [];
  const found = new Set<KyivOblastRaionId>();
  for (const [pattern, raions] of NOTICE_RAION_PATTERNS) {
    if (pattern.test(normalized)) raions.forEach(r => found.add(r));
  }
  let forLegacy = normalized;
  if (VASYLKIV_HROMADA.test(forLegacy)) {
    found.add('obukhiv');
    forLegacy = forLegacy.replace(VASYLKIV_HROMADA, ' ');
  }
  VASYLKIV_HROMADA.lastIndex = 0;
  for (const [pattern, raions] of NOTICE_LEGACY_AND_HROMADA_PATTERNS) {
    if (pattern.test(forLegacy)) raions.forEach(r => found.add(r));
  }
  for (const [pattern, raions] of NOTICE_CITY_PATTERNS) {
    if (pattern.test(normalized)) raions.forEach(r => found.add(r));
  }
  return KYIV_OBLAST_RAIONS.filter(r => found.has(r));
}

function splitSentences(normalized: string): string[] {
  return normalized
    .replace(NUMERIC_DOT, '/')
    .replace(ABBREVIATION_DOT, '$1$2 ')
    .replace(/\s+/g, ' ')
    .split(/[.!?;]/);
}

function classifyNoticeTexts(
  rawTexts: readonly string[],
  observedAt: number,
  region: RegionId = 'krem',
  sourceTrust?: EmergencySourceTrust,
): { observation?: EmergencyObservation; hadNotices: boolean } {
  const states = new Set<boolean>();
  const texts = new Set<string>();
  const allRaions = new Set<KyivOblastRaionId>();
  let hasGlobal = false;
  let hasUnscopedActive = false;
  let hadNotices = false;

  for (const raw of rawTexts) {
    const source = raw.split('\n').map(line => line.replace(/\s+/g, ' ').trim()).filter(Boolean).join('\n\n');
    if (!source) continue;
    hadNotices = true;
    texts.add(source);
    const normalized = source.toLowerCase().replace(/i/g, 'і').replace(/\s+/g, ' ');
    let hasEmergency = false;
    let hasGlobalEmergency = false;
    let hasUnscheduledOutage = false;
    let hasSchedulesSuspended = false;
    let hasUnscopedEmergency = false;
    let hasUnscopedOutage = false;
    const emergencyRaions = new Set<KyivOblastRaionId>();
    const outageRaions = new Set<KyivOblastRaionId>();

    for (const part of splitSentences(normalized)) {
      const sentence = part.replace(CANCELLED, '');
      if (HYPOTHETICAL.test(sentence)) continue;
      const sentenceRaions = region === 'krem' ? extractMentionedRaions(sentence) : [];

      if (EMERGENCY.test(sentence)) {
        hasEmergency = true;
        const isWholeSentence = WHOLE.test(sentence);
        const isLocalSentence = (LOCAL.test(sentence) || sentenceRaions.length > 0) && !isWholeSentence;
        if (STANDARD.test(sentence) && !UNCERTAIN.test(sentence) && !isLocalSentence) {
          hasGlobalEmergency = true;
        }
        if (region === 'krem') {
          if (isWholeSentence || OTHER_RAIONS_CATCHALL.test(sentence) || sentenceRaions.length === 0) {
            hasUnscopedEmergency = true;
          } else {
            sentenceRaions.forEach(r => emergencyRaions.add(r));
          }
        }
      }
      if (UNSCHEDULED_OUTAGE.test(sentence) && !OUTAGE_RESOLVED.test(sentence)) {
        hasUnscheduledOutage = true;
        if (region === 'krem') {
          if (WHOLE.test(sentence) || OTHER_RAIONS_CATCHALL.test(sentence) || sentenceRaions.length === 0) {
            hasUnscopedOutage = true;
          } else {
            sentenceRaions.forEach(r => outageRaions.add(r));
          }
        }
      }
      if (SCHEDULES_SUSPENDED.test(sentence)) {
        hasSchedulesSuspended = true;
      }
    }

    const activeNotice = hasEmergency || (hasUnscheduledOutage && hasSchedulesSuspended);
    if (activeNotice) {
      states.add(true);
      hasGlobal ||= hasGlobalEmergency;
      if (!hasGlobalEmergency) {
        const noticeRaions = hasEmergency ? emergencyRaions : outageRaions;
        const noticeUnscoped = hasEmergency ? hasUnscopedEmergency : hasUnscopedOutage;
        noticeRaions.forEach(r => allRaions.add(r));
        if (noticeUnscoped || noticeRaions.size === 0) {
          hasUnscopedActive = true;
        }
      }
    } else {
      states.add(false);
    }
  }

  if (states.size === 1) {
    const active = [...states][0];
    const orderedRaions = active ? KYIV_OBLAST_RAIONS.filter(r => allRaions.has(r)) : [];
    let scope: EmergencyScope | undefined;
    if (active) {
      if (hasGlobal) scope = 'global';
      else if (region === 'krem' && !hasUnscopedActive && orderedRaions.length > 0 && orderedRaions.length < KYIV_OBLAST_RAIONS.length) {
        scope = 'raions';
      } else {
        scope = 'oblast_partial';
      }
    }
    return {
      hadNotices,
      observation: {
        active,
        observedAt,
        confirmed: true,
        isPossible: active && !hasGlobal,
        noticeText: [...texts].join('\n\n'),
        ...(scope ? { scope } : {}),
        ...(scope && scope !== 'global' && orderedRaions.length > 0 ? { affectedRaions: orderedRaions } : {}),
        ...(sourceTrust ? { sourceTrust } : {}),
      },
    };
  }
  return { hadNotices };
}

/** Parses plain-text `.m-attention__text` notice from outage-data-ua JSON. */
export function parseEmergencyAttentionText(
  attentionText: string | null | undefined,
  observedAt: number,
  region: RegionId = 'krem',
  sourceTrust: EmergencySourceTrust = 'mirror',
): EmergencyObservation {
  const safeObservedAt = Math.floor(observedAt);
  const trimmed = typeof attentionText === 'string' ? attentionText.trim() : '';
  if (!trimmed) {
    // Absence of `.m-attention__text` in a mirror JSON requires the normal
    // confirmation delay before cancelling an active emergency.
    return {
      active: false,
      observedAt: safeObservedAt,
      confirmed: false,
      sourceTrust,
    };
  }
  const { observation } = classifyNoticeTexts([trimmed], safeObservedAt, region, sourceTrust);
  if (observation) {
    // Mirrors only scrape `/ua/shutdowns` (`.m-attention__text`) and miss
    // homepage `/ua` and `#modal-attention` notices, so an inactive notice
    // (such as the routine maintenance banner) must never cancel immediately.
    if (sourceTrust === 'mirror' && !observation.active) {
      return { ...observation, confirmed: false };
    }
    return observation;
  }
  return {
    active: false,
    observedAt: safeObservedAt,
    confirmed: false,
    noticeText: trimmed,
    sourceTrust,
  };
}

function statusFromNodes(
  html: string,
  nodes: DefaultTreeAdapterTypes.Element[],
  observedAt: number,
  region: RegionId = 'krem',
): EmergencyObservation | undefined {
  if (!html || /_Incapsula_Resource|cf-browser-verification|Just a moment\.\.\./.test(html)) return undefined;
  const notices = nodes.filter(node =>
    attribute(node, 'id') === 'modal-attention' ||
    attribute(node, 'class').split(/\s+/).some(name => ['m-attention', 'modal-attention'].includes(name)));
  const rawTexts = notices.map(notice => text(notice));
  const { observation, hadNotices } = classifyNoticeTexts(rawTexts, observedAt, region);
  if (observation) return observation;
  if (hadNotices || notices.length) return undefined;
  return /<html(?:\s|>)/i.test(html) && /<body(?:\s|>)/i.test(html) &&
    /<\/body\s*>/i.test(html) && /<\/html\s*>/i.test(html) &&
    /DisconSchedule\.fact\s*=/.test(html) ? { active: false, observedAt, confirmed: true } : undefined;
}

export function extractEmergencyStatus(html: string): boolean | null {
  return statusFromNodes(html, elements(parse(html)), 1)?.active ?? null;
}

export function mergeEmergencyObservations(
  primary: EmergencyObservation | undefined,
  secondary: EmergencyObservation | undefined,
): EmergencyObservation | undefined {
  if (primary?.active && !primary.isPossible) return primary;
  if (secondary?.active) {
    if (!primary?.active) return secondary;
    if (primary.isPossible && !secondary.isPossible) return secondary;
    return primary;
  }
  return primary ?? secondary;
}

export function validObservation(value: unknown, now = Date.now()): value is EmergencyObservation {
  if (!value || typeof value !== 'object') return false;
  const observation = value as EmergencyObservation;
  const scopeValid = observation.scope === undefined ||
    (typeof observation.scope === 'string' && VALID_SCOPES.has(observation.scope) && observation.active);
  const raionsValid = observation.affectedRaions === undefined ||
    (observation.active && normalizeRaionList(observation.affectedRaions) !== undefined);
  const trustValid = observation.sourceTrust === undefined ||
    (typeof observation.sourceTrust === 'string' && VALID_SOURCE_TRUST.has(observation.sourceTrust));
  return (observation.confirmed === undefined || typeof observation.confirmed === 'boolean') &&
    (observation.isPossible === undefined || (typeof observation.isPossible === 'boolean' && (!observation.isPossible || observation.active))) &&
    (observation.noticeText === undefined || typeof observation.noticeText === 'string') &&
    scopeValid && raionsValid && trustValid &&
    typeof observation.active === 'boolean' && Number.isSafeInteger(observation.observedAt) &&
    observation.observedAt > 0 && observation.observedAt <= now + 60_000 &&
    now - observation.observedAt <= EMERGENCY_MAX_AGE;
}

/** Canonical bridges explicitly carry their capture time; script-only legacy uploads are unknown. */
export function readEmergencyObservation(html: string, observedAt = Date.now(), region: RegionId = 'krem'): EmergencyObservation | undefined {
  const nodes = elements(parse(html));
  const transports = nodes.filter(node => node.tagName === 'script' && attribute(node, 'id') === 'lumen-emergency');
  if (transports.length) {
    if (transports.length !== 1) return undefined;
    try {
      const value: unknown = JSON.parse(children(transports[0]).map(node => 'value' in node ? node.value : '').join(''));
      if (!value || typeof value !== 'object' || (value as { schemaVersion?: unknown }).schemaVersion !== 1) return undefined;
      return validObservation(value) ? value : undefined;
    } catch { return undefined; }
  }
  const observation = statusFromNodes(html, nodes, observedAt, region);
  return validObservation(observation) ? observation : undefined;
}

function isMirrorDowngradeOfDirect(
  previous: EmergencyState,
  observation: EmergencyObservation,
): boolean {
  if (!previous.active) return false;
  if (!observation.active) return true;
  // Never let a mirror weaken a confirmed global direct emergency to possible/local.
  if (!previous.isPossible && observation.isPossible) return true;
  if (previous.scope === 'global' && observation.scope && observation.scope !== 'global') return true;
  // Never let a mirror drop raions reported by a recent direct observation.
  if (previous.affectedRaions?.length) {
    const incoming = new Set(normalizeRaionList(observation.affectedRaions) ?? []);
    if (observation.scope !== 'global' && previous.affectedRaions.some(r => !incoming.has(r))) {
      return true;
    }
  }
  return false;
}

export function acceptEmergency(previous: EmergencyState | undefined, observation: EmergencyObservation): EmergencyState | undefined {
  if (!validObservation(observation) || (previous && observation.observedAt <= previous.seenAt)) return previous;
  const time = observation.observedAt;
  const previousDirectSeenAt = previous?.directSeenAt ??
    (previous && previous.sourceTrust !== 'mirror' ? previous.seenAt : undefined);

  // Mirror JSON only captures `.m-attention__text` on `/ua/shutdowns` and lags
  // behind direct scrapes. Protect fresh direct active emergencies from being
  // cancelled or weakened by a mirror, while NEVER blocking new `false -> true`
  // alerts or escalations from a newer mirror observation.
  if (observation.sourceTrust === 'mirror' &&
      previous !== undefined &&
      previousDirectSeenAt !== undefined &&
      time - previousDirectSeenAt <= CONFIRMATION_WINDOW &&
      isMirrorDowngradeOfDirect(previous, observation)) {
    return previous;
  }

  if (previous?.active && !observation.active && !observation.confirmed) {
    const first = previous.cancellationSince;
    if (first === undefined || time - first > CONFIRMATION_WINDOW) {
      return {
        ...previous,
        ...(previousDirectSeenAt !== undefined ? { directSeenAt: previousDirectSeenAt } : {}),
        seenAt: time,
        cancellationSince: time,
      };
    }
    if (time - first < CONFIRMATION_DELAY) {
      return {
        ...previous,
        ...(previousDirectSeenAt !== undefined ? { directSeenAt: previousDirectSeenAt } : {}),
        seenAt: time,
      };
    }
  }
  const nextScope = observation.active ? observation.scope : undefined;
  const nextRaions = observation.active ? normalizeRaionList(observation.affectedRaions) : undefined;
  const unchanged = previous?.active === observation.active &&
    (previous?.isPossible ?? false) === (observation.isPossible ?? false) &&
    (!observation.active || (
      previous?.scope === nextScope &&
      sameRaions(previous?.affectedRaions, nextRaions)
    ));
  const nextDirectSeenAt = observation.sourceTrust !== 'mirror'
    ? time
    : previousDirectSeenAt;
  const effectiveSourceTrust: EmergencySourceTrust | undefined =
    observation.sourceTrust === 'mirror' && unchanged && previous?.sourceTrust !== 'mirror'
      ? (previous?.sourceTrust ?? 'direct')
      : observation.sourceTrust;
  return {
    ...observation,
    ...(effectiveSourceTrust !== undefined ? { sourceTrust: effectiveSourceTrust } : {}),
    ...(nextScope ? { scope: nextScope } : {}),
    ...(nextRaions?.length ? { affectedRaions: nextRaions } : {}),
    ...(nextDirectSeenAt !== undefined ? { directSeenAt: nextDirectSeenAt } : {}),
    seenAt: time,
    changedAt: unchanged ? previous!.changedAt : time,
  };
}

export function retryDelay(attempts: number): number {
  return Math.min(15 * 60_000, 30_000 * 2 ** Math.min(attempts - 1, 5));
}
