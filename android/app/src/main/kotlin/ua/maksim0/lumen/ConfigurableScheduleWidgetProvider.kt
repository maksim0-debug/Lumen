package ua.maksim0.lumen

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import es.antonborri.home_widget.HomeWidgetPlugin
import org.json.JSONObject

object WidgetGroupCatalog {
    const val KEM_PREFIX = "kem:"
    const val PREF_GROUP_PREFIX = "cfg_widget_group_"
    const val PREF_LABEL_PREFIX = "cfg_widget_label_"
    const val SCHEDULE_PREFIX = "schedule_"
    const val SCHEDULE_TOMORROW_PREFIX = "schedule_tomorrow_"
    const val MAX_LABEL_LENGTH = 24

    val GROUP_KEY_REGEX = Regex("^(?:kem:)?GPV([1-9]\\d{0,2})\\.([1-9]\\d?)$")

    data class GroupSortKey(val regionOrder: Int, val major: Int, val minor: Int, val raw: String)

    fun isValidKey(key: String?): Boolean = key != null && GROUP_KEY_REGEX.matches(key)

    fun isKem(key: String): Boolean = key.startsWith(KEM_PREFIX)

    fun regionLabel(key: String): String = if (isKem(key)) "Київ" else "Обл."

    fun shortNumber(key: String): String = key.removePrefix(KEM_PREFIX).removePrefix("GPV")

    fun defaultDisplayLabel(key: String): String = "${regionLabel(key)} · ${shortNumber(key)}"

    fun formatHeader(key: String, customLabel: String?, hasData: Boolean): String {
        val tag = defaultDisplayLabel(key)
        val trimmedLabel = customLabel?.trim()?.takeIf { it.isNotEmpty() }
        val base = if (trimmedLabel != null) "$trimmedLabel · $tag" else tag
        return if (hasData) base else "$base (Немає даних)"
    }

    fun groupPrefKey(appWidgetId: Int): String = "$PREF_GROUP_PREFIX$appWidgetId"

    fun labelPrefKey(appWidgetId: Int): String = "$PREF_LABEL_PREFIX$appWidgetId"

    fun parseSortKey(key: String): GroupSortKey {
        val match = GROUP_KEY_REGEX.matchEntire(key)
        val major = match?.groupValues?.get(1)?.toIntOrNull() ?: Int.MAX_VALUE
        val minor = match?.groupValues?.get(2)?.toIntOrNull() ?: Int.MAX_VALUE
        // Order Kyiv city ("kem:") first, then Kyiv Oblast ("krem").
        val regionOrder = if (isKem(key)) 0 else 1
        return GroupSortKey(regionOrder, major, minor, key)
    }

    fun sortKeys(keys: Collection<String>): List<String> =
        keys.filter { isValidKey(it) }
            .distinct()
            .sortedWith(
                compareBy<String>(
                    { parseSortKey(it).regionOrder },
                    { parseSortKey(it).major },
                    { parseSortKey(it).minor },
                    { it }
                )
            )

    fun defaultKremKeys(): List<String> = buildList {
        for (major in 1..6) {
            for (minor in 1..2) {
                add("GPV$major.$minor")
            }
        }
    }

    /**
     * Loads all synced qualified group keys from HomeWidgetPreferences.
     * Returns Pair(sortedKeys, usedFallback).
     */
    fun loadAvailableKeys(prefs: SharedPreferences): Pair<List<String>, Boolean> {
        val discovered = LinkedHashSet<String>()
        for (prefKey in prefs.all.keys) {
            if (!prefKey.startsWith(SCHEDULE_PREFIX)) continue
            if (prefKey.startsWith(SCHEDULE_TOMORROW_PREFIX)) continue
            val candidate = prefKey.removePrefix(SCHEDULE_PREFIX)
            if (isValidKey(candidate)) {
                discovered.add(candidate)
            }
        }
        val snapshotRaw = prefs.getString("schedule_snapshot", null)
        if (!snapshotRaw.isNullOrEmpty()) {
            try {
                val groups = JSONObject(snapshotRaw).optJSONObject("groups")
                if (groups != null) {
                    val iter = groups.keys()
                    while (iter.hasNext()) {
                        val candidate = iter.next()
                        if (isValidKey(candidate)) {
                            discovered.add(candidate)
                        }
                    }
                }
            } catch (_: Exception) {
                // Ignore malformed cached snapshot when listing selectable keys.
            }
        }
        if (discovered.isEmpty()) {
            return defaultKremKeys() to true
        }
        return sortKeys(discovered) to false
    }

    fun matchesQuery(key: String, rawQuery: String): Boolean {
        val query = rawQuery.trim().lowercase()
        if (query.isEmpty()) return true
        val number = shortNumber(key).lowercase()
        val region = regionLabel(key).lowercase()
        val regionCode = if (isKem(key)) "kem" else "krem"
        val display = defaultDisplayLabel(key).lowercase()
        return number.contains(query) ||
            region.contains(query) ||
            regionCode.contains(query) ||
            key.lowercase().contains(query) ||
            display.contains(query)
    }
}

class ConfigurableScheduleWidgetProvider : BaseLightScheduleWidgetProvider() {

    override val groupName: String = ""

    override fun resolveGroupKey(context: Context, appWidgetId: Int): String? {
        val prefs = HomeWidgetPlugin.getData(context)
        val raw = prefs.getString(WidgetGroupCatalog.groupPrefKey(appWidgetId), null)
        return raw?.takeIf { WidgetGroupCatalog.isValidKey(it) }
    }

    override fun formatHeader(
        context: Context,
        appWidgetId: Int,
        groupKey: String,
        hasData: Boolean
    ): String {
        val prefs = HomeWidgetPlugin.getData(context)
        val customLabel = prefs.getString(WidgetGroupCatalog.labelPrefKey(appWidgetId), null)
        return WidgetGroupCatalog.formatHeader(groupKey, customLabel, hasData)
    }

    override fun openTargetIntent(
        context: Context,
        appWidgetId: Int,
        groupKey: String?
    ): Intent {
        if (groupKey.isNullOrEmpty()) {
            return Intent(context, WidgetConfigActivity::class.java).apply {
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
                data = Uri.parse("lumen://widget/configure/$appWidgetId")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        }
        return super.openTargetIntent(context, appWidgetId, groupKey)
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val editor = HomeWidgetPlugin.getData(context).edit()
        for (appWidgetId in appWidgetIds) {
            editor.remove(WidgetGroupCatalog.groupPrefKey(appWidgetId))
            editor.remove(WidgetGroupCatalog.labelPrefKey(appWidgetId))
        }
        editor.apply()
        super.onDeleted(context, appWidgetIds)
    }

    companion object {
        fun updateWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int
        ) {
            ConfigurableScheduleWidgetProvider().updateAppWidget(
                context,
                appWidgetManager,
                appWidgetId
            )
        }
    }
}
