package com.openhearth.sundial

import android.app.Notification
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationManagerCompat

/**
 * Hosts the timer notification in a foreground service so Android keeps it
 * alive when Flutter goes to background.
 *
 * All authoritative timer transitions go through [ActiveTimerStore].
 * SHOW_* intents render the state written by Dart; TOGGLE_* intents from
 * [MediaActionReceiver] atomically transition [ActiveTimerStore] (including
 * persisting exact `stoppedAtMs` on lockscreen Stop), update or dismiss the
 * notification, and emit a single change event via [TimerChannelBridge].
 */
class TimerForegroundService : Service() {

    companion object {
        const val ACTION_SHOW_RUNNING = "com.openhearth.sundial.service.SHOW_RUNNING"
        const val ACTION_SHOW_PAUSED = "com.openhearth.sundial.service.SHOW_PAUSED"
        const val ACTION_DISMISS = "com.openhearth.sundial.service.DISMISS"
        const val ACTION_TOGGLE_PAUSE = "com.openhearth.sundial.service.TOGGLE_PAUSE"
        const val ACTION_TOGGLE_RESUME = "com.openhearth.sundial.service.TOGGLE_RESUME"
        const val ACTION_TOGGLE_STOP = "com.openhearth.sundial.service.TOGGLE_STOP"

        const val EXTRA_PROFILE_ID = "profileId"
        const val EXTRA_EFFECTIVE_ORIGIN_MS = "effectiveOriginMs"
        const val EXTRA_ACCUMULATED_SECS = "accumulatedSecs"
        const val EXTRA_DURATION_MS = "durationMs"
    }

    private var currentProfileId: String? = null
    private var cachedDurationMs: Long = 7_200_000L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val session = TimerMediaSession.get(applicationContext)
        when (intent?.action) {
            ACTION_SHOW_RUNNING -> {
                val profileId = intent.getStringExtra(EXTRA_PROFILE_ID) ?: "default"
                val effectiveOriginMs = intent.getLongExtra(
                    EXTRA_EFFECTIVE_ORIGIN_MS,
                    System.currentTimeMillis(),
                )
                val durationMs = intent.getLongExtra(EXTRA_DURATION_MS, 7_200_000L)
                val (notifId, notification) =
                    session.buildRunningNotification(profileId, effectiveOriginMs, durationMs)
                goForeground(notifId, notification)
                currentProfileId = profileId
                cachedDurationMs = durationMs
            }
            ACTION_SHOW_PAUSED -> {
                val profileId = intent.getStringExtra(EXTRA_PROFILE_ID) ?: "default"
                val accumulatedSecs = intent.getIntExtra(EXTRA_ACCUMULATED_SECS, 0)
                val durationMs = intent.getLongExtra(EXTRA_DURATION_MS, 7_200_000L)
                val (notifId, notification) =
                    session.buildPausedNotification(profileId, accumulatedSecs, durationMs)
                goForeground(notifId, notification)
                currentProfileId = profileId
                cachedDurationMs = durationMs
            }
            ACTION_TOGGLE_PAUSE -> handleTogglePause(session)
            ACTION_TOGGLE_RESUME -> handleToggleResume(session)
            ACTION_TOGGLE_STOP -> handleToggleStop(intent, session)
            ACTION_DISMISS -> {
                val profileId =
                    intent.getStringExtra(EXTRA_PROFILE_ID) ?: currentProfileId
                // Remove the notification before releasing the media session so
                // the notification never holds a released session token.
                stopForeground(STOP_FOREGROUND_REMOVE)
                if (profileId != null) {
                    NotificationManagerCompat.from(applicationContext)
                        .cancel(session.notifId(profileId))
                    session.releaseSession(profileId)
                }
                currentProfileId = null
                stopSelf()
            }
            else -> {
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun handleTogglePause(session: TimerMediaSession) {
        val updated = ActiveTimerStore.pause(applicationContext) ?: return
        val (notifId, notification) =
            session.buildPausedNotification(
                updated.profileId,
                updated.accumulatedSecs,
                cachedDurationMs,
            )
        goForeground(notifId, notification)
        currentProfileId = updated.profileId
        TimerChannelBridge.emitRecord(updated)
    }

    private fun handleToggleResume(session: TimerMediaSession) {
        val updated = ActiveTimerStore.resume(applicationContext) ?: return
        val originMs = updated.effectiveOriginMs ?: System.currentTimeMillis()
        val (notifId, notification) =
            session.buildRunningNotification(
                updated.profileId,
                originMs,
                cachedDurationMs,
            )
        goForeground(notifId, notification)
        currentProfileId = updated.profileId
        TimerChannelBridge.emitRecord(updated)
    }

    private fun handleToggleStop(intent: Intent, session: TimerMediaSession) {
        val updated = ActiveTimerStore.stop(applicationContext)
        val profileId = updated?.profileId
            ?: intent.getStringExtra(EXTRA_PROFILE_ID)
            ?: currentProfileId
        stopForeground(STOP_FOREGROUND_REMOVE)
        if (profileId != null) {
            NotificationManagerCompat.from(applicationContext)
                .cancel(session.notifId(profileId))
            session.releaseSession(profileId)
        }
        if (updated != null) {
            TimerChannelBridge.emitRecord(updated)
        }
        currentProfileId = null
        stopSelf()
    }

    private fun goForeground(notifId: Int, notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                notifId,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
            )
        } else {
            startForeground(notifId, notification)
        }
    }
}
