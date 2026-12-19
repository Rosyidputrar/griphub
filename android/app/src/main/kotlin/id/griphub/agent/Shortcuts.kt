package id.griphub.agent

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService
import android.widget.RemoteViews

private fun launchIntent(context: Context, action: String) =
    Intent(context, MainActivity::class.java)
        .setAction(action)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        // The launcher/SystemUI sends these, not us: the per-install token lets BridgeActivity accept the internal
        // action without trusting the caller's package.
        .putExtra(Notifications.EXTRA_TOKEN, Notifications.token(context))

/**
 * A PendingIntent with the same request code is reused as it is, extras and all, unless it is updated: a widget placed
 * by an older version would keep an intent without the launch token, and BridgeActivity would drop its action.
 */
private const val UPDATE_IMMUTABLE = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT

/** Home-screen widget: start a chat or talk to pi. */
class QuickWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = RemoteViews(context.packageName, R.layout.widget_quick).apply {
            setOnClickPendingIntent(
                R.id.widget_new_chat,
                PendingIntent.getActivity(context, 1, launchIntent(context, MainActivity.ACTION_NEW_CHAT), UPDATE_IMMUTABLE),
            )
            setOnClickPendingIntent(
                R.id.widget_voice,
                PendingIntent.getActivity(context, 2, launchIntent(context, MainActivity.ACTION_VOICE), UPDATE_IMMUTABLE),
            )
        }
        for (id in ids) manager.updateAppWidget(id, views)
    }
}

/** Quick Settings tile that opens a new chat. */
class NewChatTile : TileService() {
    override fun onClick() {
        super.onClick()
        val intent = launchIntent(this, MainActivity.ACTION_NEW_CHAT)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 3, intent, UPDATE_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
            startActivityAndCollapse(intent)
        }
    }
}
