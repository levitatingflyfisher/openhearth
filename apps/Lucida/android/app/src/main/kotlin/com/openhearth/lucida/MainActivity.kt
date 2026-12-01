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
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.openhearth.lucida/media_permissions"
        private const val VIDEO_TEXTURE_CHANNEL = "com.openhearth.lucida/video_texture"
        private const val MEDIA_PERMISSION_REQUEST_CODE = 4201
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private val videoSessions = mutableMapOf<Long, LucidaVideoTextureSession>()
    private val thumbnailExecutor = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val textureRegistry = flutterEngine.renderer

        MethodChannel(messenger, VIDEO_TEXTURE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "create" -> {
                        @Suppress("UNCHECKED_CAST")
                        val params = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val session = LucidaVideoTextureSession(textureRegistry, params)
                        if (!session.start()) {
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
                    "extractVideoKeyFrame" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                        val sourcePath = args["sourcePath"] as? String
                        val videoBytes = (args["videoBytes"] as? ByteArray)?.copyOf()
                        val maxWidth = ((args["maxWidth"] as? Number)?.toInt() ?: 320).coerceIn(64, 960)
                        thumbnailExecutor.execute {
                            val jpeg = extractVideoKeyFrameBytes(sourcePath, videoBytes, maxWidth)
                            videoBytes?.fill(0)
                            mainHandler.post {
                                result.success(jpeg)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(messenger, CHANNEL)
            .setMethodCallHandler { call, result ->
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

    override fun onDestroy() {
        thumbnailExecutor.shutdownNow()
        val sessions = videoSessions.values.toList()
        videoSessions.clear()
        for (session in sessions) {
            session.dispose()
        }
        super.onDestroy()
    }

    private fun extractVideoKeyFrameBytes(
        sourcePath: String?,
        videoBytes: ByteArray?,
        maxWidth: Int,
    ): ByteArray? {
        val retriever = MediaMetadataRetriever()
        var ds: ByteArrayMediaDataSource? = null
        var bitmap: Bitmap? = null
        try {
            if (videoBytes != null && videoBytes.isNotEmpty()) {
                ds = ByteArrayMediaDataSource(videoBytes.copyOf())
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
            if (callback != null) {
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
) {
    private val textureEntry: TextureRegistry.SurfaceTextureEntry =
        textureRegistry.createSurfaceTexture()
    val textureId: Long = textureEntry.id()

    private val sourcePath: String? = params["sourcePath"] as? String
    private val videoBytes: ByteArray? = (params["videoBytes"] as? ByteArray)?.copyOf()
    private val autoPlay: Boolean = (params["autoPlay"] as? Boolean) ?: true
    private var isMuted: Boolean = (params["muted"] as? Boolean) ?: true
    private val looping: Boolean = (params["looping"] as? Boolean) ?: true

    private var mediaPlayer: MediaPlayer? = null
    private var surface: Surface? = null
    private var dataSource: ByteArrayMediaDataSource? = null
    private var prepared = false
    private var disposed = false
    private var rotationDegrees = 0
    private var rawWidth = 0
    private var rawHeight = 0

    val displayWidth: Int
        get() = if (rotationDegrees == 90 || rotationDegrees == 270) rawHeight else rawWidth

    val displayHeight: Int
        get() = if (rotationDegrees == 90 || rotationDegrees == 270) rawWidth else rawHeight

    private fun probeRotationAndSize() {
        val retriever = MediaMetadataRetriever()
        try {
            if (videoBytes != null && videoBytes.isNotEmpty()) {
                retriever.setDataSource(ByteArrayMediaDataSource(videoBytes.copyOf()))
            } else if (!sourcePath.isNullOrEmpty() && File(sourcePath).exists()) {
                retriever.setDataSource(sourcePath)
            } else {
                return
            }
            rotationDegrees = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            rawWidth = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull() ?: 0
            rawHeight = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull() ?: 0
        } catch (_: Exception) {
            // Fall back to MediaPlayer size callbacks when metadata is unavailable.
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    fun start(): Boolean {
        if (disposed) return false
        probeRotationAndSize()

        val st = textureEntry.surfaceTexture()
        if (rawWidth > 0 && rawHeight > 0) {
            st.setDefaultBufferSize(rawWidth, rawHeight)
        }
        val boundSurface = Surface(st)
        surface = boundSurface

        val mp = MediaPlayer()
        return try {
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .build(),
            )
            if (videoBytes != null && videoBytes.isNotEmpty()) {
                val ds = ByteArrayMediaDataSource(videoBytes.copyOf())
                dataSource = ds
                mp.setDataSource(ds)
            } else if (!sourcePath.isNullOrEmpty() && File(sourcePath).exists()) {
                mp.setDataSource(sourcePath)
            } else {
                mp.release()
                return false
            }
            mp.setSurface(boundSurface)
            mp.isLooping = looping
            mp.setOnVideoSizeChangedListener { _, w, h ->
                if (!disposed && w > 0 && h > 0) {
                    rawWidth = w
                    rawHeight = h
                    textureEntry.surfaceTexture().setDefaultBufferSize(w, h)
                }
            }
            mp.setOnPreparedListener { player ->
                if (disposed) {
                    player.release()
                    return@setOnPreparedListener
                }
                prepared = true
                if (player.videoWidth > 0 && player.videoHeight > 0) {
                    rawWidth = player.videoWidth
                    rawHeight = player.videoHeight
                    textureEntry.surfaceTexture().setDefaultBufferSize(rawWidth, rawHeight)
                }
                applyVolume()
                if (autoPlay) {
                    player.start()
                }
            }
            mp.setOnErrorListener { _, _, _ ->
                prepared = false
                true
            }
            mediaPlayer = mp
            mp.prepareAsync()
            true
        } catch (_: Exception) {
            mp.release()
            false
        }
    }

    fun setMuted(muted: Boolean) {
        isMuted = muted
        applyVolume()
    }

    fun setPlaying(play: Boolean) {
        val mp = mediaPlayer ?: return
        if (!prepared || disposed) return
        try {
            if (play && !mp.isPlaying) {
                mp.start()
            } else if (!play && mp.isPlaying) {
                mp.pause()
            }
        } catch (_: IllegalStateException) {
        }
    }

    fun seekTo(positionMs: Int) {
        val mp = mediaPlayer ?: return
        if (!prepared || disposed) return
        try {
            mp.seekTo(positionMs.coerceAtLeast(0))
        } catch (_: IllegalStateException) {
        }
    }

    fun playbackState(): Map<String, Any> {
        val mp = mediaPlayer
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
            )
        } else {
            mapOf(
                "isPlaying" to false,
                "positionMs" to 0,
                "durationMs" to 0,
                "muted" to isMuted,
                "videoWidth" to displayWidth,
                "videoHeight" to displayHeight,
                "prepared" to false,
            )
        }
    }

    private fun applyVolume() {
        val vol = if (isMuted) 0f else 1f
        try {
            mediaPlayer?.setVolume(vol, vol)
        } catch (_: IllegalStateException) {
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        prepared = false
        try {
            mediaPlayer?.setSurface(null)
        } catch (_: Exception) {
        }
        try {
            mediaPlayer?.stop()
        } catch (_: Exception) {
        }
        try {
            mediaPlayer?.release()
        } catch (_: Exception) {
        }
        mediaPlayer = null
        try {
            dataSource?.close()
        } catch (_: Exception) {
        }
        dataSource = null
        try {
            surface?.release()
        } catch (_: Exception) {
        }
        surface = null
        try {
            textureEntry.release()
        } catch (_: Exception) {
        }
        videoBytes?.fill(0)
    }
}
