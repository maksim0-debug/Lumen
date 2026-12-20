package ua.maksim0.lumen

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.Editable
import android.text.InputFilter
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView
import es.antonborri.home_widget.HomeWidgetPlugin

class WidgetConfigActivity : Activity() {

    private var appWidgetId: Int = AppWidgetManager.INVALID_APPWIDGET_ID
    private var allKeys: List<String> = emptyList()
    private var filteredKeys: List<String> = emptyList()
    private var selectedKey: String? = null
    private lateinit var customLabelInput: EditText
    private lateinit var emptyView: TextView
    private lateinit var adapter: QueueAdapter

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Default to canceled if user backs out before picking a queue.
        setResult(RESULT_CANCELED)

        appWidgetId = intent?.extras?.getInt(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID
        ) ?: AppWidgetManager.INVALID_APPWIDGET_ID

        if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
            finish()
            return
        }

        val prefs = HomeWidgetPlugin.getData(this)
        selectedKey = prefs.getString(WidgetGroupCatalog.groupPrefKey(appWidgetId), null)
            ?.takeIf { WidgetGroupCatalog.isValidKey(it) }
        val existingLabel = prefs.getString(WidgetGroupCatalog.labelPrefKey(appWidgetId), "") ?: ""

        val (loadedKeys, usedFallback) = WidgetGroupCatalog.loadAvailableKeys(prefs)
        allKeys = loadedKeys
        filteredKeys = loadedKeys

        val isDark = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val bgColor = if (isDark) Color.parseColor("#121212") else Color.parseColor("#FAFAFA")
        val surfaceColor = if (isDark) Color.parseColor("#1E1E1E") else Color.parseColor("#FFFFFF")
        val strokeColor = if (isDark) Color.parseColor("#333333") else Color.parseColor("#E0E0E0")
        val textColor = if (isDark) Color.parseColor("#F5F5F5") else Color.parseColor("#1A1A1A")
        val subTextColor = if (isDark) Color.parseColor("#AAAAAA") else Color.parseColor("#666666")
        val accentColor = if (isDark) Color.parseColor("#66BB6A") else Color.parseColor("#2E7D32")
        val selectedBgColor = if (isDark) Color.parseColor("#1F3321") else Color.parseColor("#E8F5E9")
        val kyivBadgeBg = if (isDark) Color.parseColor("#1B3554") else Color.parseColor("#E3F2FD")
        val kyivBadgeText = if (isDark) Color.parseColor("#90CAF9") else Color.parseColor("#1565C0")
        val oblastBadgeBg = if (isDark) Color.parseColor("#2E2C1E") else Color.parseColor("#FFF8E1")
        val oblastBadgeText = if (isDark) Color.parseColor("#FFE082") else Color.parseColor("#8D6E00")

        val pad = dp(16)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bgColor)
            setPadding(pad, dp(20), pad, pad)
        }

        val header = TextView(this).apply {
            text = getString(R.string.widget_config_title)
            setTextColor(textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
            typeface = Typeface.DEFAULT_BOLD
        }
        root.addView(header)

        val subtitle = TextView(this).apply {
            text = if (usedFallback) {
                getString(R.string.widget_config_fallback_hint)
            } else {
                getString(R.string.widget_config_subtitle, allKeys.size)
            }
            setTextColor(subTextColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setPadding(0, dp(4), 0, dp(12))
        }
        root.addView(subtitle)

        customLabelInput = EditText(this).apply {
            hint = getString(R.string.widget_config_label_hint)
            setText(existingLabel)
            setTextColor(textColor)
            setHintTextColor(subTextColor)
            setSingleLine(true)
            filters = arrayOf(InputFilter.LengthFilter(WidgetGroupCatalog.MAX_LABEL_LENGTH))
            background = roundedBox(surfaceColor, strokeColor, dp(10))
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        root.addView(
            customLabelInput,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) }
        )

        val searchInput = EditText(this).apply {
            hint = getString(R.string.widget_config_search_hint)
            setTextColor(textColor)
            setHintTextColor(subTextColor)
            setSingleLine(true)
            background = roundedBox(surfaceColor, strokeColor, dp(10))
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        root.addView(
            searchInput,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) }
        )

        emptyView = TextView(this).apply {
            text = getString(R.string.widget_config_empty)
            setTextColor(subTextColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            visibility = View.GONE
            setPadding(0, dp(24), 0, dp(24))
        }

        adapter = QueueAdapter(
            surfaceColor = surfaceColor,
            selectedBgColor = selectedBgColor,
            strokeColor = strokeColor,
            textColor = textColor,
            subTextColor = subTextColor,
            accentColor = accentColor,
            kyivBadgeBg = kyivBadgeBg,
            kyivBadgeText = kyivBadgeText,
            oblastBadgeBg = oblastBadgeBg,
            oblastBadgeText = oblastBadgeText
        )

        val listView = ListView(this).apply {
            divider = null
            dividerHeight = dp(6)
            this.adapter = this@WidgetConfigActivity.adapter
            setOnItemClickListener { _, _, position, _ ->
                if (position in filteredKeys.indices) {
                    saveAndFinish(filteredKeys[position])
                }
            }
        }

        root.addView(
            emptyView,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        root.addView(
            listView,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        )

        val cancelButton = Button(this).apply {
            text = getString(R.string.widget_config_cancel)
            setTextColor(textColor)
            background = roundedBox(surfaceColor, strokeColor, dp(10))
            setOnClickListener {
                setResult(RESULT_CANCELED)
                finish()
            }
        }
        root.addView(
            cancelButton,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(12) }
        )

        searchInput.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                applyFilter(s?.toString().orEmpty())
            }
        })

        setContentView(root)
    }

    private fun applyFilter(query: String) {
        filteredKeys = allKeys.filter { WidgetGroupCatalog.matchesQuery(it, query) }
        adapter.notifyDataSetChanged()
        emptyView.visibility = if (filteredKeys.isEmpty()) View.VISIBLE else View.GONE
    }

    private fun saveAndFinish(groupKey: String) {
        val prefs = HomeWidgetPlugin.getData(this)
        val trimmedLabel = customLabelInput.text?.toString()?.trim().orEmpty()
        val editor = prefs.edit()
        editor.putString(WidgetGroupCatalog.groupPrefKey(appWidgetId), groupKey)
        if (trimmedLabel.isNotEmpty()) {
            editor.putString(WidgetGroupCatalog.labelPrefKey(appWidgetId), trimmedLabel)
        } else {
            editor.remove(WidgetGroupCatalog.labelPrefKey(appWidgetId))
        }
        editor.commit()

        val manager = AppWidgetManager.getInstance(this)
        ConfigurableScheduleWidgetProvider.updateWidget(this, manager, appWidgetId)

        val resultIntent = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
        setResult(RESULT_OK, resultIntent)
        finish()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()

    private fun roundedBox(fillColor: Int, strokeColor: Int, radiusPx: Int): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = radiusPx.toFloat()
            setColor(fillColor)
            setStroke(dp(1), strokeColor)
        }

    private inner class QueueAdapter(
        private val surfaceColor: Int,
        private val selectedBgColor: Int,
        private val strokeColor: Int,
        private val textColor: Int,
        private val subTextColor: Int,
        private val accentColor: Int,
        private val kyivBadgeBg: Int,
        private val kyivBadgeText: Int,
        private val oblastBadgeBg: Int,
        private val oblastBadgeText: Int
    ) : BaseAdapter() {

        override fun getCount(): Int = filteredKeys.size

        override fun getItem(position: Int): String = filteredKeys[position]

        override fun getItemId(position: Int): Long = position.toLong()

        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val key = getItem(position)
            val isSelected = key == selectedKey
            val isKem = WidgetGroupCatalog.isKem(key)

            val row = (convertView as? LinearLayout) ?: LinearLayout(this@WidgetConfigActivity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(14), dp(12), dp(14), dp(12))

                val badge = TextView(this@WidgetConfigActivity).apply {
                    id = View.generateViewId()
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                    typeface = Typeface.DEFAULT_BOLD
                    setPadding(dp(8), dp(4), dp(8), dp(4))
                }
                val title = TextView(this@WidgetConfigActivity).apply {
                    id = View.generateViewId()
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
                    typeface = Typeface.DEFAULT_BOLD
                    setPadding(dp(12), 0, 0, 0)
                }
                val check = TextView(this@WidgetConfigActivity).apply {
                    id = View.generateViewId()
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
                    typeface = Typeface.DEFAULT_BOLD
                }
                addView(badge)
                addView(
                    title,
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                )
                addView(check)
                tag = Triple(badge, title, check)
            }

            @Suppress("UNCHECKED_CAST")
            val (badge, title, check) = row.tag as Triple<TextView, TextView, TextView>

            row.background = roundedBox(
                if (isSelected) selectedBgColor else surfaceColor,
                if (isSelected) accentColor else strokeColor,
                dp(10)
            )
            badge.text = WidgetGroupCatalog.regionLabel(key)
            badge.setTextColor(if (isKem) kyivBadgeText else oblastBadgeText)
            badge.background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(6).toFloat()
                setColor(if (isKem) kyivBadgeBg else oblastBadgeBg)
            }
            title.text = WidgetGroupCatalog.shortNumber(key)
            title.setTextColor(textColor)
            check.text = if (isSelected) "✓" else ""
            check.setTextColor(if (isSelected) accentColor else subTextColor)
            return row
        }
    }
}
