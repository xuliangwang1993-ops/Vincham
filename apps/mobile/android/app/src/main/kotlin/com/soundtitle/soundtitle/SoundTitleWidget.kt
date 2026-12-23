package com.soundtitle.soundtitle

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

class SoundTitleWidget : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (widgetId in appWidgetIds) {
            appWidgetManager.updateAppWidget(widgetId, buildRemoteViews(context))
        }
    }

    companion object {
        private const val REQ_LISTEN = 4401
        private const val REQ_RECORD = 4402
        private const val REQ_LOCK = 4403

        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, SoundTitleWidget::class.java)
            val ids = manager.getAppWidgetIds(component)
            if (ids.isEmpty()) return
            val views = buildRemoteViews(context)
            for (id in ids) {
                manager.updateAppWidget(id, views)
            }
        }

        private fun buildRemoteViews(context: Context): RemoteViews {
            val prefs = context.getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
            val isGreen = prefs.getBoolean(MainActivity.KEY_IS_GREEN, false)
            val keyLabel = prefs.getString(MainActivity.KEY_LABEL, context.getString(R.string.st_state_key_red))
                ?: context.getString(R.string.st_state_key_red)
            val listenLabel = prefs.getString(MainActivity.KEY_LISTEN_LABEL, context.getString(R.string.st_state_idle))
                ?: context.getString(R.string.st_state_idle)
            val recordLabel = prefs.getString(MainActivity.KEY_RECORD_LABEL, "未在录音") ?: "未在录音"
            val hint = prefs.getString(MainActivity.KEY_LAST_HINT, context.getString(R.string.st_state_default_hint))
                ?: context.getString(R.string.st_state_default_hint)

            val views = RemoteViews(context.packageName, R.layout.soundtitle_widget)
            views.setTextViewText(R.id.st_widget_key_badge, keyLabel)
            views.setTextColor(
                R.id.st_widget_key_badge,
                context.getColor(if (isGreen) R.color.st_green_key else R.color.st_red_key)
            )
            views.setTextViewText(R.id.st_widget_status_text, "$listenLabel · $recordLabel")
            views.setTextViewText(R.id.st_widget_hint_text, hint)

            views.setOnClickPendingIntent(
                R.id.st_widget_btn_listen,
                actionPendingIntent(context, MainActivity.ACTION_LISTEN, REQ_LISTEN)
            )
            views.setOnClickPendingIntent(
                R.id.st_widget_btn_record,
                actionPendingIntent(context, MainActivity.ACTION_RECORD, REQ_RECORD)
            )
            views.setOnClickPendingIntent(
                R.id.st_widget_btn_lock,
                actionPendingIntent(context, MainActivity.ACTION_LOCK_STATUS, REQ_LOCK)
            )
            return views
        }

        private fun actionPendingIntent(context: Context, action: String, requestCode: Int): PendingIntent {
            // Widget buttons only forward explicit action requests to MainActivity; no Gate bypass.
            val intent = Intent(context, MainActivity::class.java).apply {
                this.action = MainActivity.ACTION_PLATFORM_COMMAND
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(MainActivity.EXTRA_ACTION, action)
                putExtra(MainActivity.EXTRA_SOURCE, "app_widget")
            }
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
    }
}
