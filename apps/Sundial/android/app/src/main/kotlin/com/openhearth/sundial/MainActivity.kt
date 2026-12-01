package com.openhearth.sundial

import android.content.Intent
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.openhearth.sundial/media_session"
    private val eventsChannelName = "com.openhearth.sundial/timer_events"
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    // Buffers a cold-start launch_source extra until Dart installs its handler
    // and explicitly calls consumeLaunchSource, eliminating the race between
    // configureFlutterEngine() and SundialApp.initState().
    private var pendingLaunchSource: String? = null
    private var dartReadyForLaunchSource: Boolean = false

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val source = intent.getStringExtra("launch_source") ?: return
        if (dartReadyForLaunchSource) {
            methodChannel?.invokeMethod("launchSource", mapOf("source" to source))
        } else {
            pendingLaunchSource = source
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pendingLaunchSource = intent?.getStringExtra("launch_source")
        dartReadyForLaunchSource = false

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        eventChannel = EventChannel(messenger, eventsChannelName).apply {
            setStreamHandler(TimerChannelBridge.streamHandler)
        }

        methodChannel = MethodChannel(messenger, channelName)
        methodChannel!!
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeLaunchSource" -> {
                        dartReadyForLaunchSource = true
                        val source = pendingLaunchSource
                        pendingLaunchSource = null
                        result.success(source)
                    }
                    "requestPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33) {
                            requestPermissions(
                                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 0
                            )
                        }
                        result.success(null)
                    }
                    "showRunning" -> {
                        val profileId = call.argument<String>("profileId") ?: "default"
                        val startTimeMs = (call.argument<Any>("startTimeMs") as? Number)?.toLong() ?: 0L
                        val accumulatedMs = (call.argument<Any>("accumulatedMs") as? Number)?.toLong() ?: 0L
                        val durationMs = (call.argument<Any>("durationMs") as? Number)?.toLong() ?: 7_200_000L
                        val intent = Intent(this, TimerForegroundService::class.java).apply {
                            action = TimerForegroundService.ACTION_SHOW_RUNNING
                            putExtra(TimerForegroundService.EXTRA_PROFILE_ID, profileId)
                            putExtra(
                                TimerForegroundService.EXTRA_EFFECTIVE_ORIGIN_MS,
                                startTimeMs - accumulatedMs,
                            )
                            putExtra(TimerForegroundService.EXTRA_DURATION_MS, durationMs)
                        }
                        startForegroundServiceCompat(intent)
                        result.success(null)
                    }
                    "showPaused" -> {
                        val profileId = call.argument<String>("profileId") ?: "default"
                        val accumulatedSecs = call.argument<Int>("accumulatedSecs") ?: 0
                        val durationMs = (call.argument<Any>("durationMs") as? Number)?.toLong() ?: 7_200_000L
                        val intent = Intent(this, TimerForegroundService::class.java).apply {
                            action = TimerForegroundService.ACTION_SHOW_PAUSED
                            putExtra(TimerForegroundService.EXTRA_PROFILE_ID, profileId)
                            putExtra(TimerForegroundService.EXTRA_ACCUMULATED_SECS, accumulatedSecs)
                            putExtra(TimerForegroundService.EXTRA_DURATION_MS, durationMs)
                        }
                        startForegroundServiceCompat(intent)
                        result.success(null)
                    }
                    "dismiss" -> {
                        val profileId = call.argument<String>("profileId") ?: "default"
                        val intent = Intent(this, TimerForegroundService::class.java).apply {
                            action = TimerForegroundService.ACTION_DISMISS
                            putExtra(TimerForegroundService.EXTRA_PROFILE_ID, profileId)
                        }
                        startService(intent)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        dartReadyForLaunchSource = false
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        TimerChannelBridge.detach()
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        dartReadyForLaunchSource = false
        TimerChannelBridge.detach()
        methodChannel = null
        eventChannel = null
        super.onDestroy()
    }

    private fun startForegroundServiceCompat(intent: Intent) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }
}
