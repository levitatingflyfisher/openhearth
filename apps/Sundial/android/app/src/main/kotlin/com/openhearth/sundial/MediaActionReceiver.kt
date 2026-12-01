package com.openhearth.sundial

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Handles lockscreen / media-style notification action taps by forwarding
 * them to [TimerForegroundService], which applies the canonical atomic state
 * transition in [ActiveTimerStore], updates the notification, and notifies
 * Dart if attached.
 */
class MediaActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val profileId = intent.getStringExtra("profileId") ?: "default"
        val action = intent.getStringExtra("action") ?: return

        val serviceAction = when (action) {
            "stop" -> TimerForegroundService.ACTION_TOGGLE_STOP
            "pause" -> TimerForegroundService.ACTION_TOGGLE_PAUSE
            "resume" -> TimerForegroundService.ACTION_TOGGLE_RESUME
            else -> return
        }

        val serviceIntent = Intent(context, TimerForegroundService::class.java).apply {
            this.action = serviceAction
            putExtra(TimerForegroundService.EXTRA_PROFILE_ID, profileId)
        }
        context.startService(serviceIntent)
    }
}
