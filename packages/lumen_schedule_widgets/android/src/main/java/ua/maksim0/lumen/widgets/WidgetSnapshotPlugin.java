package ua.maksim0.lumen.widgets;

import android.appwidget.AppWidgetManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import java.nio.charset.StandardCharsets;
import java.util.Iterator;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.json.JSONArray;
import org.json.JSONObject;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Shared writer across all Flutter engines; disk commits run off the main thread. */
public final class WidgetSnapshotPlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
    static final int MAX_SNAPSHOT_BYTES = 65536;
    static final int MAX_GROUPS = 500;
    static final String KEM_PREFIX = "kem:";
    static final String CONFIGURABLE_PROVIDER_CLASS =
        "ua.maksim0.lumen.ConfigurableScheduleWidgetProvider";
    static final Pattern GROUP_KEY_PATTERN =
        Pattern.compile("^(?:kem:)?GPV[1-9]\\d{0,2}\\.[1-9]\\d?$");
    private static final Pattern SCHEDULE_CODE_PATTERN = Pattern.compile("[0-49]{24}");
    private static final Pattern DATE_PATTERN = Pattern.compile("[0-9]{4}-[0-9]{2}-[0-9]{2}");
    private static final Pattern LEGACY_KREM_GROUP_PATTERN =
        Pattern.compile("^GPV([1-6])\\.([12])$");

    private static final ExecutorService WRITER = Executors.newSingleThreadExecutor();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private MethodChannel channel;
    private Context context;

    @Override public void onAttachedToEngine(FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "lumen/schedule_widgets");
        channel.setMethodCallHandler(this);
    }

    @Override public void onDetachedFromEngine(FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        context = null;
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        if (!call.method.equals("applySnapshot")) { result.notImplemented(); return; }
        final Context application = context;
        final Object argument = call.arguments;
        if (application == null || !(argument instanceof String)) {
            result.error("invalid_snapshot", "Missing widget snapshot", null);
            return;
        }
        WRITER.execute(() -> {
            try {
                apply(application, (String) argument);
                MAIN.post(() -> result.success(null));
            } catch (Exception error) {
                // Do not send raw JSON or exception messages back to logs.
                MAIN.post(() -> result.error("widget_update_failed", error.getClass().getSimpleName(), null));
            }
        });
    }

    static boolean isValidGroupKey(String key) {
        return key != null && GROUP_KEY_PATTERN.matcher(key).matches();
    }

    static boolean isKemGroupKey(String key) {
        return key != null && key.startsWith(KEM_PREFIX);
    }

    static int legacyKremSlot(String key) {
        if (key == null) return -1;
        final Matcher matcher = LEGACY_KREM_GROUP_PATTERN.matcher(key);
        if (!matcher.matches()) return -1;
        final int major = Integer.parseInt(matcher.group(1));
        final int minor = Integer.parseInt(matcher.group(2));
        return (major - 1) * 2 + (minor - 1) + 1;
    }

    private static void validateAlerts(JSONObject snapshot) throws Exception {
        if (!snapshot.has("alerts") || snapshot.isNull("alerts")) return;
        final Object alerts = snapshot.get("alerts");
        if (alerts instanceof Number) {
            if (((Number) alerts).longValue() < 0) throw new IllegalArgumentException();
            return;
        }
        if (alerts instanceof JSONArray) {
            final JSONArray list = (JSONArray) alerts;
            if (list.length() > MAX_GROUPS * 2) throw new IllegalArgumentException();
            for (int i = 0; i < list.length(); i++) {
                final Object item = list.get(i);
                if (!(item instanceof String) || !isValidGroupKey((String) item)) {
                    throw new IllegalArgumentException();
                }
            }
            return;
        }
        throw new IllegalArgumentException();
    }

    private static void apply(Context context, String raw) throws Exception {
        if (raw.isEmpty() || raw.getBytes(StandardCharsets.UTF_8).length > MAX_SNAPSHOT_BYTES) {
            throw new IllegalArgumentException();
        }
        final JSONObject snapshot = new JSONObject(raw);
        final String today = snapshot.getString("todayDate");
        final String tomorrow = snapshot.getString("tomorrowDate");
        final long version = snapshot.getLong("sourceVersion");
        final JSONObject groups = snapshot.getJSONObject("groups");
        if (!DATE_PATTERN.matcher(today).matches() ||
            !DATE_PATTERN.matcher(tomorrow).matches() ||
            version < 0 ||
            groups.length() > MAX_GROUPS) {
            throw new IllegalArgumentException();
        }
        validateAlerts(snapshot);

        boolean hasKrem = false;
        boolean hasKem = false;
        for (Iterator<String> keys = groups.keys(); keys.hasNext();) {
            final String group = keys.next();
            if (!isValidGroupKey(group)) throw new IllegalArgumentException();
            final JSONArray pair = groups.getJSONArray(group);
            if (pair.length() != 2 ||
                !SCHEDULE_CODE_PATTERN.matcher(pair.getString(0)).matches() ||
                !SCHEDULE_CODE_PATTERN.matcher(pair.getString(1)).matches()) {
                throw new IllegalArgumentException();
            }
            if (isKemGroupKey(group)) {
                hasKem = true;
            } else {
                hasKrem = true;
            }
        }

        final SharedPreferences prefs =
            context.getSharedPreferences("HomeWidgetPreferences", Context.MODE_PRIVATE);
        final String previous = prefs.getString("schedule_snapshot", null);
        long watermark = version;
        long kremWatermark = hasKrem ? version : 0;
        long kemWatermark = hasKem ? version : 0;
        JSONObject old = null;
        if (previous != null) {
            old = new JSONObject(previous);
            final String oldToday = old.getString("todayDate");
            if (today.compareTo(oldToday) < 0) return;

            final long oldWatermark = old.optLong("sourceWatermark", old.getLong("sourceVersion"));
            final JSONObject oldRegionWatermarks = old.optJSONObject("regionWatermarks");
            final long oldKremWatermark = oldRegionWatermarks != null
                ? oldRegionWatermarks.optLong("krem", oldWatermark)
                : oldWatermark;
            final long oldKemWatermark = oldRegionWatermarks != null
                ? oldRegionWatermarks.optLong("kem", 0)
                : 0;

            if (today.equals(oldToday)) {
                // Compare watermarks per region so KREM and KEM publications never block each other.
                if (hasKrem && hasKem) {
                    if (version > 0 && oldWatermark > version) return;
                } else if (hasKrem) {
                    if (version > 0 && oldKremWatermark > version) return;
                } else if (hasKem) {
                    if (version > 0 && oldKemWatermark > version) return;
                } else if (version > 0 && oldWatermark > version) {
                    return;
                }
                watermark = Math.max(watermark, oldWatermark);
                kremWatermark = hasKrem ? Math.max(kremWatermark, oldKremWatermark) : oldKremWatermark;
                kemWatermark = hasKem ? Math.max(kemWatermark, oldKemWatermark) : oldKemWatermark;
            }
        }

        final SharedPreferences.Editor editor = prefs.edit();
        for (Iterator<String> keys = groups.keys(); keys.hasNext();) {
            final String group = keys.next();
            final JSONArray pair = groups.getJSONArray(group);
            editor.putString("schedule_" + group, pair.getString(0));
            editor.putString("schedule_tomorrow_" + group, pair.getString(1));
            final int legacySlot = legacyKremSlot(group);
            if (legacySlot > 0) {
                editor.remove("is_loading_" + legacySlot);
            }
        }

        // Preserve cached entries for the untouched region when a single-region snapshot arrives.
        final JSONObject mergedGroups = new JSONObject();
        if (old != null && today.equals(old.getString("todayDate")) && (hasKrem ^ hasKem)) {
            final JSONObject oldGroups = old.optJSONObject("groups");
            if (oldGroups != null) {
                for (Iterator<String> keys = oldGroups.keys(); keys.hasNext();) {
                    final String group = keys.next();
                    final boolean oldIsKem = isKemGroupKey(group);
                    if ((hasKrem && oldIsKem) || (hasKem && !oldIsKem)) {
                        mergedGroups.put(group, oldGroups.getJSONArray(group));
                    }
                }
            }
        }
        for (Iterator<String> keys = groups.keys(); keys.hasNext();) {
            final String group = keys.next();
            mergedGroups.put(group, groups.getJSONArray(group));
        }
        snapshot.put("groups", mergedGroups);

        final JSONObject regionWatermarks = new JSONObject();
        regionWatermarks.put("krem", kremWatermark);
        regionWatermarks.put("kem", kemWatermark);
        snapshot.put("regionWatermarks", regionWatermarks);
        snapshot.put("sourceWatermark", hasKrem ? kremWatermark : watermark);

        final String update = snapshot.getString("sourceUpdatedAt");
        final String updateTime = update.substring(update.lastIndexOf(' ') + 1);
        final JSONObject regionUpdatedAt = new JSONObject();
        if (old != null && today.equals(old.getString("todayDate"))) {
            final JSONObject oldRegionUpdatedAt = old.optJSONObject("regionUpdatedAt");
            if (oldRegionUpdatedAt != null) {
                for (Iterator<String> keys = oldRegionUpdatedAt.keys(); keys.hasNext();) {
                    final String region = keys.next();
                    regionUpdatedAt.put(region, oldRegionUpdatedAt.getString(region));
                }
            }
        }
        if (hasKrem) regionUpdatedAt.put("krem", updateTime);
        if (hasKem) regionUpdatedAt.put("kem", updateTime);
        if (regionUpdatedAt.length() > 0) {
            snapshot.put("regionUpdatedAt", regionUpdatedAt);
        }

        editor.putString("schedule_snapshot", snapshot.toString());
        editor.putString("last_update_time", updateTime);
        editor.putString("last_update_date", today);
        if (!editor.commit()) throw new IllegalStateException("Widget commit failed");
        refreshWidgets(context);
    }

    /** Redraw cached graphs, including widgets left loading by an older app. */
    public static void refreshWidgets(Context context) {
        final AppWidgetManager manager = AppWidgetManager.getInstance(context);
        final String packageName = context.getPackageName();
        for (int i = 1; i <= 12; i++) {
            final ComponentName provider = new ComponentName(packageName,
                "ua.maksim0.lumen.LightScheduleWidgetProvider" + (i == 1 ? "" : i));
            broadcastRefresh(context, manager, provider);
        }
        broadcastRefresh(context, manager, new ComponentName(packageName, CONFIGURABLE_PROVIDER_CLASS));
    }

    private static void broadcastRefresh(
        Context context,
        AppWidgetManager manager,
        ComponentName provider
    ) {
        final int[] ids = manager.getAppWidgetIds(provider);
        if (ids == null || ids.length == 0) return;
        final Intent intent = new Intent(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
            .setComponent(provider);
        intent.putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids);
        context.sendBroadcast(intent);
    }
}
