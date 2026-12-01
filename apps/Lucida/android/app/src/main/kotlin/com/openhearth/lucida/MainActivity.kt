package com.openhearth.lucida

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.AudioAttributes
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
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
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private val videoSessions = mutableMapOf<Long, LucidaVideoTextureSession>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val mediaPrepareExecutor: ExecutorService = Executors.newFixedThreadPool(2)
    private val mediaReleaseExecutor: ExecutorService = Executors.newSingleThreadExecutor()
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
    )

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
                            releaseExecutor = mediaReleaseExecutor,
                            mainHandler = mainHandler,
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
                        val state = if (id != null) videoSessions[id]?.playbackState() else null
                        result.success(state)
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
        mediaReleaseExecutor.shutdown()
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
    ): ByteArray? {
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

            val bmp = bitmap ?: return null
            val out = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.JPEG, 82, out)
            return out.toByteArray()
        } catch (_: Exception) {
            return null
        } finally {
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
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position < 0 || position >= data.size) return -1
        val remaining = (data.size - position).toInt()
        val toRead = minOf(size, remaining)
        System.arraycopy(data, position.toInt(), buffer, offset, toRead)
        return toRead
    }

    override fun getSize(): Long = data.size.toLong()

    override fun close() {
        data.fill(0)
    }
}

