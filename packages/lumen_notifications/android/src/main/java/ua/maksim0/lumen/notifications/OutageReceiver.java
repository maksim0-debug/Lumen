package ua.maksim0.lumen.notifications;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;
import android.service.notification.StatusBarNotification;
import android.util.Log;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.util.Iterator;

public final class OutageReceiver extends BroadcastReceiver {
    static final String FIRE = "lumen.outage.FIRE";
    static final String EXPIRE = "lumen.outage.EXPIRE";
    private static final String PREFIX = "plan.";
    private static final String POLICY = "policy";

    static SharedPreferences store(Context context) {
        return context.getSharedPreferences("lumen_outage_cards_v1", Context.MODE_PRIVATE);
    }

    static JSONObject policy(Context c) throws JSONException {
        return new JSONObject(store(c).getString(POLICY, "{}"));
    }

    static void save(Context c, String key, String value) {
        if (!store(c).edit().putString(key, value).commit()) {
            throw new IllegalStateException("Cannot persist " + key);
        }
    }

    static PendingIntent alarm(Context c, String action, int id, long at, String tag, int flags) {
        return alarm(c, action, id, at, tag, null, flags);
    }

    static PendingIntent alarm(Context c, String action, int id, long at, String tag, String planId, int flags) {
        Intent intent = new Intent(c, OutageReceiver.class).setAction(action)
                .putExtra("id", id).putExtra("at", at);
        if (planId != null) intent.putExtra("planId", planId);
        if (FIRE.equals(action)) intent.setData(new android.net.Uri.Builder().scheme("lumen")
                .authority("signal").appendPath(Long.toString(at)).build());
        if (tag != null) intent.setData(new android.net.Uri.Builder().scheme("lumen")
                .authority("card").appendPath(tag).build());
        return PendingIntent.getBroadcast(c, id, intent, flags | PendingIntent.FLAG_IMMUTABLE);
    }

