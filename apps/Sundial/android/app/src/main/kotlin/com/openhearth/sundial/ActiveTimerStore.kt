package com.openhearth.sundial

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import org.json.JSONObject

/**
 * Single persisted authoritative active-timer state shared between Kotlin
 * (TimerForegroundService / MediaActionReceiver) and Dart (TimerNotifier).
 *
 * Stored as one atomic JSON value in FlutterSharedPreferences so lockscreen
 * actions write exact canonical timestamps (`startedAtMs`, `pausedAtMs`,
 * `stoppedAtMs`, `accumulatedSecs`, `state`, `revision`) with synchronous
 * `commit()`.
 */
data class ActiveTimerRecord(
    val state: String,
    val profileId: String,
    val startedAtMs: Long?,
    val pausedAtMs: Long?,
    val stoppedAtMs: Long?,
    val accumulatedSecs: Int,
    val revision: Int,
) {
    val effectiveOriginMs: Long?
        get() = startedAtMs?.let { it - accumulatedSecs * 1000L }

    fun toJsonString(): String {
        val obj = JSONObject()
        obj.put("state", state)
        obj.put("profileId", profileId)
        if (startedAtMs != null) obj.put("startedAtMs", startedAtMs) else obj.put("startedAtMs", JSONObject.NULL)
        if (pausedAtMs != null) obj.put("pausedAtMs", pausedAtMs) else obj.put("pausedAtMs", JSONObject.NULL)
        if (stoppedAtMs != null) obj.put("stoppedAtMs", stoppedAtMs) else obj.put("stoppedAtMs", JSONObject.NULL)
        obj.put("accumulatedSecs", accumulatedSecs)
        obj.put("revision", revision)
        return obj.toString()
    }

    companion object {
        const val STATE_IDLE = "idle"
        const val STATE_RUNNING = "running"
        const val STATE_PAUSED = "paused"
        const val STATE_STOPPED = "stopped"

        fun idle(profileId: String = "default", revision: Int = 0) = ActiveTimerRecord(
            state = STATE_IDLE,
            profileId = profileId,
            startedAtMs = null,
            pausedAtMs = null,
            stoppedAtMs = null,
            accumulatedSecs = 0,
            revision = revision,
        )

        fun fromJsonString(raw: String?): ActiveTimerRecord? {
            if (raw.isNullOrBlank()) return null
            return try {
                val obj = JSONObject(raw)
                val state = obj.optString("state", STATE_IDLE)
                if (state != STATE_IDLE && state != STATE_RUNNING &&
                    state != STATE_PAUSED && state != STATE_STOPPED
                ) {
                    return null
                }
                ActiveTimerRecord(
                    state = state,
                    profileId = obj.optString("profileId", "default").ifEmpty { "default" },
                    startedAtMs = if (obj.isNull("startedAtMs")) null else obj.optLong("startedAtMs"),
                    pausedAtMs = if (obj.isNull("pausedAtMs")) null else obj.optLong("pausedAtMs"),
                    stoppedAtMs = if (obj.isNull("stoppedAtMs")) null else obj.optLong("stoppedAtMs"),
                    accumulatedSecs = obj.optInt("accumulatedSecs", 0).coerceAtLeast(0),
                    revision = obj.optInt("revision", 0).coerceAtLeast(0),
                )
            } catch (_: Exception) {
                null
            }
        }
    }
}

object ActiveTimerStore {
    private const val FLUTTER_PREFS_FILE = "FlutterSharedPreferences"
    private const val KEY_STATE = "flutter.active_timer_state_v1"

    // Legacy keys read only for one-time upgrade fallback and cleared on write.
    private const val LEGACY_START_MS = "flutter.timer_start_ms"
    private const val LEGACY_ACC_SECS = "flutter.timer_paused_accumulated_secs"
    private const val LEGACY_PROFILE_ID = "flutter.timer_profile_id"

    private val lock = Any()

    fun read(context: Context): ActiveTimerRecord = synchronized(lock) {
        val prefs = context.applicationContext
            .getSharedPreferences(FLUTTER_PREFS_FILE, Context.MODE_PRIVATE)
        val raw = prefs.getString(KEY_STATE, null)
        val parsed = ActiveTimerRecord.fromJsonString(raw)
        if (parsed != null) return parsed

        // Legacy fallback if an older build had an active timer across upgrade.
        val hasStart = prefs.contains(LEGACY_START_MS)
        val startMs = if (hasStart) prefs.getLong(LEGACY_START_MS, 0L) else null
        val accSecs = if (prefs.contains(LEGACY_ACC_SECS)) {
            prefs.getLong(LEGACY_ACC_SECS, 0L).toInt().coerceAtLeast(0)
        } else {
            0
        }
        val profileId = prefs.getString(LEGACY_PROFILE_ID, null) ?: "default"
        return when {
            startMs != null && startMs > 0L -> ActiveTimerRecord(
                state = ActiveTimerRecord.STATE_RUNNING,
                profileId = profileId,
                startedAtMs = startMs,
                pausedAtMs = null,
                stoppedAtMs = null,
                accumulatedSecs = accSecs,
                revision = 0,
            )
            accSecs > 0 -> ActiveTimerRecord(
                state = ActiveTimerRecord.STATE_PAUSED,
                profileId = profileId,
                startedAtMs = null,
                pausedAtMs = null,
                stoppedAtMs = null,
                accumulatedSecs = accSecs,
                revision = 0,
            )
            else -> ActiveTimerRecord.idle(profileId = profileId)
        }
    }