private class LucidaVideoTextureSession(
    textureRegistry: TextureRegistry,
    params: Map<String, Any?>,
    private val prepareExecutor: ExecutorService,
    private val releaseExecutor: ExecutorService,
    private val mainHandler: Handler,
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

        // Set up MediaDataSource and MediaPlayer off the main UI thread so
        // probing MP4 headers / moov atoms never causes frame drops or ANRs.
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
                )
                mp.setDataSource(createdDs)
            } else if (!streamUrl.isNullOrEmpty()) {
                mp.setDataSource(streamUrl)
            } else if (ownedBytes != null && ownedBytes.isNotEmpty()) {
                createdDs = ByteArrayMediaDataSource(ownedBytes)
                mp.setDataSource(createdDs)
            } else if (!sourcePath.isNullOrEmpty() && File(sourcePath).exists()) {
                mp.setDataSource(sourcePath)
            } else {
                hasError = true
                releasePlayerAsync(mp, createdDs)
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
                        }
                    }
                }
            }
            mp.setOnPreparedListener { player ->
                if (disposed) {
                    releasePlayerAsync(player, null)
                    return@setOnPreparedListener
                }
                prepared = true
                hasError = false
                if (player.videoWidth > 0 && player.videoHeight > 0) {
                    rawWidth = player.videoWidth
                    rawHeight = player.videoHeight
                    try {
                        textureEntry.surfaceTexture().setDefaultBufferSize(rawWidth, rawHeight)
                    } catch (_: Exception) {
                    }
                }
                applyVolume()
                val seekTarget = pendingSeekMs
                pendingSeekMs = null
                if (seekTarget != null) {
                    try {
                        player.seekTo(seekTarget.coerceAtLeast(0))
                    } catch (_: IllegalStateException) {
                    }
                }
                if (desiredPlaying && !pausedByLifecycle) {
                    try {
                        player.start()
                    } catch (_: IllegalStateException) {
                    }
                } else if (desiredPlaying && pausedByLifecycle) {
                    wasPlayingBeforeLifecyclePause = true
                }
            }
            mp.setOnErrorListener { _, what, _ ->
                prepared = false
                hasError = true
                lastErrorCode = what
                true
            }

            synchronized(stateLock) {
                if (disposed || surface !== boundSurface) {
                    releasePlayerAsync(mp, createdDs)
                    return
                }
                dataSource = createdDs
                mediaPlayer = mp
                mp.setSurface(boundSurface)
            }
            mp.prepareAsync()
        } catch (_: Exception) {
            hasError = true
            prepared = false
            synchronized(stateLock) {
                if (mediaPlayer === mp) mediaPlayer = null
                if (dataSource === createdDs) dataSource = null
            }
            releasePlayerAsync(mp, createdDs)
        } finally {
            localKey?.fill(0)
            if (createdDs == null) {
                ownedBytes?.fill(0)
            }
        }
    }

    fun pauseForLifecycle() {
        if (disposed) return
        pausedByLifecycle = true
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared) return
        try {
            if (mp.isPlaying) {
                wasPlayingBeforeLifecyclePause = true
                mp.pause()
            }
        } catch (_: IllegalStateException) {
        }
    }

    fun resumeForLifecycle() {
        if (disposed) return
        pausedByLifecycle = false
        if (!wasPlayingBeforeLifecyclePause && !desiredPlaying) return
        wasPlayingBeforeLifecyclePause = false
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared || !desiredPlaying) return
        try {
            if (!mp.isPlaying) {
                mp.start()
            }
        } catch (_: IllegalStateException) {
        }
    }

    fun setMuted(muted: Boolean) {
        isMuted = muted
        applyVolume()
    }

    fun setPlaying(play: Boolean) {
        desiredPlaying = play
        if (!play) {
            wasPlayingBeforeLifecyclePause = false
        }
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared || disposed) return
        try {
            if (play && !mp.isPlaying && !pausedByLifecycle) {
                mp.start()
            } else if (!play && mp.isPlaying) {
                mp.pause()
            }
        } catch (_: IllegalStateException) {
        }
    }

    fun seekTo(positionMs: Int) {
        val target = positionMs.coerceAtLeast(0)
        val mp = synchronized(stateLock) { mediaPlayer }
        if (mp == null || !prepared || disposed) {
            pendingSeekMs = target
            return
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                mp.seekTo(target.toLong(), MediaPlayer.SEEK_CLOSEST_SYNC)
            } else {
                mp.seekTo(target)
            }
        } catch (_: IllegalStateException) {
        }
    }

    fun playbackState(): Map<String, Any> {
        val mp = synchronized(stateLock) { mediaPlayer }
        return if (mp != null && prepared && !disposed) {
            val playing = try {
                mp.isPlaying
            } catch (_: IllegalStateException) {
                false
            }
            val pos = try {
                mp.currentPosition
            } catch (_: IllegalStateException) {
                0
            }
            val dur = try {
                mp.duration
            } catch (_: IllegalStateException) {
                0
            }
            mapOf(
                "isPlaying" to playing,
                "positionMs" to pos,
                "durationMs" to dur,
                "muted" to isMuted,
                "videoWidth" to displayWidth,
                "videoHeight" to displayHeight,
                "prepared" to true,
                "hasError" to false,
                "errorCode" to 0,
            )
        } else {
            mapOf(
                "isPlaying" to false,
                "positionMs" to (pendingSeekMs ?: 0),
                "durationMs" to 0,
                "muted" to isMuted,
                "videoWidth" to displayWidth,
                "videoHeight" to displayHeight,
                "prepared" to false,
                "hasError" to hasError,
                "errorCode" to lastErrorCode,
            )
        }
    }

    private fun applyVolume() {
        val vol = if (isMuted) 0f else 1f
        val mp = synchronized(stateLock) { mediaPlayer } ?: return
        if (!prepared || disposed) return
        try {
            mp.setVolume(vol, vol)
        } catch (_: IllegalStateException) {
        }
    }

    private fun releasePlayerAsync(
        player: MediaPlayer?,
        ds: MediaDataSource?,
    ) {
        if (player == null && ds == null) return
        val cleanup = Runnable {
            try {
                player?.setSurface(null)
            } catch (_: Exception) {
            }
            try {
                player?.stop()
            } catch (_: Exception) {
            }
            try {
                player?.release()
            } catch (_: Exception) {
            }
            try {
                ds?.close()
            } catch (_: Exception) {
            }
        }
        try {
            releaseExecutor.execute(cleanup)
        } catch (_: RejectedExecutionException) {
            cleanup.run()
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
        try {
            player?.setSurface(null)
        } catch (_: Exception) {
        }
        try {
            surf?.release()
        } catch (_: Exception) {
        }
        try {
            textureEntry.release()
        } catch (_: Exception) {
        }
        releasePlayerAsync(player, ds)
    }
}
