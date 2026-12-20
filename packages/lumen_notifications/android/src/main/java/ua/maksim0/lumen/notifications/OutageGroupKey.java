package ua.maksim0.lumen.notifications;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Pure key normalization and collision-free notification/alarm ID partitioning
 * across Kyiv Oblast (DTEK KREM, legacy reserved ranges) and Kyiv city (DTEK KEM).
 *
 * KREM reserved ranges (100% backward compatible):
 * - Reminder alarm IDs:       0 .. 1,199,999    (group * 100,000 + offset, group 0..11)
 * - Schedule info card IDs:   9,000,000 .. 9,000,011
 * - Emergency card IDs:       9,000,012 .. 9,000,013
 * - House card IDs:           9,100,000 .. 9,149,999
 * - Merged reminder card IDs: 9,200,000 .. 9,200,011
 *
 * KEM isolated non-negative ranges:
 * - Schedule info card IDs:   19,000,000 .. 19,019,999 (19,000,000 + slot)
 * - Emergency card IDs:       19,100,000 .. 19,100,001
 * - House card IDs:           19,200,000 .. 19,249,999
 * - Merged reminder card IDs: 19,500,000 .. 19,519,999 (19,500,000 + slot)
 * - Reminder alarm IDs:       20,000,000 .. 2,019,999,999 (20,000,000 + slot * 100,000 + offset)
 */
final class OutageGroupKey {
    static final String REGION_KREM = "krem";
    static final String REGION_KEM = "kem";
    static final String KEM_PREFIX = "kem:";

    static final int KREM_GROUP_COUNT = 12;
    static final int ALARM_STRIDE = 100_000;
    static final int KREM_MERGED_BASE = 9_200_000;
    static final int KREM_SCHEDULE_BASE = 9_000_000;
    static final int KREM_EMERGENCY_ID = 9_000_012;
    static final int KREM_HOUSE_BASE = 9_100_000;
    static final int KREM_HOUSE_END = 9_150_000;

    static final int KEM_SLOT_EXACT_LIMIT = 10_000; // major 1..999, minor 1..10 -> 0..9989
    static final int KEM_SLOT_HASH_BUCKET = 10_000; // minor 11..99 -> 10,000..19,999
    static final int KEM_SLOT_COUNT = 20_000;

    static final int KEM_SCHEDULE_BASE = 19_000_000;
    static final int KEM_EMERGENCY_ID = 19_100_000;
    static final int KEM_HOUSE_BASE = 19_200_000;
    static final int KEM_HOUSE_END = 19_250_000;
    static final int KEM_MERGED_BASE = 19_500_000;
    static final int KEM_ALARM_BASE = 20_000_000;
    static final int KEM_ALARM_MAX_EXCLUSIVE = KEM_ALARM_BASE + KEM_SLOT_COUNT * ALARM_STRIDE; // 2,020,000,000 < Integer.MAX_VALUE

    private static final Pattern BARE_GROUP_PATTERN = Pattern.compile("^GPV([1-9]\\d{0,2})\\.([1-9]\\d?)$");
    private static final Pattern QUALIFIED_GROUP_PATTERN = Pattern.compile("^(?:kem:)?GPV([1-9]\\d{0,2})\\.([1-9]\\d?)$");
    private static final Pattern LEGACY_INDEX_PATTERN = Pattern.compile("^(?:[0-9]|1[01])$");

    private OutageGroupKey() {}

    static boolean isKemPlanId(String planId) {
        return planId != null && planId.startsWith(KEM_PREFIX);
    }

    static boolean isKemAlarmId(int id) {
        return id >= KEM_ALARM_BASE;
    }

    static boolean isValidKremGroup(int group) {
        return group >= 0 && group < KREM_GROUP_COUNT;
    }

    static boolean isValidQualifiedKey(String key) {
        return key != null && QUALIFIED_GROUP_PATTERN.matcher(key).matches();
    }

    static String kremKeyForIndex(int group) {
        if (!isValidKremGroup(group)) throw new IllegalArgumentException("Invalid KREM group index: " + group);
        return "GPV" + (group / 2 + 1) + "." + (group % 2 + 1);
    }

    static int kremIndexForKey(String key) {
        if (key == null) return -1;
        Matcher m = BARE_GROUP_PATTERN.matcher(key);
        if (!m.matches()) return -1;
        int major = Integer.parseInt(m.group(1));
        int minor = Integer.parseInt(m.group(2));
        if (major < 1 || major > 6 || minor < 1 || minor > 2) return -1;
        return (major - 1) * 2 + (minor - 1);
    }

