package ua.maksim0.lumen.notifications;

import android.app.Notification;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.service.notification.StatusBarNotification;
import org.json.JSONException;
import org.json.JSONObject;

final class OutageCards {
    private static final String META = "lumen.outage.meta";
    private static final String LEGACY_EXPIRY = "lumen.legacy.expiry";
    private static final String REMINDER = "reminder";
    private static final String REMINDER_TAG = "lumen.reminder";

    static StatusBarNotification[] active(Context c) {
        return c.getSystemService(NotificationManager.class).getActiveNotifications();
    }

    private static JSONObject meta(StatusBarNotification card) throws JSONException {
        String raw = card.getNotification().extras.getString(META);
        return raw == null ? null : new JSONObject(raw);
    }

    private static void remove(Context c, StatusBarNotification card) {
        c.getSystemService(NotificationManager.class).cancel(card.getTag(), card.getId());
        if (Build.VERSION.SDK_INT < 26) OutageReceiver.cancelAlarm(c, OutageReceiver.EXPIRE,
                card.getId(), card.getTag());
    }

    private enum Delivery { ALERT, UPDATE, MOVE }

    private static void post(Context c, JSONObject data, Delivery delivery) throws JSONException {
        boolean quiet = delivery != Delivery.ALERT;
        long remaining = data.getLong("expires") - System.currentTimeMillis();
        if (remaining <= 0) return;
        boolean reminder = REMINDER.equals(data.getString("kind"));
        String channel = reminder ? "schedule_channel" : "immediate_channel";
        Notification.Builder b = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(c, channel)
                : new Notification.Builder(c).setPriority(Notification.PRIORITY_HIGH)
                        .setDefaults(quiet ? 0 : Notification.DEFAULT_ALL);
        int id = data.getInt("card");
        String tag = data.getString("tag");
        Intent launch = c.getPackageManager().getLaunchIntentForPackage(c.getPackageName());
        if (launch != null) b.setContentIntent(PendingIntent.getActivity(c, id, launch,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
        Bundle extras = new Bundle();
        extras.putString(META, data.toString());
        String body = data.getString("body");
        String bigBody = data.optString("bigBody", "");
        if (bigBody.isEmpty()) bigBody = body;
        String subText = data.optString("subText", "");
        b.setSmallIcon(c.getApplicationInfo().icon).setAutoCancel(true)
                .setContentTitle(data.getString("title")).setContentText(body)
                .setStyle(new Notification.BigTextStyle().bigText(bigBody))
                .setWhen(data.getLong("when")).setShowWhen(true).setOnlyAlertOnce(quiet)
                .addExtras(extras);
        if (!subText.isEmpty()) {
            b.setSubText(subText);
        }
        if (Build.VERSION.SDK_INT >= 26) {
            b.setTimeoutAfter(remaining);
            // A move posts a new identity: onlyAlertOnce cannot silence its first
            // delivery. An individual group isolates it from other moved cards.
            if (delivery == Delivery.MOVE) {
                b.setGroup("lumen.moved." + id).setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY);
            }
        }
        c.getSystemService(NotificationManager.class).notify(tag, id, b.build());
        if (Build.VERSION.SDK_INT < 26) {
            OutageReceiver.scheduleExpiry(c, id, data.getLong("expires"), tag);
        }
    }

    static void expire(Context c, int id, String tag) throws JSONException {
        for (StatusBarNotification card : active(c)) {
            if (id == card.getId() && java.util.Objects.equals(tag, card.getTag())) {
                JSONObject data = meta(card);
                long expiry = data != null ? data.getLong("expires") :
                        card.getNotification().extras.getLong(LEGACY_EXPIRY, Long.MAX_VALUE);
                if (expiry <= System.currentTimeMillis()) remove(c, card);
            }
        }
    }

    static void restoreExpiry(Context c, StatusBarNotification card) throws JSONException {
        JSONObject data = meta(card);
        long expires = data != null ? data.getLong("expires") :
                card.getNotification().extras.getLong(LEGACY_EXPIRY, 0);
        if (expires == 0) return;
        if (expires <= System.currentTimeMillis()) remove(c, card);
        else if (Build.VERSION.SDK_INT < 26) OutageReceiver.scheduleExpiry(c, card.getId(), expires, card.getTag());
    }

    private static boolean matchesPlan(JSONObject data, String planId) {
        if (data == null || !REMINDER.equals(data.optString("kind"))) return false;
        return planId.equals(OutageReceiver.planIdOfCard(data));
    }

    private static JSONObject reminder(Context c, String planId, int id, JSONObject signal, JSONObject policy)
            throws JSONException {
        boolean merged = policy.optBoolean("merge", true);
        long event = signal.getLong("event");
        long grace = merged || signal.getBoolean("last") ? policy.optInt("grace", 60) * 60000L : 0;
        JSONObject payload = new JSONObject(signal.toString()).put("kind", REMINDER)
                .put("body", signal.optString("baseBody", signal.getString("body"))
                        + (policy.optBoolean("houses", true) ? OutageReceiver.addressNote(c, planId) : ""))
                .put("baseBody", signal.optString("baseBody", signal.getString("body")))
                .put("id", id)
                .put("card", merged ? OutageGroupKey.mergedCardId(planId) : id)
                .put("tag", REMINDER_TAG)
                .put("when", signal.getLong("fire"))
                .put("expires", event + grace);
        if (OutageGroupKey.isKemPlanId(planId)) {
            payload.put("region", OutageGroupKey.REGION_KEM).put("groupKey", planId);
            payload.remove("group");
        } else {
            payload.put("group", OutageGroupKey.parseLegacyGroup(planId));
        }
        return payload;
    }

    static void showReminder(Context c, int group, int id, JSONObject signal, JSONObject options)
            throws JSONException {
        showReminder(c, String.valueOf(group), id, signal, options);
    }

    static void showReminder(Context c, String planId, int id, JSONObject signal, JSONObject options)
            throws JSONException {
        JSONObject next = reminder(c, planId, id, signal, options);
        for (StatusBarNotification card : active(c)) {
            JSONObject data = meta(card);
            if (!matchesPlan(data, planId)) continue;
            if (data.getLong("event") != signal.getLong("event") && card.getId() != next.getInt("card")) remove(c, card);
        }
        post(c, next, Delivery.ALERT);
    }

    static void reconcileReminders(Context c, String planId, JSONObject signals, JSONObject policy, long day) throws JSONException {
        JSONObject newest = null;
        for (StatusBarNotification card : active(c)) {
            JSONObject data = meta(card);
            if (!matchesPlan(data, planId)) continue;
            JSONObject signal = signals.optJSONObject(String.valueOf(data.getInt("id")));
            long event = data.getLong("event");
            int kind = data.getInt("id") % 10;
            boolean midnightRestoration = event == day && data.getLong("fire") < day && (kind == 3 || kind == 5);
            boolean matchesPlan = signal != null && signal.getLong("event") == event
                    && signal.getLong("fire") == data.getLong("fire");
            long now = System.currentTimeMillis();
            boolean carried = day > 0 && (event < day || midnightRestoration) && data.getLong("expires") > now;
            if (!matchesPlan && !carried) {
                remove(c, card);
                continue;
            }
            JSONObject next = reminder(c, planId, data.getInt("id"), matchesPlan ? signal : data, policy);
            if (next.getLong("expires") <= now) {
                remove(c, card);
            } else if (card.getId() != next.getInt("card")) {
                remove(c, card);
                if (newest == null || next.getLong("when") > newest.getLong("when")) newest = next;
            } else if (!next.toString().equals(data.toString())) {
                post(c, next, Delivery.UPDATE);
            }
        }
        if (newest != null) post(c, newest, Delivery.MOVE);
    }

    private static long infoExpiry(JSONObject data, JSONObject options) throws JSONException {
        long limit = data.optLong("limit", Long.MAX_VALUE);
        if (data.optBoolean("activeEmergency")) return limit;
        return Math.min(limit, data.getLong("when") + options.optInt("hours", 24) * 3600000L);
    }

    private static boolean allowed(JSONObject data, JSONObject options) throws JSONException {
        switch (data.getString("kind")) {
            case REMINDER: {
                String planId = OutageReceiver.planIdOfCard(data);
                return planId != null && OutageReceiver.enabled(options, planId);
            }
            case "schedule": {
                String date = data.getString("date");
                String today = options.optString("today", date);
                String planId = OutageReceiver.planIdOfCard(data);
                return date.compareTo(today) >= 0 && planId != null
                        && OutageReceiver.enabled(options, planId)
                        && options.optBoolean(date.equals(today) ? "notifyToday" : "notifyTomorrow", true);
            }
            case "house": return options.optBoolean("houses", true);
            case "emergency": {
                if (OutageGroupKey.REGION_KEM.equals(data.optString("region"))) {
                    return options.optBoolean("emergencyKem", options.optBoolean("emergency", true));
                }
                return options.optBoolean("emergency", true);
            }
            default: return false;
        }
    }

    static java.util.Map<String, Object> visibleReminder(Context c, int group) throws JSONException {
        return visibleReminder(c, String.valueOf(group));
    }

    static java.util.Map<String, Object> visibleReminder(Context c, String planId) throws JSONException {
        long newest = -1;
        java.util.Map<String, Object> event = null;
        for (StatusBarNotification card : active(c)) {
            JSONObject data = meta(card);
            if (!matchesPlan(data, planId) || data.getLong("when") <= newest) continue;
            newest = data.getLong("when");
            int kind = data.getInt("id") % 10;
            event = new java.util.HashMap<>();
            event.put("event", data.getLong("event"));
            event.put("restoration", kind == 3 || kind == 5);
        }
        return event;
    }

    static void refresh(Context c, JSONObject args) throws JSONException {
        for (StatusBarNotification card : active(c)) {
            if (args.getInt("card") != card.getId() || !args.getString("tag").equals(card.getTag())) continue;
            JSONObject data = meta(card);
            if (data == null || !data.optString("fingerprint").equals(args.optString("fingerprint")) ||
                    (args.has("version") && data.optLong("version") != args.getLong("version")) ||
                    data.optLong("limit") >= args.getLong("limit")) continue;
            data.put("limit", args.getLong("limit"));
            data.put("expires", infoExpiry(data, OutageReceiver.policy(c)));
            post(c, data, Delivery.UPDATE);
        }
    }

    static void showInfo(Context c, JSONObject data) throws JSONException {
        JSONObject options = OutageReceiver.policy(c);
        String posted = "posted." + data.getString("tag");
        if (OutageReceiver.store(c).getLong(posted, 0) > data.optLong("version")) return;
        String receipt = "seen." + data.getString("tag");
        if (data.optLong("version") > 0 && OutageReceiver.store(c).getLong(receipt, 0) >= data.getLong("version")) return;
        if (!allowed(data, options)) return;
        for (StatusBarNotification card : active(c)) {
            if (card.getTag() == null && card.getId() == data.getInt("card") && meta(card) == null) {
                remove(c, card);
                continue;
            }
            if (!data.getString("tag").equals(card.getTag()) || data.getInt("card") != card.getId()) continue;
            JSONObject current = meta(card);
            if (current != null && current.optLong("version") > data.optLong("version")) return;
        }
        post(c, data.put("expires", infoExpiry(data, options)), Delivery.ALERT);
        if (!OutageReceiver.store(c).edit().putLong(posted, data.optLong("version")).commit())
            throw new IllegalStateException("Cannot store displayed version");
    }

    static void dismiss(Context c, JSONObject args) throws JSONException {
        String tag = args.getString("tag");
        int id = args.getInt("card");
        String posted = "posted." + tag;
        if (args.has("version")) {
            if (OutageReceiver.store(c).getLong(posted, 0) > args.getLong("version")) return;
            String key = "seen." + args.getString("tag");
            long version = args.getLong("version");
            if (version > OutageReceiver.store(c).getLong(key, 0)
                    && !OutageReceiver.store(c).edit().putLong(key, version).commit()) {
                throw new IllegalStateException("Cannot acknowledge notification");
            }
        }
        // The system can still have a notify() enqueued but absent from the
        // active snapshot. Cancel by identity after checking its source version.
        c.getSystemService(NotificationManager.class).cancel(tag, id);
        if (Build.VERSION.SDK_INT < 26) OutageReceiver.cancelAlarm(c, OutageReceiver.EXPIRE, id, tag);
        if (!args.has("version")) OutageReceiver.store(c).edit().remove(posted).apply();
        for (StatusBarNotification card : active(c)) {
            if (card.getId() != args.getInt("card")) continue;
            if (card.getTag() == null && meta(card) == null) {
                remove(c, card);
                continue;
            }
            if (!args.getString("tag").equals(card.getTag())) continue;
            JSONObject current = meta(card);
            if (current != null && current.optLong("version") <= args.optLong("version", Long.MAX_VALUE)) remove(c, card);
        }
    }

    static void reconcilePolicy(Context c, JSONObject options) throws JSONException {
        String today = options.optString("today");
        for (String key : OutageReceiver.store(c).getAll().keySet()) {
            if ((key.startsWith("seen.schedule/") || key.startsWith("posted.schedule/")) && key.substring(key.lastIndexOf('/') + 1).compareTo(today) < 0)
                OutageReceiver.store(c).edit().remove(key).apply();
        }
        for (StatusBarNotification card : active(c)) {
            JSONObject data = meta(card);
            if (data == null) {
                // Versions before native cards tagged revisions with the complete event ID.
                String tag = card.getTag();
                if (tag != null && tag.matches("GPV[1-6]\\.[12]:[0-9-]{10}:[0-9]+:[0-49]{24}")) remove(c, card);
                else if (tag == null && (card.getId() == 9000012 ||
                        (card.getId() >= 9100000 && card.getId() < 9150000))) {
                    // A fresh pre-upgrade emergency can already have a durable delivery
                    // receipt. Keep it visible until a replacement or its freshness limit.
                    long expiry = card.getNotification().extras.getLong(LEGACY_EXPIRY,
                            card.getPostTime() + 1800000L);
                    if (!options.optBoolean(card.getId() == 9000012 ? "emergency" : "houses", true) ||
                            expiry <= System.currentTimeMillis()) remove(c, card);
                    else if (!card.getNotification().extras.containsKey(LEGACY_EXPIRY)) {
                        Notification.Builder builder = Notification.Builder.recoverBuilder(c, card.getNotification());
                        Bundle marker = new Bundle();
                        marker.putLong(LEGACY_EXPIRY, expiry);
                        builder.addExtras(marker).setOnlyAlertOnce(true);
                        if (Build.VERSION.SDK_INT >= 26) builder.setTimeoutAfter(expiry - System.currentTimeMillis());
                        c.getSystemService(NotificationManager.class).notify(card.getId(), builder.build());
                        if (Build.VERSION.SDK_INT < 26) OutageReceiver.scheduleExpiry(c, card.getId(), expiry, null);
                    }
                }
                continue;
            }
            if (!allowed(data, options)) {
                remove(c, card);
            } else if (!REMINDER.equals(data.getString("kind"))) {
                long expiry = infoExpiry(data, options);
                if (expiry <= System.currentTimeMillis()) remove(c, card);
                else if (expiry != data.getLong("expires")) post(c, data.put("expires", expiry), Delivery.UPDATE);
            }
        }
    }
}