    static void schedule(Context c, PendingIntent pending, long at) {
        AlarmManager manager = c.getSystemService(AlarmManager.class);
        if (Build.VERSION.SDK_INT >= 31 && !manager.canScheduleExactAlarms()) {
            manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending);
        } else {
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending);
        }
    }

    static void scheduleExpiry(Context c, int id, long at, String tag) {
        // Android 7 has no notification timeout. Cleanup can wait while the
        // screen is off and must not consume the idle quota for user alarms.
        c.getSystemService(AlarmManager.class).setExact(AlarmManager.RTC, at,
                alarm(c, EXPIRE, id, at, tag, PendingIntent.FLAG_UPDATE_CURRENT));
    }

    static void cancelAlarm(Context c, String action, int id, String tag) {
        cancelAlarm(c, action, id, tag, 0);
    }

    private static void cancelAlarm(Context c, String action, int id, String tag, long at) {
        PendingIntent pending = alarm(c, action, id, at, tag, PendingIntent.FLAG_NO_CREATE);
        if (pending != null) {
            c.getSystemService(AlarmManager.class).cancel(pending);
            pending.cancel();
        }
    }

    static String resolvePlanId(JSONObject args) throws JSONException {
        String region = args.has("region") && !args.isNull("region") ? args.getString("region") : null;
        String groupKey = args.has("groupKey") && !args.isNull("groupKey") ? args.getString("groupKey") : null;
        Integer legacyGroup = args.has("group") && !args.isNull("group") ? args.getInt("group") : null;
        return OutageGroupKey.normalizePlanId(region, groupKey, legacyGroup);
    }

    static String planIdOfCard(JSONObject data) {
        String region = data.optString("region", "");
        String groupKey = data.optString("groupKey", "");
        if (OutageGroupKey.REGION_KEM.equals(region) || OutageGroupKey.isKemPlanId(groupKey)) {
            return OutageGroupKey.normalizePlanId(
                    region.isEmpty() ? OutageGroupKey.REGION_KEM : region,
                    groupKey,
                    null);
        }
        int group = data.optInt("group", -1);
        if (group >= 0) return String.valueOf(group);
        if (!groupKey.isEmpty()) return OutageGroupKey.normalizePlanId(region, groupKey, null);
        return null;
    }

    private static JSONObject readPlan(Context c, String planId) throws JSONException {
        return new JSONObject(store(c).getString(PREFIX + planId, "{\"signals\":{}}"));
    }

    private static java.util.Set<String> extractPlanIds(JSONObject container) throws JSONException {
        java.util.Set<String> result = new java.util.HashSet<>();
        JSONArray groups = container.optJSONArray("groups");
        if (groups != null) {
            for (int i = 0; i < groups.length(); i++) {
                Object entry = groups.get(i);
                if (entry instanceof Number) {
                    int g = ((Number) entry).intValue();
                    if (OutageGroupKey.isValidKremGroup(g)) result.add(String.valueOf(g));
                } else if (entry instanceof String) {
                    result.add(OutageGroupKey.normalizePlanId(null, (String) entry, null));
                }
            }
        }
        JSONArray groupKeys = container.optJSONArray("groupKeys");
        if (groupKeys != null) {
            for (int i = 0; i < groupKeys.length(); i++) {
                Object entry = groupKeys.get(i);
                if (entry instanceof String) {
                    result.add(OutageGroupKey.normalizePlanId(null, (String) entry, null));
                }
            }
        }
        return result;
    }

    private static String resolvePlanIdForKemAlarm(Context c, int id, String intentPlanId) throws JSONException {
        if (intentPlanId != null && OutageGroupKey.isKemPlanId(intentPlanId)) {
            return intentPlanId;
        }
        int slot = OutageGroupKey.kemSlotFromAlarmId(id);
        if (slot < 0) return null;
        String exact = OutageGroupKey.kemPlanIdFromExactSlot(slot);
        if (exact != null && store(c).contains(PREFIX + exact)) return exact;
        String target = String.valueOf(id);
        for (String key : store(c).getAll().keySet()) {
            if (!key.startsWith(PREFIX + OutageGroupKey.KEM_PREFIX)) continue;
            String candidate = key.substring(PREFIX.length());
            JSONObject plan = readPlan(c, candidate);
            if (plan.optJSONObject("signals") != null && plan.getJSONObject("signals").has(target)) {
                return candidate;
            }
        }
        return exact;
    }

    static void applyPlan(Context c, JSONObject next) throws JSONException {
        String planId = resolvePlanId(next);
        boolean isKem = OutageGroupKey.isKemPlanId(planId);
        JSONObject desired = next.getJSONObject("signals");
        for (Iterator<String> keys = desired.keys(); keys.hasNext();) {
            int signalId = Integer.parseInt(keys.next());
            if (!OutageGroupKey.isValidSignalIdForPlan(planId, signalId)) {
                throw new IllegalArgumentException("Signal ID " + signalId + " out of range for plan " + planId);
            }
        }
        JSONObject old = readPlan(c, planId);
        long day = next.getLong("day");
        if (old.optLong("day") > day) return;
        if (old.optLong("day") == day) {
            long version = next.getLong("version");
            long floor = old.optLong("floor", old.optLong("version"));
            if (version > 0 && version < floor) return;
            if (version > 0 && version == old.optLong("version") && old.has("hash") && next.has("hash")
                    && !old.getString("hash").equals(next.getString("hash"))) return;
            if (version == 0 && next.optString("hash").startsWith("999999999999999999999999:") && floor > 0) return;
            next.put("floor", Math.max(version, floor));
        }
        if (!enabled(policy(c), planId)) return;
        if (isKem) {
            next.put("region", OutageGroupKey.REGION_KEM);
            next.put("groupKey", planId);
        }
        JSONObject previous = old.getJSONObject("signals");
        migrateDeliveryReceipt(c, planId, previous);
        String serialized = next.toString();
        if (!serialized.equals(store(c).getString(PREFIX + planId, ""))) {
            save(c, PREFIX + planId, serialized);
        }
        for (Iterator<String> keys = previous.keys(); keys.hasNext();) {
            String key = keys.next();
            long oldFire = previous.getJSONObject(key).getLong("fire");
            if (!desired.has(key) || desired.getJSONObject(key).getLong("fire") != oldFire) {
                cancelAlarm(c, FIRE, Integer.parseInt(key), null, oldFire);
            }
        }
        OutageCards.reconcileReminders(c, planId, desired, policy(c), day);
        arm(c, planId, next, false);
        // A publication can arrive inside an enabled warning window. Replays
        // use the same receipt as AlarmManager delivery, including after a swipe.
        int due = dueReminder(desired, System.currentTimeMillis());
        if (due >= 0) deliver(c, planId, due, desired.getJSONObject(String.valueOf(due)));
    }

    private static void arm(Context c, String planId, JSONObject plan, boolean restore) throws JSONException {
        long now = System.currentTimeMillis();
        JSONObject signals = plan.getJSONObject("signals");
        for (Iterator<String> keys = signals.keys(); keys.hasNext();) {
            String key = keys.next();
            JSONObject signal = signals.getJSONObject(key);
            long at = signal.getLong("fire");
            int id = Integer.parseInt(key);
            if (at <= now) continue;
            if (!restore &&
                    alarm(c, FIRE, id, at, null, planId, PendingIntent.FLAG_NO_CREATE) != null) continue;
            PendingIntent pending = alarm(c, FIRE, id, at, null, planId, PendingIntent.FLAG_UPDATE_CURRENT);
            try {
                schedule(c, pending, at);
            } catch (RuntimeException ex) {
                pending.cancel();
                throw ex;
            }
        }
    }

    static boolean enabled(JSONObject options, int group) throws JSONException {
        return enabled(options, String.valueOf(group));
    }

    static boolean enabled(JSONObject options, String planId) throws JSONException {
        boolean hasGroups = options.has("groups") && !options.isNull("groups");
        boolean hasGroupKeys = options.has("groupKeys") && !options.isNull("groupKeys");
        if (!hasGroups && !hasGroupKeys) return true;
        return extractPlanIds(options).contains(planId);
    }

    static void clearPlans(Context c) throws JSONException {
        for (String key : store(c).getAll().keySet()) {
            if (!key.startsWith(PREFIX)) continue;
            String planId = key.substring(PREFIX.length());
            JSONObject signals = readPlan(c, planId).getJSONObject("signals");
            for (Iterator<String> ids = signals.keys(); ids.hasNext();) {
                String id = ids.next();
                cancelAlarm(c, FIRE, Integer.parseInt(id), null, signals.getJSONObject(id).getLong("fire"));
            }
            OutageCards.reconcileReminders(c, planId, new JSONObject(), policy(c), 0);
            if (!store(c).edit().remove(key).commit()) throw new IllegalStateException("Cannot remove plan");
        }
    }

    static void applyPolicy(Context c, JSONObject options) throws JSONException {
        JSONObject previous = policy(c);
        boolean presentationChanged = previous.optBoolean("merge", true) != options.optBoolean("merge", true) ||
                previous.optInt("grace", 60) != options.optInt("grace", 60) ||
                previous.optBoolean("houses", true) != options.optBoolean("houses", true);
        String serialized = options.toString();
        if (!serialized.equals(store(c).getString(POLICY, ""))) save(c, POLICY, serialized);
        for (String key : store(c).getAll().keySet()) {
            if (!key.startsWith(PREFIX)) continue;
            String planId = key.substring(PREFIX.length());
            JSONObject plan = readPlan(c, planId);
            if (!enabled(options, planId)) {
                JSONObject signals = plan.getJSONObject("signals");
                for (Iterator<String> ids = signals.keys(); ids.hasNext();) {
                    String id = ids.next();
                    cancelAlarm(c, FIRE, Integer.parseInt(id), null, signals.getJSONObject(id).getLong("fire"));
                }
                if (!store(c).edit().remove(key).commit()) throw new IllegalStateException("Cannot remove group");
            } else if (presentationChanged) {
                OutageCards.reconcileReminders(c, planId, plan.getJSONObject("signals"), options, plan.getLong("day"));
            }
        }
        OutageCards.reconcilePolicy(c, options);
    }

    static void addressScope(Context c, JSONObject args) throws JSONException {
        String key = "address." + args.getString("id");
        JSONObject old = new JSONObject(store(c).getString(key, "{}"));
        if (args.optLong("observed", Long.MAX_VALUE) < old.optLong("observed")) return;
        if (!args.has("until")) {
            if (!store(c).contains(key)) return;
            if (!store(c).edit().remove(key).commit()) throw new IllegalStateException("Cannot clear address scope");
        } else {
            save(c, key, args.toString());
        }
        java.util.Set<String> affected = new java.util.HashSet<>();
        affected.addAll(extractPlanIds(args));
        affected.addAll(extractPlanIds(old));
        for (String planId : affected) {
            JSONObject plan = readPlan(c, planId);
            OutageCards.reconcileReminders(c, planId, plan.getJSONObject("signals"), policy(c), plan.optLong("day"));
        }
    }

    static String addressNote(Context c, String planId) throws JSONException {
        java.util.List<String> addresses = new java.util.ArrayList<>();
        for (java.util.Map.Entry<String, ?> row : store(c).getAll().entrySet()) {
            if (!row.getKey().startsWith("address.")) continue;
            JSONObject data = new JSONObject((String) row.getValue());
            if (data.getLong("until") <= System.currentTimeMillis()) continue;
            if (extractPlanIds(data).contains(planId)) {
                addresses.add(data.getString("label"));
            }
        }
        java.util.Collections.sort(addresses);
        return addresses.isEmpty() ? "" : " Графік не діє за адресою: " + android.text.TextUtils.join(", ", addresses) + ".";
    }

    private static int dueReminder(JSONObject signals, long now) throws JSONException {
        long nearest = Long.MAX_VALUE;
        long latestThreshold = Long.MIN_VALUE;
        int selected = -1;
        for (Iterator<String> keys = signals.keys(); keys.hasNext();) {
            String key = keys.next();
            JSONObject signal = signals.getJSONObject(key);
            long event = signal.getLong("event");
            long fire = signal.getLong("fire");
            if (event <= now || fire > now) continue;
            if (event < nearest || (event == nearest && fire > latestThreshold)) {
                nearest = event;
                latestThreshold = fire;
                selected = Integer.parseInt(key);
            }
        }
        return selected;
    }

    private static String direction(int id) {
        return OutageGroupKey.direction(id);
    }

    private static JSONObject receipts(Context c, String planId) throws JSONException {
        return new JSONObject(store(c).getString("delivered." + planId, "{}"));
    }

    private static void record(JSONObject receipts, int id, JSONObject signal) throws JSONException {
        String event = String.valueOf(signal.getLong("event"));
        JSONObject thresholds = receipts.optJSONObject(event);
        if (thresholds == null) thresholds = new JSONObject();
        thresholds.put(direction(id), signal.getLong("fire"));
        receipts.put(event, thresholds);
    }

    private static void migrateDeliveryReceipt(Context c, String planId, JSONObject oldSignals) throws JSONException {
        String legacyKey = "fired." + planId;
        if (!store(c).contains(legacyKey)) return;
        long fired = store(c).getLong(legacyKey, 0);
        JSONObject receipts = receipts(c, planId);
        for (Iterator<String> keys = oldSignals.keys(); keys.hasNext();) {
            String key = keys.next();
            JSONObject signal = oldSignals.getJSONObject(key);
            if (signal.getLong("fire") == fired) record(receipts, Integer.parseInt(key), signal);
        }
        if (!store(c).edit().putString("delivered." + planId, receipts.toString()).remove(legacyKey).commit())
            throw new IllegalStateException("Cannot migrate reminder receipt");
    }

    private static void deliver(Context c, String planId, int id, JSONObject signal) throws JSONException {
        long now = System.currentTimeMillis();
        long event = signal.getLong("event");
        JSONObject options = policy(c);
        if (event <= now || !enabled(options, planId)) return;
        JSONObject receipts = receipts(c, planId);
        JSONObject thresholds = receipts.optJSONObject(String.valueOf(event));
        if (thresholds != null && thresholds.optLong(direction(id), 0) >= signal.getLong("fire")) return;
        for (Iterator<String> keys = receipts.keys(); keys.hasNext();) {
            if (Long.parseLong(keys.next()) <= now) keys.remove();
        }
        OutageCards.showReminder(c, planId, id, signal, options);
        record(receipts, id, signal);
        save(c, "delivered." + planId, receipts.toString());
    }

    private static void fire(Context c, int id, long expected, String intentPlanId) throws JSONException {
        if (id < 0) return;
        String planId = OutageGroupKey.isKemAlarmId(id)
                ? resolvePlanIdForKemAlarm(c, id, intentPlanId)
                : String.valueOf(id / OutageGroupKey.ALARM_STRIDE);
        if (planId == null) return;
        JSONObject signals = readPlan(c, planId).getJSONObject("signals");
        JSONObject signal = signals.optJSONObject(String.valueOf(id));
        if (signal == null || signal.getLong("fire") != expected ||
                dueReminder(signals, System.currentTimeMillis()) != id) return;
        migrateDeliveryReceipt(c, planId, signals);
        deliver(c, planId, id, signal);
    }

    @Override public void onReceive(Context context, Intent intent) {
        PendingResult result = goAsync();
        new Thread(() -> {
            try {
                synchronized (OutageReceiver.class) {
                    String action = intent.getAction();
                    if (FIRE.equals(action)) {
                        fire(context, intent.getIntExtra("id", -1), intent.getLongExtra("at", 0),
                                intent.getStringExtra("planId"));
                    } else if (EXPIRE.equals(action)) {
                        OutageCards.expire(context, intent.getIntExtra("id", -1),
                                intent.getData() == null ? null : intent.getData().getLastPathSegment());
                    } else if (Intent.ACTION_BOOT_COMPLETED.equals(action) ||
                            Intent.ACTION_MY_PACKAGE_REPLACED.equals(action) ||
                            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED.equals(action)) {
                        for (String key : store(context).getAll().keySet()) {
                            if (key.startsWith(PREFIX)) {
                                String planId = key.substring(PREFIX.length());
                                if (OutageGroupKey.isValidPlanId(planId)) {
                                    arm(context, planId, readPlan(context, planId), true);
                                }
                            }
                        }
                        for (StatusBarNotification card : OutageCards.active(context)) {
                            OutageCards.restoreExpiry(context, card);
                        }
                    }
                }
            } catch (Exception ex) {
                Log.e("LumenNotifications", "Cannot apply outage alarm", ex);
            } finally {
                result.finish();
            }
        }, "lumen-outage-alarm").start();
    }
}