    /**
     * Canonicalizes an optional region and raw groupKey into a storage planId:
     * - KREM legacy groups ("0".."11", or "GPV1.1".."GPV6.2" with region null/"krem") -> "0".."11"
     * - KEM groups ("kem:GPV18.1", or "GPV18.1" with region "kem") -> "kem:GPV18.1"
     */
    static String normalizePlanId(String region, String groupKey, Integer legacyGroup) {
        boolean kemRegion = REGION_KEM.equals(region);
        if (groupKey != null && !groupKey.isEmpty()) {
            if (groupKey.startsWith(KEM_PREFIX)) {
                String bare = groupKey.substring(KEM_PREFIX.length());
                if (!BARE_GROUP_PATTERN.matcher(bare).matches()) {
                    throw new IllegalArgumentException("Invalid KEM groupKey: " + groupKey);
                }
                return KEM_PREFIX + bare;
            }
            if (kemRegion) {
                if (!BARE_GROUP_PATTERN.matcher(groupKey).matches()) {
                    throw new IllegalArgumentException("Invalid KEM groupKey: " + groupKey);
                }
                return KEM_PREFIX + groupKey;
            }
            if (LEGACY_INDEX_PATTERN.matcher(groupKey).matches()) {
                return groupKey;
            }
            int kremIndex = kremIndexForKey(groupKey);
            if (kremIndex >= 0) {
                return String.valueOf(kremIndex);
            }
            throw new IllegalArgumentException("Unsupported KREM groupKey: " + groupKey);
        }
        if (legacyGroup != null) {
            if (kemRegion) {
                throw new IllegalArgumentException("KEM plans require string groupKey");
            }
            if (!isValidKremGroup(legacyGroup)) {
                throw new IllegalArgumentException("Invalid legacy group index: " + legacyGroup);
            }
            return String.valueOf(legacyGroup);
        }
        throw new IllegalArgumentException("Missing group or groupKey");
    }

    static int parseLegacyGroup(String planId) {
        if (planId == null || isKemPlanId(planId)) return -1;
        if (!LEGACY_INDEX_PATTERN.matcher(planId).matches()) return -1;
        return Integer.parseInt(planId);
    }

    static boolean isValidPlanId(String planId) {
        if (planId == null || planId.isEmpty()) return false;
        if (isKemPlanId(planId)) {
            return BARE_GROUP_PATTERN.matcher(planId.substring(KEM_PREFIX.length())).matches();
        }
        return LEGACY_INDEX_PATTERN.matcher(planId).matches();
    }

    /**
     * Deterministic slot in [0, KEM_SLOT_COUNT).
     * Exact injective mapping for major 1..999 and minor 1..10 -> [0, 9989].
     * Deterministic hash bucket [10000, 19999] for minor 11..99.
     */
    static int kemSlot(String kemPlanId) {
        if (!isKemPlanId(kemPlanId)) {
            throw new IllegalArgumentException("Expected KEM planId: " + kemPlanId);
        }
        String bare = kemPlanId.substring(KEM_PREFIX.length());
        Matcher m = BARE_GROUP_PATTERN.matcher(bare);
        if (!m.matches()) {
            throw new IllegalArgumentException("Invalid KEM planId: " + kemPlanId);
        }
        int major = Integer.parseInt(m.group(1));
        int minor = Integer.parseInt(m.group(2));
        if (minor <= 10) {
            return (major - 1) * 10 + (minor - 1);
        }
        return KEM_SLOT_EXACT_LIMIT + Math.floorMod(kemPlanId.hashCode(), KEM_SLOT_HASH_BUCKET);
    }

    static String kemPlanIdFromExactSlot(int slot) {
        if (slot < 0 || slot >= KEM_SLOT_EXACT_LIMIT) return null;
        int major = slot / 10 + 1;
        int minor = slot % 10 + 1;
        if (major > 999 || minor > 10) return null;
        return KEM_PREFIX + "GPV" + major + "." + minor;
    }

    static int kemSlotFromAlarmId(int alarmId) {
        if (alarmId < KEM_ALARM_BASE || alarmId >= KEM_ALARM_MAX_EXCLUSIVE) return -1;
        return (alarmId - KEM_ALARM_BASE) / ALARM_STRIDE;
    }

    static int kemAlarmBaseForPlan(String kemPlanId) {
        return KEM_ALARM_BASE + kemSlot(kemPlanId) * ALARM_STRIDE;
    }

    static int mergedCardId(String planId) {
        if (isKemPlanId(planId)) {
            return KEM_MERGED_BASE + kemSlot(planId);
        }
        int group = parseLegacyGroup(planId);
        if (group < 0) throw new IllegalArgumentException("Invalid planId: " + planId);
        return KREM_MERGED_BASE + group;
    }

    static int scheduleCardId(String planId) {
        if (isKemPlanId(planId)) {
            return KEM_SCHEDULE_BASE + kemSlot(planId);
        }
        int group = parseLegacyGroup(planId);
        if (group < 0) throw new IllegalArgumentException("Invalid planId: " + planId);
        return KREM_SCHEDULE_BASE + group;
    }

    static boolean isValidSignalIdForPlan(String planId, int signalId) {
        if (signalId < 0) return false;
        if (isKemPlanId(planId)) {
            return signalId >= KEM_ALARM_BASE && signalId < KEM_ALARM_MAX_EXCLUSIVE;
        }
        return signalId < KEM_ALARM_BASE;
    }

    static String direction(int alarmId) {
        int kind = alarmId % 10;
        return kind == 3 || kind == 5 ? "restore" : "outage";
    }
}
