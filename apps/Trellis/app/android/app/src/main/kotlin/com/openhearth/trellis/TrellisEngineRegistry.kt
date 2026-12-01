package com.openhearth.trellis

import io.flutter.embedding.engine.FlutterEngine

/// Process-wide owner of the single shared [FlutterEngine] in the Trellis
/// Android process.
///
/// When the UI engine (provided by [AudioServiceActivity] / [MainActivity])
/// is alive, [FeedCheckWorker] dispatches background feed checks directly onto
/// that shared engine's channel rather than spawning a second competing
/// [FlutterEngine] and SQLite connection inside the same OS process.
object TrellisEngineRegistry {
    const val HOST_CHANNEL = "com.openhearth.trellis/feed_check_host"

    @Volatile
    private var appEngine: FlutterEngine? = null

    @Volatile
    private var coldBackgroundEngine: FlutterEngine? = null

    fun registerAppEngine(engine: FlutterEngine) {
        appEngine = engine
    }

    fun unregisterAppEngine(engine: FlutterEngine) {
        if (appEngine === engine) {
            appEngine = null
        }
    }

    fun activeAppEngine(): FlutterEngine? = appEngine

    fun registerBackgroundEngine(engine: FlutterEngine) {
        coldBackgroundEngine = engine
    }

    fun unregisterBackgroundEngine(engine: FlutterEngine) {
        if (coldBackgroundEngine === engine) {
            coldBackgroundEngine = null
        }
    }

    fun activeBackgroundEngine(): FlutterEngine? = coldBackgroundEngine
}
