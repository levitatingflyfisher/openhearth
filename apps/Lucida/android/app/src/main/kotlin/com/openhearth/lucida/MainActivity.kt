package com.openhearth.lucida

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Surface
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.openhearth.lucida/media_permissions"
        private const val VIDEO_TEXTURE_CHANNEL = "com.openhearth.lucida/video_texture"
        private const val MEDIA_PERMISSION_REQUEST_CODE = 4201
        private const val MAX_QUEUED_THUMBNAIL_TASKS = 8

        private fun daemonThreadFactory(prefix: String): ThreadFactory {
            val counter = AtomicInteger(1)
            return ThreadFactory { runnable ->
                Thread(runnable, "$prefix-${counter.getAndIncrement()}").apply {
                    isDaemon = true
                }
            }
        }
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private val videoSessions = mutableMapOf<Long, LucidaVideoTextureSession>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mediaPrepareExecutor: ExecutorService =
        Executors.newFixedThreadPool(2, daemonThreadFactory("lucida-mp-prepare"))
    private val mediaControlExecutor: ExecutorService =
        Executors.newSingleThreadExecutor(daemonThreadFactory("lucida-mp-ctrl"))
    private val mediaTeardownExecutor: ExecutorService =
        Executors.newCachedThreadPool(daemonThreadFactory("lucida-mp-teardown"))
    private val chunkPrefetchExecutor: ExecutorService =
        Executors.newFixedThreadPool(2, daemonThreadFactory("lucida-ksl3-prefetch"))
    private val vaultCryptoExecutor: ExecutorService =
        Executors.newFixedThreadPool(2, daemonThreadFactory("lucida-ksl3-crypto"))
    private val lifecycleEpoch = AtomicInteger(0)

    @Volatile
    private var engineAttached = false

    @Volatile
    private var activityPaused = false

    private var videoChannel: MethodChannel? = null
    private var permissionChannel: MethodChannel? = null

    private class CancellableThumbnailTask(
        private val action: () -> Unit,
        private val onDrop: () -> Unit,
    ) : Runnable {
        private val dropped = AtomicBoolean(false)

        override fun run() {
            if (dropped.get()) return
            action()
        }

        fun drop() {
            if (dropped.compareAndSet(false, true)) {
                onDrop()
            }
        }
    }

    // LIFO deque-backed bounded pool so fast scrolls decode the newest visible
    // video tiles first and drop stale off-screen requests automatically.
    private val thumbnailQueue = object : LinkedBlockingDeque<Runnable>() {
        override fun offer(e: Runnable): Boolean = offerFirst(e)
    }
    private val thumbnailExecutor = ThreadPoolExecutor(
        2,
        2,
        15L,
        TimeUnit.SECONDS,
        thumbnailQueue,
        daemonThreadFactory("lucida-thumb"),
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Route hardware volume rocker presses to media volume so unmuted
        // video volume is always directly controllable.
        volumeControlStream = AudioManager.STREAM_MUSIC
    }

    private fun requiredReadMediaPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    private fun replyOnce(
        replied: AtomicBoolean,
        result: MethodChannel.Result,
        value: Any?,
    ) {
        if (!replied.compareAndSet(false, true)) return
        if (!engineAttached || isFinishing || isDestroyed) return
        try {
            result.success(value)
        } catch (_: Exception) {
            // Engine detached between check and reply.
        }
    }

    private fun sendSessionEvent(payload: Map<String, Any>) {
        if (!engineAttached || isFinishing || isDestroyed) return
        val channel = videoChannel ?: return
        try {
            channel.invokeMethod("onSessionEvent", payload)
        } catch (_: Exception) {
            // Engine detached before event dispatch.
        }
    }

    private fun drainQueuedThumbnailTasks() {
        while (true) {
            val pending = thumbnailQueue.pollFirst() ?: break
            if (pending is CancellableThumbnailTask) {
                pending.drop()
            }
        }
    }

    private fun enqueueThumbnailTask(task: CancellableThumbnailTask) {
        while (thumbnailQueue.size >= MAX_QUEUED_THUMBNAIL_TASKS) {
            val stale = thumbnailQueue.pollLast() ?: break
            if (stale is CancellableThumbnailTask) {
                stale.drop()
            }
        }
        try {
            thumbnailExecutor.execute(task)
        } catch (_: RejectedExecutionException) {
            task.drop()
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        engineAttached = true
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val textureRegistry = flutterEngine.renderer
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager

        videoChannel = MethodChannel(messenger, VIDEO_TEXTURE_CHANNEL).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "create" -> {
                        @Suppress("UNCHECKED_CAST")
                        val params = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val session = LucidaVideoTextureSession(
                            textureRegistry = textureRegistry,
                            params = params,
                            prepareExecutor = mediaPrepareExecutor,
                            controlExecutor = mediaControlExecutor,
                            teardownExecutor = mediaTeardownExecutor,
                            prefetchExecutor = chunkPrefetchExecutor,
                            audioManager = audioManager,
                            mainHandler = mainHandler,
                            onEvent = ::sendSessionEvent,
                        )
                        if (!session.start(startPaused = activityPaused)) {
                            session.dispose()
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        videoSessions[session.textureId] = session
                        result.success(
                            mapOf(
                                "textureId" to session.textureId,
                                "videoWidth" to session.displayWidth,
                                "videoHeight" to session.displayHeight,
                            ),
                        )
                    }
                    "setMuted" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val id = (args["textureId"] as? Number)?.toLong()
                        val muted = (args["muted"] as? Boolean) ?: true
                        if (id != null) {
                            videoSessions[id]?.setMuted(muted)
                        }
                        result.success(null)
                    }
                    "setPlaying" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val id = (args["textureId"] as? Number)?.toLong()
                        val playing = (args["playing"] as? Boolean) ?: false
                        if (id != null) {
                            videoSessions[id]?.setPlaying(playing)
                        }
                        result.success(null)
                    }
                    "seekTo" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val id = (args["textureId"] as? Number)?.toLong()
                        val posMs = (args["positionMs"] as? Number)?.toInt() ?: 0
                        if (id != null) {
                            videoSessions[id]?.seekTo(posMs)
                        }
                        result.success(null)
                    }
                    "getPlaybackState" -> {
                        val id = (call.arguments as? Number)?.toLong()
                        val session = if (id != null) videoSessions[id] else null
                        if (session == null) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val replied = AtomicBoolean(false)
                        session.queryPlaybackStateAsync { state ->
                            mainHandler.post {
                                replyOnce(replied, result, state)
                            }
                        }
                    }
                    "dispose" -> {
                        val id = (call.arguments as? Number)?.toLong()
                        if (id != null) {
                            videoSessions.remove(id)?.dispose()
                        }
                        result.success(null)
                    }
                    "disposeLockedSessions" -> {
                        releaseLockedVideoSessions()
                        result.success(null)
                    }
                    "getCryptoDiagnostics" -> {
                        result.success(
                            mapOf(
                                "jcaAlgorithm" to ChaCha20Poly1305Compat.activeAlgorithmName,
                                "usesNativeJca" to ChaCha20Poly1305Compat.usesNativeJca,
                            ),
                        )
                    }
                    "upgradeLegacyBlobToKsl3" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val blobFilePath = args["blobFilePath"] as? String
                        val keyBytes = (args["keyBytes"] as? ByteArray)?.copyOf()
                        val assetId = args["assetId"] as? String
                        val enrichedMetaJson = args["metaJson"] as? String ?: "{}"
                        val chunkSize = (args["chunkSize"] as? Number)?.toInt() ?: (256 * 1024)
                        val replied = AtomicBoolean(false)
                        if (blobFilePath.isNullOrEmpty() ||
                            keyBytes == null ||
                            keyBytes.size != 32 ||
                            assetId.isNullOrEmpty()
                        ) {
                            keyBytes?.fill(0)
                            replyOnce(replied, result, false)
                            return@setMethodCallHandler
                        }
                        try {
                            vaultCryptoExecutor.execute {
                                var upgraded = false
                                try {
                                    upgraded = Ksl3NativeVaultCodec.upgradeLegacyBlobToKsl3(
                                        blobFilePath = blobFilePath,
                                        keyBytes = keyBytes,
                                        assetId = assetId,
                                        enrichedMetaJson = enrichedMetaJson,
                                        chunkSize = chunkSize,
                                    )
                                } catch (_: Throwable) {
                                    upgraded = false
                                } finally {
                                    keyBytes.fill(0)
                                }
                                mainHandler.post {
                                    replyOnce(replied, result, upgraded)
                                }
                            }
                        } catch (_: RejectedExecutionException) {
                            keyBytes.fill(0)
                            replyOnce(replied, result, false)
                        }
                    }
                    "sealFileToKsl3" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val sourceFilePath = args["sourceFilePath"] as? String
                        val destFilePath = args["destFilePath"] as? String
                        val keyBytes = (args["keyBytes"] as? ByteArray)?.copyOf()
                        val assetId = args["assetId"] as? String
                        val metaJson = args["metaJson"] as? String ?: "{}"
                        val chunkSize = (args["chunkSize"] as? Number)?.toInt() ?: (256 * 1024)
                        val replied = AtomicBoolean(false)
                        if (sourceFilePath.isNullOrEmpty() ||
                            destFilePath.isNullOrEmpty() ||
                            keyBytes == null ||
                            keyBytes.size != 32 ||
                            assetId.isNullOrEmpty()
                        ) {
                            keyBytes?.fill(0)
                            replyOnce(replied, result, false)
                            return@setMethodCallHandler
                        }
                        try {
                            vaultCryptoExecutor.execute {
                                var sealed = false
                                try {
                                    sealed = Ksl3NativeVaultCodec.sealFileToKsl3(
                                        sourceFilePath = sourceFilePath,
                                        destFilePath = destFilePath,
                                        keyBytes = keyBytes,
                                        assetId = assetId,
                                        headerMetaJson = metaJson,
                                        chunkSize = chunkSize,
                                    )
                                } catch (_: Throwable) {
                                    sealed = false
                                } finally {
                                    keyBytes.fill(0)
                                }
                                mainHandler.post {
                                    replyOnce(replied, result, sealed)
                                }
                            }
                        } catch (_: RejectedExecutionException) {
                            keyBytes.fill(0)
                            replyOnce(replied, result, false)
                        }
                    }
                    "extractVideoKeyFrame" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val sourcePath = args["sourcePath"] as? String
                        val videoBytes = (args["videoBytes"] as? ByteArray)?.copyOf()
                        val ksl3FilePath = args["ksl3FilePath"] as? String
                        val ksl3Key = (args["ksl3Key"] as? ByteArray)?.copyOf()
                        val ksl3AssetId = args["ksl3AssetId"] as? String
                        val maxWidth =
                            ((args["maxWidth"] as? Number)?.toInt() ?: 320).coerceIn(64, 960)
                        val epochAtEnqueue = lifecycleEpoch.get()
                        val replied = AtomicBoolean(false)

                        if (activityPaused || !engineAttached) {
                            videoBytes?.fill(0)
                            ksl3Key?.fill(0)
                            replyOnce(replied, result, null)
                            return@setMethodCallHandler
                        }

                        enqueueThumbnailTask(
                            CancellableThumbnailTask(
                                action = {
                                    var jpeg: ByteArray? = null
                                    try {
                                        if (!activityPaused &&
                                            engineAttached &&
                                            lifecycleEpoch.get() == epochAtEnqueue
                                        ) {
                                            jpeg = extractVideoKeyFrameBytes(
                                                sourcePath = sourcePath,
                                                videoBytes = videoBytes,
                                                ksl3FilePath = ksl3FilePath,
                                                ksl3Key = ksl3Key,
                                                ksl3AssetId = ksl3AssetId,
                                                maxWidth = maxWidth,
                                                cancelCheck = {
                                                    activityPaused ||
                                                        !engineAttached ||
                                                        lifecycleEpoch.get() != epochAtEnqueue
                                                },
                                            )
                                        }
                                    } finally {
                                        videoBytes?.fill(0)
                                        ksl3Key?.fill(0)
                                    }
                                    mainHandler.post {
                                        replyOnce(replied, result, jpeg)
                                    }
                                },
                                onDrop = {
                                    videoBytes?.fill(0)
                                    ksl3Key?.fill(0)
                                    mainHandler.post {
                                        replyOnce(replied, result, null)
                                    }
                                },
                            ),
                        )
                    }
                    else -> result.notImplemented()
                }
            }
        }

        permissionChannel = MethodChannel(messenger, CHANNEL).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestReadImagesPermission" -> {
                        val permissions = requiredReadMediaPermissions()
                        val allGranted = permissions.all {
                            ContextCompat.checkSelfPermission(this, it) ==
                                PackageManager.PERMISSION_GRANTED
                        }
                        if (allGranted) {
                            result.success("granted")
                            return@setMethodCallHandler
                        }
                        if (pendingPermissionResult != null) {
                            result.success("denied")
                            return@setMethodCallHandler
                        }
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            permissions,
                            MEDIA_PERMISSION_REQUEST_CODE,
                        )
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onPause() {
        activityPaused = true
        lifecycleEpoch.incrementAndGet()
        drainQueuedThumbnailTasks()
        for (session in videoSessions.values) {
            session.pauseForLifecycle()
        }
        super.onPause()
    }

    override fun onStop() {
        activityPaused = true
        lifecycleEpoch.incrementAndGet()
        drainQueuedThumbnailTasks()
        for (session in videoSessions.values) {
            session.pauseForLifecycle()
        }
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        activityPaused = false
        for (session in videoSessions.values) {
            session.resumeForLifecycle()
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        engineAttached = false
        lifecycleEpoch.incrementAndGet()
        drainQueuedThumbnailTasks()
        videoChannel?.setMethodCallHandler(null)
        videoChannel = null
        permissionChannel?.setMethodCallHandler(null)
        permissionChannel = null
        pendingPermissionResult = null
        releaseAllVideoSessions()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        engineAttached = false
        activityPaused = true
        lifecycleEpoch.incrementAndGet()
        drainQueuedThumbnailTasks()
        pendingPermissionResult = null
        releaseAllVideoSessions()
        thumbnailExecutor.shutdownNow()
        mediaPrepareExecutor.shutdownNow()
        mediaControlExecutor.shutdownNow()
        chunkPrefetchExecutor.shutdownNow()
        vaultCryptoExecutor.shutdownNow()
        mediaTeardownExecutor.shutdown()
        super.onDestroy()
    }

    private fun releaseLockedVideoSessions() {
        val lockedIds = videoSessions.entries
            .filter { it.value.isLocked }
            .map { it.key }
        for (id in lockedIds) {
            videoSessions.remove(id)?.dispose()
        }
    }

    private fun releaseAllVideoSessions() {
        val sessions = videoSessions.values.toList()
        videoSessions.clear()
        for (session in sessions) {
            session.dispose()
        }
    }

    private fun extractVideoKeyFrameBytes(
        sourcePath: String?,
        videoBytes: ByteArray?,
        ksl3FilePath: String?,
        ksl3Key: ByteArray?,
        ksl3AssetId: String?,
        maxWidth: Int,
        cancelCheck: () -> Boolean,
    ): ByteArray? {
        if (cancelCheck()) return null
        val retriever = MediaMetadataRetriever()
        var ds: MediaDataSource? = null
        var bitmap: Bitmap? = null
        try {
            if (!ksl3FilePath.isNullOrEmpty() &&
                ksl3Key != null &&
                ksl3Key.size == 32 &&
                !ksl3AssetId.isNullOrEmpty() &&
                File(ksl3FilePath).exists()
            ) {
                ds = ChunkedAeadMediaDataSource(
                    filePath = ksl3FilePath,
                    keyBytes = ksl3Key,
                    assetId = ksl3AssetId,
                    maxCachedChunks = 4,
                    prefetchExecutor = null,
                    externalCancelCheck = cancelCheck,
                )
                retriever.setDataSource(ds)
            } else if (videoBytes != null && videoBytes.isNotEmpty()) {
                ds = ByteArrayMediaDataSource(videoBytes)
                retriever.setDataSource(ds)
            } else if (!sourcePath.isNullOrEmpty() && File(sourcePath).exists()) {
                retriever.setDataSource(sourcePath)
            } else {
                return null
            }

            if (cancelCheck()) return null

            bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                retriever.getScaledFrameAtTime(
                    0L,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                    maxWidth,
                    maxWidth,
                )
            } else {
                val raw = retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                if (raw != null && raw.width > maxWidth) {
                    val ratio = maxWidth.toFloat() / raw.width.toFloat()
                    val scaledH = (raw.height * ratio).toInt().coerceAtLeast(1)
                    val scaled = Bitmap.createScaledBitmap(raw, maxWidth, scaledH, true)
                    if (scaled !== raw) raw.recycle()
                    scaled
                } else {
                    raw
                }
            }

            if (cancelCheck()) return null
            val bmp = bitmap ?: return null
            val out = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 82, out)
            return out.toByteArray()
        } catch (_: Exception) {
            return null
        } finally {
            if (ds is ChunkedAeadMediaDataSource) {
                ds.cancel()
            }
            try {
                bitmap?.recycle()
            } catch (_: Exception) {
            }
            try {
                retriever.release()
            } catch (_: Exception) {
            }
            try {
                ds?.close()
            } catch (_: Exception) {
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == MEDIA_PERMISSION_REQUEST_CODE) {
            val callback = pendingPermissionResult
            pendingPermissionResult = null
            if (callback != null && engineAttached) {
                val anyGranted = grantResults.any { it == PackageManager.PERMISSION_GRANTED }
                if (anyGranted) {
                    callback.success("granted")
                } else {
                    val primary = requiredReadMediaPermissions().first()
                    val canAskAgain = ActivityCompat.shouldShowRequestPermissionRationale(
                        this,
                        primary,
                    )
                    callback.success(if (canAskAgain) "denied" else "permanentlyDenied")
                }
            }
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}

private class ByteArrayMediaDataSource(
    private val data: ByteArray,
) : MediaDataSource() {
    private val cancelled = AtomicBoolean(false)

    fun cancel() {
        cancelled.set(true)
    }

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (cancelled.get()) return -1
        if (position < 0 || position >= data.size) return -1
        val remaining = (data.size - position).toInt()
        val toRead = minOf(size, remaining)
        System.arraycopy(data, position.toInt(), buffer, offset, toRead)
        return toRead
    }

    override fun getSize(): Long = data.size.toLong()

    override fun close() {
        cancelled.set(true)
        data.fill(0)
    }
}