    fun write(context: Context, record: ActiveTimerRecord) = synchronized(lock) {
        context.applicationContext
            .getSharedPreferences(FLUTTER_PREFS_FILE, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_STATE, record.toJsonString())
            .remove(LEGACY_START_MS)
            .remove(LEGACY_ACC_SECS)
            .remove(LEGACY_PROFILE_ID)
            .commit()
    }

    /**
     * Atomically transitions a running timer to paused at [nowMs].
     * Returns the persisted record, or null if the timer is not running.
     */
    fun pause(context: Context, nowMs: Long = System.currentTimeMillis()): ActiveTimerRecord? =
        synchronized(lock) {
            val current = read(context)
            if (current.state != ActiveTimerRecord.STATE_RUNNING) return null
            val started = current.startedAtMs ?: return null
            val segSecs = ((nowMs - started) / 1000L).toInt().coerceAtLeast(0)
            val updated = ActiveTimerRecord(
                state = ActiveTimerRecord.STATE_PAUSED,
                profileId = current.profileId,
                startedAtMs = started,
                pausedAtMs = nowMs,
                stoppedAtMs = null,
                accumulatedSecs = current.accumulatedSecs + segSecs,
                revision = current.revision + 1,
            )
            write(context, updated)
            updated
        }

    /**
     * Atomically transitions a paused timer to running at [nowMs].
     * Returns the persisted record, or null if the timer is not paused.
     */
    fun resume(context: Context, nowMs: Long = System.currentTimeMillis()): ActiveTimerRecord? =
        synchronized(lock) {
            val current = read(context)
            if (current.state != ActiveTimerRecord.STATE_PAUSED) return null
            val updated = ActiveTimerRecord(
                state = ActiveTimerRecord.STATE_RUNNING,
                profileId = current.profileId,
                startedAtMs = nowMs,
                pausedAtMs = null,
                stoppedAtMs = null,
                accumulatedSecs = current.accumulatedSecs,
                revision = current.revision + 1,
            )
            write(context, updated)
            updated
        }

    /**
     * Atomically transitions a running or paused timer to stopped at [nowMs],
     * recording the exact [stoppedAtMs] and final [accumulatedSecs] so
     * reopening the app hours later never logs post-stop hours.
     */
    fun stop(context: Context, nowMs: Long = System.currentTimeMillis()): ActiveTimerRecord? =
        synchronized(lock) {
            val current = read(context)
            val finalSecs: Int
            val originStartMs: Long
            when (current.state) {
                ActiveTimerRecord.STATE_RUNNING -> {
                    val started = current.startedAtMs ?: nowMs
                    val segSecs = ((nowMs - started) / 1000L).toInt().coerceAtLeast(0)
                    finalSecs = current.accumulatedSecs + segSecs
                    originStartMs = started
                }
                ActiveTimerRecord.STATE_PAUSED -> {
                    finalSecs = current.accumulatedSecs
                    originStartMs = current.startedAtMs ?: (nowMs - finalSecs * 1000L)
                }
                else -> return null
            }
            val updated = ActiveTimerRecord(
                state = ActiveTimerRecord.STATE_STOPPED,
                profileId = current.profileId,
                startedAtMs = originStartMs,
                pausedAtMs = current.pausedAtMs,
                stoppedAtMs = nowMs,
                accumulatedSecs = finalSecs,
                revision = current.revision + 1,
            )
            write(context, updated)
            updated
        }
}

/**
 * Decoupled EventChannel bridge between [TimerForegroundService] and Dart.
 * Replaces static Activity MethodChannel coupling: the sink lives only while
 * Dart is actively listening to `com.openhearth.sundial/timer_events`.
 */
object TimerChannelBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    val streamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            eventSink = events
        }

        override fun onCancel(arguments: Any?) {
            eventSink = null
        }
    }

    fun detach() {
        eventSink = null
    }

    fun emitRecord(record: ActiveTimerRecord) {
        val payload = record.toJsonString()
        mainHandler.post {
            try {
                eventSink?.success(payload)
            } catch (_: Exception) {
                // Engine detached; persisted ActiveTimerStore is authoritative.
            }
        }
    }
}
