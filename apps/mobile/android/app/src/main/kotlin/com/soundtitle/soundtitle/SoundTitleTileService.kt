package com.soundtitle.soundtitle

import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

class SoundTitleTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        syncTileDisplay()
    }

    override fun onClick() {
        super.onClick()
        val openAction = {
            // TileService only forwards the action request to MainActivity; it never bypasses Gate.
            val launchIntent = Intent(this, MainActivity::class.java).apply {
                action = MainActivity.ACTION_PLATFORM_COMMAND
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(MainActivity.EXTRA_ACTION, MainActivity.ACTION_LISTEN)
                putExtra(MainActivity.EXTRA_SOURCE, "quick_settings_tile")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                collapseWithPendingIntent(launchIntent)
            } else {
                startActivity(launchIntent)
            }
        }

        if (isLocked) {
            unlockAndRun(openAction)
        } else {
            openAction()
        }
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun collapseWithPendingIntent(intent: Intent) {
        val pendingIntent = android.app.PendingIntent.getActivity(
            this,
            REQ_TILE_LAUNCH,
            intent,
            android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE
        )
        startActivityAndCollapse(pendingIntent)
    }

    private fun syncTileDisplay() {
        val tile = qsTile ?: return
        val prefs = getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
        val listenLabel = prefs.getString(MainActivity.KEY_LISTEN_LABEL, getString(R.string.st_state_idle))
            ?: getString(R.string.st_state_idle)
        val keyLabel = prefs.getString(MainActivity.KEY_LABEL, getString(R.string.st_state_key_red))
            ?: getString(R.string.st_state_key_red)
        val isListening = listenLabel == getString(R.string.st_state_listening)
        tile.label = getString(R.string.st_tile_label)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = "$keyLabel · $listenLabel"
        }
        tile.state = if (isListening) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.updateTile()
    }

    companion object {
        private const val REQ_TILE_LAUNCH = 4301
    }
}
