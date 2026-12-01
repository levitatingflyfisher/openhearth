package com.openhearth.trellis

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/// Runs one feed check using the process's single shared [FlutterEngine] when
/// the app is alive, falling back to a single cold-start headless engine only
/// when WorkManager wakes an empty process.
class FeedCheckWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {

    private val main = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var ownsEngine: Boolean = false
    private var channel: MethodChannel? = null
    private val outcome = AtomicReference<Result?>(null)
    private val finished = CountDownLatch(1)
    private val finish: (Result) -> Unit = { result ->
        if (outcome.compareAndSet(null, result)) {
            destroyEngine()
            finished.countDown()
        }
    }

    /// WorkManager's own thread waits here while the engine runs on the
    /// main thread; the engine is never touched off it.
    override fun doWork(): Result {
        main.post { start() }
        if (!finished.await(MAX_RUN_MS, TimeUnit.MILLISECONDS)) {
            finish(Result.retry())
        }
        return outcome.get() ?: Result.retry()
    }

    private fun start() {
        val task = inputData.getString(FeedCheckScheduler.TASK_KEY)
        if (task == null) {
            finish(Result.success())
            return
        }
        // Fast path: if the app's shared FlutterEngine is already alive in
        // this process, dispatch directly onto its channel without booting a
        // second FlutterEngine or opening a second SQLite connection.
        val shared = TrellisEngineRegistry.activeAppEngine()
        if (shared != null) {
            ownsEngine = false
            val hostChannel = MethodChannel(
                shared.dartExecutor.binaryMessenger,
                TrellisEngineRegistry.HOST_CHANNEL,
            )
            channel = hostChannel
            hostChannel.invokeMethod("run", task, object : MethodChannel.Result {
                override fun success(result: Any?) {
                    val ok = result as? Boolean ?: true
                    finish(if (ok) Result.success() else Result.retry())
                }

                override fun error(code: String, msg: String?, details: Any?) {
                    finish(Result.retry())
                }

                override fun notImplemented() {
                    // Shared engine hasn't attached host handler yet; retry cleanly.
                    finish(Result.retry())
                }
            })
            return
        }

        // Cold background path: no UI engine exists in this process.
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationCompleteAsync(applicationContext, null, main) {
            if (isStopped) {
                finish(Result.success())
                return@ensureInitializationCompleteAsync
            }
            // Re-check in case MainActivity started while FlutterLoader initialized.
            if (TrellisEngineRegistry.activeAppEngine() != null) {
                start()
                return@ensureInitializationCompleteAsync
            }
            val e = FlutterEngine(applicationContext, null, false)
            engine = e
            ownsEngine = true
            TrellisEngineRegistry.registerBackgroundEngine(e)
            e.plugins.add(com.github.dart_lang.jni.JniPlugin())
            e.plugins.add(com.github.dart_lang.jni_flutter.JniFlutterPlugin())
            e.plugins.add(eu.simonbinder.sqlite3_flutter_libs.Sqlite3FlutterLibsPlugin())
            val ch = MethodChannel(e.dartExecutor.binaryMessenger, CHANNEL)
            channel = ch
            ch.setMethodCallHandler { call, result ->
                if (call.method == "done") {
                    result.success(null)
                    val ok = call.arguments as? Boolean ?: false
                    finish(if (ok) Result.success() else Result.retry())
                } else {
                    result.notImplemented()
                }
            }
            e.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT),
                listOf(task),
            )
        }
    }

    /// WorkManager stopped the work (time limit, Wi-Fi gone). The engine
    /// is torn down only once Dart has wound down.
    override fun onStopped() {
        main.post {
            val ch = channel
            if (ch == null) {
                finish(Result.retry())
                return@post
            }
            val giveUp = Runnable { finish(Result.retry()) }
            main.postDelayed(giveUp, STOP_GRACE_MS)
            ch.invokeMethod("stop", null, object : MethodChannel.Result {
                override fun success(result: Any?) = done()
                override fun error(code: String, msg: String?, details: Any?) = done()
                override fun notImplemented() = done()
                private fun done() {
                    main.removeCallbacks(giveUp)
                    finish(Result.retry())
                }
            })
        }
    }

    private fun destroyEngine() {
        main.post {
            if (ownsEngine) {
                channel?.setMethodCallHandler(null)
                engine?.let { TrellisEngineRegistry.unregisterBackgroundEngine(it) }
                engine?.destroy()
            }
            channel = null
            engine = null
            ownsEngine = false
        }
    }

    companion object {
        const val CHANNEL = "com.openhearth.trellis/feed_check_worker"
        const val ENTRYPOINT = "feedCheckMain"
        private const val STOP_GRACE_MS = 9_000L

        /// Past the system's own ten minutes, which stops the work first.
        private const val MAX_RUN_MS = 11 * 60_000L
    }
}