/**
 * Non-blocking Android `MediaPlayer` + Flutter `SurfaceTexture` session.
 *
 * Invariant: ZERO `MediaPlayer` calls (`setDataSource`, `setSurface`,
 * `prepareAsync`, `start`, `pause`, `seekTo`, `setVolume`, `isPlaying`,
 * `currentPosition`, `duration`, `stop`, `reset`, `release`) ever execute on
 * the Android UI thread, and `stateLock` is NEVER held across any I/O or
 * Binder IPC call. As a result, `onPause`, `onStop`, `dispose`, and
 * `onDestroy` always return in < 1 ms and can never deadlock on native
 * `MediaPlayer::mLock`.
 */
private class LucidaVideoTextureSession(
    textureRegistry: TextureRegistry,
    params: Map<String, Any?>,
    private val prepareExecutor: ExecutorService,
    private val controlExecutor: ExecutorService,
    private val teardownExecutor: ExecutorService,
    private val prefetchExecutor: ExecutorService,
    private val audioManager: AudioManager?,
    private val mainHandler: Handler,
    private val onEvent: (Map<String, Any>) -> Unit,
) {
    private val textureEntry: TextureRegistry.SurfaceTextureEntry =
        textureRegistry.createSurfaceTexture()
    val textureId: Long = textureEntry.id()
    val isLocked: Boolean = (params["isLocked"] as? Boolean) ?: false

    private val sourcePath: String? = params["sourcePath"] as? String
    private val streamUrl: String? = params["streamUrl"] as? String
    private val ksl3FilePath: String? = params["ksl3FilePath"] as? String
    private var ksl3Key: ByteArray? = (params["ksl3Key"] as? ByteArray)?.copyOf()
    private val ksl3AssetId: String? = params["ksl3AssetId"] as? String
    private var videoBytes: ByteArray? = (params["videoBytes"] as? ByteArray)?.copyOf()

    private val looping: Boolean = (params["looping"] as? Boolean) ?: true
    private val stateLock = Any()

    @Volatile
    private var desiredPlaying: Boolean = (params["autoPlay"] as? Boolean) ?: true

    @Volatile
    private var isMuted: Boolean = (params["muted"] as? Boolean) ?: true

    @Volatile
    private var pendingSeekMs: Int? = null

    private var mediaPlayer: MediaPlayer? = null
    private var surface: Surface? = null
    private var dataSource: MediaDataSource? = null

    @Volatile
    private var audioFocusRequest: AudioFocusRequest? = null

    @Volatile
    private var prepared = false

    @Volatile
    private var hasError = false

    @Volatile
    private var lastErrorCode = 0

    @Volatile
    private var disposed = false

    @Volatile
    private var pausedByLifecycle = false

    @Volatile
    private var wasPlayingBeforeLifecyclePause = false

    @Volatile
    private var rawWidth = 0

    @Volatile
    private var rawHeight = 0

    @Volatile
    private var lastPositionMs = 0

    @Volatile
    private var lastDurationMs = 0

    @Volatile
    private var lastIsPlaying = false

    val displayWidth: Int
        get() = rawWidth

    val displayHeight: Int
        get() = rawHeight

    private fun hasValidSource(): Boolean {
        val key = synchronized(stateLock) { ksl3Key }
        if (!ksl3FilePath.isNullOrEmpty() &&
            key != null &&
            key.size == 32 &&
            !ksl3AssetId.isNullOrEmpty() &&
            File(ksl3FilePath).exists()
        ) {
            return true
        }
        if (!streamUrl.isNullOrEmpty()) return true
        val bytes = synchronized(stateLock) { videoBytes }
        if (bytes != null && bytes.isNotEmpty()) return true
        return !sourcePath.isNullOrEmpty() && File(sourcePath).exists()
    }

    fun start(startPaused: Boolean = false): Boolean {
        if (disposed || !hasValidSource()) return false
        pausedByLifecycle = startPaused

        val st = textureEntry.surfaceTexture()
        val boundSurface = Surface(st)
        synchronized(stateLock) {
            if (disposed) {
                boundSurface.release()
                return false
            }
            surface = boundSurface
        }

        try {
            prepareExecutor.execute {
                prepareOnWorker(boundSurface)
            }
        } catch (_: RejectedExecutionException) {
            hasError = true
            return false
        }
        return true
    }

    private fun prepareOnWorker(boundSurface: Surface) {
        val localKey: ByteArray?
        val ownedBytes: ByteArray?
        synchronized(stateLock) {
            if (disposed) return
            localKey = ksl3Key
            ksl3Key = null
            ownedBytes = videoBytes
            videoBytes = null
        }

        val mp = MediaPlayer()
        var createdDs: MediaDataSource? = null
        try {
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build(),
            )

            if (!ksl3FilePath.isNullOrEmpty() &&
                localKey != null &&
                localKey.size == 32 &&
                !ksl3AssetId.isNullOrEmpty()
            ) {
                createdDs = ChunkedAeadMediaDataSource(
                    filePath = ksl3FilePath,
                    keyBytes = localKey,
                    assetId = ksl3AssetId,
                    maxCachedChunks = Ksl3ChunkReader.DEFAULT_MAX_CACHED_CHUNKS,
                    prefetchExecutor = prefetchExecutor,
                    externalCancelCheck = { disposed },
                )
            } else if (ownedBytes != null && ownedBytes.isNotEmpty()) {
                createdDs = ByteArrayMediaDataSource(ownedBytes)
            }

            // Register dataSource BEFORE setDataSource() so a concurrent
            // dispose() immediately cancels in-flight header/moov reads.
            if (createdDs != null) {
                var abortBeforeDataSource = false
                synchronized(stateLock) {
                    if (disposed || surface !== boundSurface) {
                        abortBeforeDataSource = true
                    } else {
                        dataSource = createdDs
                    }
                }
                if (abortBeforeDataSource) {
                    releaseResourcesAsync(mp, createdDs, null)
                    return
                }
                mp.setDataSource(createdDs)
            } else if (!streamUrl.isNullOrEmpty()) {
                mp.setDataSource(streamUrl)
            } else if (!sourcePath.isNullOrEmpty() && File(sourcePath).exists()) {
                mp.setDataSource(sourcePath)
            } else {
                hasError = true
                releaseResourcesAsync(mp, createdDs, null)
                return
            }

            if (disposed) {
                releaseResourcesAsync(mp, createdDs, null)
                return
            }

            mp.isLooping = looping
            mp.setOnVideoSizeChangedListener { _, w, h ->
                if (!disposed && w > 0 && h > 0) {
                    rawWidth = w
                    rawHeight = h
                    mainHandler.post {
                        if (!disposed) {
                            try {
                                textureEntry.surfaceTexture().setDefaultBufferSize(w, h)
                            } catch (_: Exception) {
                            }
                            onEvent(
                                mapOf(
                                    "type" to "videoSize",
                                    "textureId" to textureId,
                                    "videoWidth" to w,
                                    "videoHeight" to h,
                                ),
                            )
                        }
                    }
                }
            }
            mp.setOnPreparedListener { player ->
                if (disposed) {
                    releaseResourcesAsync(player, null, null)
                    return@setOnPreparedListener
                }
                // Run all MediaPlayer setup calls off the main UI thread so
                // native MediaPlayer::mLock can never block a UI frame.
                executeControl {
                    handlePreparedOnWorker(player)
                }
            }
            mp.setOnErrorListener { _, what, _ ->
                prepared = false
                hasError = true
                lastErrorCode = what
                lastIsPlaying = false
                mainHandler.post {
                    if (!disposed) {
                        onEvent(
                            mapOf(
                                "type" to "error",
                                "textureId" to textureId,
                                "errorCode" to what,
                            ),
                        )
                    }
                }
                true
            }

            // CRITICAL: Call setSurface() OUTSIDE stateLock so UI-thread
            // onPause/onStop/dispose can never deadlock against SurfaceFlinger.
            mp.setSurface(boundSurface)

            var abortBeforePrepare = false
            synchronized(stateLock) {
                if (disposed || surface !== boundSurface) {
                    if (dataSource === createdDs) dataSource = null
                    abortBeforePrepare = true
                } else {
                    mediaPlayer = mp
                }
            }
            if (abortBeforePrepare) {
                releaseResourcesAsync(mp, createdDs, null)
                return
            }
            mp.prepareAsync()
        } catch (_: Exception) {
            hasError = true
            prepared = false
            synchronized(stateLock) {
                if (mediaPlayer === mp) mediaPlayer = null
                if (dataSource === createdDs) dataSource = null
            }
            releaseResourcesAsync(mp, createdDs, null)
        } finally {
            localKey?.fill(0)
            if (createdDs == null) {
                ownedBytes?.fill(0)
            }
        }
    }

    private fun handlePreparedOnWorker(player: MediaPlayer) {
        if (disposed) {
            releaseResourcesAsync(player, null, null)
            return
        }
        val activePlayer = synchronized(stateLock) { mediaPlayer }
        if (activePlayer !== player) {
            releaseResourcesAsync(player, null, null)
            return
        }
        try {
            val w = player.videoWidth
            val h = player.videoHeight
            val dur = player.duration.coerceAtLeast(0)
            if (w > 0 && h > 0) {
                rawWidth = w
                rawHeight = h
            }
            lastDurationMs = dur
            prepared = true
            hasError = false

            applyVolumeOnWorker(player)

            val seekTarget = pendingSeekMs
            pendingSeekMs = null
            if (seekTarget != null) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        player.seekTo(seekTarget.toLong().coerceAtLeast(0L), MediaPlayer.SEEK_CLOSEST_SYNC)
                    } else {
                        player.seekTo(seekTarget.coerceAtLeast(0))
                    }
                } catch (_: IllegalStateException) {
                }
            }

            var started = false
            if (desiredPlaying && !pausedByLifecycle && !disposed) {
                if (!isMuted) {
                    requestAudioFocusOnWorker()
                }
                if (desiredPlaying && !pausedByLifecycle && !disposed) {
                    try {
                        player.start()
                        started = true
                    } catch (_: IllegalStateException) {
                    }
                } else {
                    abandonAudioFocusOnWorker()
                    if (desiredPlaying && pausedByLifecycle && !disposed) {
                        wasPlayingBeforeLifecyclePause = true
                    }
                }
            } else if (desiredPlaying && pausedByLifecycle && !disposed) {
                wasPlayingBeforeLifecyclePause = true
            }
            lastIsPlaying = started

            mainHandler.post {
                if (!disposed) {
                    if (rawWidth > 0 && rawHeight > 0) {
                        try {
                            textureEntry.surfaceTexture().setDefaultBufferSize(rawWidth, rawHeight)
                        } catch (_: Exception) {
                        }
                    }
                    onEvent(
                        mapOf(
                            "type" to "prepared",
                            "textureId" to textureId,
                            "videoWidth" to rawWidth,
                            "videoHeight" to rawHeight,
                            "durationMs" to lastDurationMs,
                            "isPlaying" to lastIsPlaying,
                            "muted" to isMuted,
                        ),
                    )
                }
            }
        } catch (_: Exception) {
            // Player was concurrently disposed during prepare completion.
        }
    }

    private fun executeControl(block: () -> Unit) {
        if (disposed) return
        try {
            controlExecutor.execute(block)
        } catch (_: RejectedExecutionException) {
            // Activity shutting down; ignore non-teardown control commands.
        }
    }

    private fun applyVolumeOnWorker(player: MediaPlayer) {
        if (disposed) return
        val muted = isMuted
        val vol = if (muted) 0.0f else 1.0f
        try {
            player.setVolume(vol, vol)
        } catch (_: IllegalStateException) {
        }
        if (muted) {
            abandonAudioFocusOnWorker()
        } else if (desiredPlaying && !pausedByLifecycle) {
            requestAudioFocusOnWorker()
        }
    }

    private fun requestAudioFocusOnWorker() {
        val am = audioManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = audioFocusRequest ?: AudioFocusRequest.Builder(
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                )
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build(),
                    )
                    .setAcceptsDelayedFocusGain(false)
                    .setWillPauseWhenDucked(false)
                    .build()
                    .also { audioFocusRequest = it }
                am.requestAudioFocus(req)
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    null,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                )
            }
        } catch (_: Exception) {
        }
    }

    private fun abandonAudioFocusOnWorker() {
        val am = audioManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = audioFocusRequest
                if (req != null) {
                    am.abandonAudioFocusRequest(req)
                }
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(null)
            }
        } catch (_: Exception) {
        }
    }

    fun pauseForLifecycle() {
        if (disposed) return
        pausedByLifecycle = true
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared) return
        executeControl {
            if (disposed || !pausedByLifecycle) return@executeControl
            try {
                if (mp.isPlaying) {
                    wasPlayingBeforeLifecyclePause = true
                    mp.pause()
                    lastIsPlaying = false
                }
            } catch (_: Exception) {
            }
            abandonAudioFocusOnWorker()
        }
    }

    fun resumeForLifecycle() {
        if (disposed) return
        pausedByLifecycle = false
        if (!wasPlayingBeforeLifecyclePause && !desiredPlaying) return
        wasPlayingBeforeLifecyclePause = false
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared || !desiredPlaying) return
        executeControl {
            if (disposed || pausedByLifecycle || !desiredPlaying) return@executeControl
            try {
                applyVolumeOnWorker(mp)
                if (!mp.isPlaying) {
                    mp.start()
                }
                lastIsPlaying = true
            } catch (_: Exception) {
            }
        }
    }

    fun setMuted(muted: Boolean) {
        isMuted = muted
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared || disposed) return
        executeControl {
            if (!prepared || disposed) return@executeControl
            applyVolumeOnWorker(mp)
        }
    }

    fun setPlaying(play: Boolean) {
        desiredPlaying = play
        if (!play) {
            wasPlayingBeforeLifecyclePause = false
        }
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared || disposed) return
        executeControl {
            if (!prepared || disposed) return@executeControl
            val shouldPlay = desiredPlaying
            try {
                if (shouldPlay && !pausedByLifecycle) {
                    applyVolumeOnWorker(mp)
                    if (!mp.isPlaying) {
                        mp.start()
                    }
                    lastIsPlaying = true
                } else if (!shouldPlay) {
                    if (mp.isPlaying) {
                        mp.pause()
                    }
                    lastIsPlaying = false
                    abandonAudioFocusOnWorker()
                }
            } catch (_: Exception) {
            }
        }
    }

    fun seekTo(positionMs: Int) {
        val target = positionMs.coerceAtLeast(0)
        val mp = synchronized(stateLock) { mediaPlayer }
        if (mp == null || !prepared || disposed) {
            pendingSeekMs = target
            return
        }
        lastPositionMs = target
        executeControl {
            if (!prepared || disposed) return@executeControl
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    mp.seekTo(target.toLong(), MediaPlayer.SEEK_CLOSEST_SYNC)
                } else {
                    mp.seekTo(target)
                }
            } catch (_: Exception) {
            }
        }
    }

    fun queryPlaybackStateAsync(onResult: (Map<String, Any>) -> Unit) {
        val mp = synchronized(stateLock) { mediaPlayer }
        if (mp == null || !prepared || disposed || pausedByLifecycle) {
            onResult(cachedStateMap())
            return
        }
        try {
            controlExecutor.execute {
                if (disposed || !prepared || pausedByLifecycle) {
                    onResult(cachedStateMap())
                    return@execute
                }
                val playing = try {
                    mp.isPlaying
                } catch (_: Exception) {
                    false
                }
                val pos = try {
                    mp.currentPosition.coerceAtLeast(0)
                } catch (_: Exception) {
                    lastPositionMs
                }
                val dur = try {
                    mp.duration.coerceAtLeast(0)
                } catch (_: Exception) {
                    lastDurationMs
                }
                lastIsPlaying = playing
                lastPositionMs = pos
                if (dur > 0) lastDurationMs = dur
                onResult(
                    mapOf(
                        "isPlaying" to playing,
                        "positionMs" to pos,
                        "durationMs" to lastDurationMs,
                        "muted" to isMuted,
                        "videoWidth" to displayWidth,
                        "videoHeight" to displayHeight,
                        "prepared" to true,
                        "hasError" to false,
                        "errorCode" to 0,
                    ),
                )
            }
        } catch (_: RejectedExecutionException) {
            onResult(cachedStateMap())
        }
    }

    private fun cachedStateMap(): Map<String, Any> = mapOf(
        "isPlaying" to (lastIsPlaying && !pausedByLifecycle && !disposed),
        "positionMs" to (if (prepared) lastPositionMs else (pendingSeekMs ?: 0)),
        "durationMs" to lastDurationMs,
        "muted" to isMuted,
        "videoWidth" to displayWidth,
        "videoHeight" to displayHeight,
        "prepared" to (prepared && !disposed),
        "hasError" to hasError,
        "errorCode" to lastErrorCode,
    )

    private fun releaseResourcesAsync(
        player: MediaPlayer?,
        ds: MediaDataSource?,
        surf: Surface?,
    ) {
        // Cancel data source lock-free BEFORE dispatching so MediaPlayer.stop()
        // and release() never wait on readAt() loops.
        when (ds) {
            is ChunkedAeadMediaDataSource -> ds.cancel()
            is ByteArrayMediaDataSource -> ds.cancel()
        }
        if (player == null && ds == null && surf == null) return
        val cleanup = Runnable {
            abandonAudioFocusOnWorker()
            try {
                player?.setSurface(null)
            } catch (_: Exception) {
            }
            try {
                player?.stop()
            } catch (_: Exception) {
            }
            try {
                player?.reset()
            } catch (_: Exception) {
            }
            try {
                player?.release()
            } catch (_: Exception) {
            }
            try {
                surf?.release()
            } catch (_: Exception) {
            }
            try {
                ds?.close()
            } catch (_: Exception) {
            }
        }
        try {
            teardownExecutor.execute(cleanup)
        } catch (_: RejectedExecutionException) {
            // NEVER run MediaPlayer.release() synchronously on the UI thread!
            Thread(cleanup, "lucida-mp-teardown-fallback").apply {
                isDaemon = true
                start()
            }
        }
    }

    fun dispose() {
        val player: MediaPlayer?
        val ds: MediaDataSource?
        val surf: Surface?
        val pendingKey: ByteArray?
        val pendingBytes: ByteArray?
        synchronized(stateLock) {
            if (disposed) return
            disposed = true
            prepared = false
            pausedByLifecycle = true
            wasPlayingBeforeLifecyclePause = false
            lastIsPlaying = false
            player = mediaPlayer
            mediaPlayer = null
            ds = dataSource
            dataSource = null
            surf = surface
            surface = null
            pendingKey = ksl3Key
            ksl3Key = null
            pendingBytes = videoBytes
            videoBytes = null
        }
        pendingKey?.fill(0)
        pendingBytes?.fill(0)

        // Cancel encrypted reader immediately (lock-free, < 0.05 ms) so any
        // in-flight prepareAsync / readAt aborts instantly.
        when (ds) {
            is ChunkedAeadMediaDataSource -> ds.cancel()
            is ByteArrayMediaDataSource -> ds.cancel()
        }

        // Release Flutter's SurfaceTextureEntry on the main thread (non-blocking).
        try {
            textureEntry.release()
        } catch (_: Exception) {
        }

        // Dispatch ALL native MediaPlayer/Surface/RandomAccessFile teardown
        // asynchronously onto the background teardown pool.
        releaseResourcesAsync(player, ds, surf)
    }
}
