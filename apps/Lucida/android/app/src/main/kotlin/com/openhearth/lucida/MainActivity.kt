package com.openhearth.lucida

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.os.Build
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.openhearth.lucida/media_permissions"
        private const val VIDEO_VIEW_TYPE = "com.openhearth.lucida/video_view"
        private const val MEDIA_PERMISSION_REQUEST_CODE = 4201
    }

    private var pendingPermissionResult: MethodChannel.Result? = null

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

        flutterEngine.platformViewsController.registry.registerViewFactory(
            VIDEO_VIEW_TYPE,
            LucidaVideoPlatformViewFactory(messenger),
        )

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

private class LucidaVideoPlatformViewFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        @Suppress("UNCHECKED_CAST")
        val params = args as? Map<String, Any?> ?: emptyMap()
        return LucidaLocalVideoPlatformView(context, messenger, viewId, params)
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

private class LucidaLocalVideoPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<String, Any?>,
) : PlatformView, TextureView.SurfaceTextureListener {

    private val container = FrameLayout(context).apply {
        setBackgroundColor(Color.BLACK)
    }
    private val textureView = TextureView(context).apply {
        layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER,
        )
    }
    private val channel = MethodChannel(
        messenger,
        "com.openhearth.lucida/video_view_$viewId",
    )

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
    private var videoWidth = 0
    private var videoHeight = 0

    init {
        textureView.surfaceTextureListener = this
        container.addView(textureView)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "setMuted" -> {
                    val muted = (call.arguments as? Boolean) ?: true
                    isMuted = muted
                    applyVolume()
                    result.success(null)
                }
                "setPlaying" -> {
                    val play = (call.arguments as? Boolean) ?: false
                    val mp = mediaPlayer
                    if (mp != null && prepared) {
                        if (play && !mp.isPlaying) {
                            mp.start()
                        } else if (!play && mp.isPlaying) {
                            mp.pause()
                        }
                    }
                    result.success(null)
                }
                "seekTo" -> {
                    val posMs = (call.arguments as? Number)?.toInt() ?: 0
                    val mp = mediaPlayer
                    if (mp != null && prepared) {
                        mp.seekTo(posMs.coerceAtLeast(0))
                    }
                    result.success(null)
                }
                "getPlaybackState" -> {
                    val mp = mediaPlayer
                    if (mp != null && prepared) {
                        result.success(
                            mapOf(
                                "isPlaying" to mp.isPlaying,
                                "positionMs" to mp.currentPosition,
                                "durationMs" to mp.duration,
                                "muted" to isMuted,
                            ),
                        )
                    } else {
                        result.success(
                            mapOf(
                                "isPlaying" to false,
                                "positionMs" to 0,
                                "durationMs" to 0,
                                "muted" to isMuted,
                            ),
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = container

    override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
        if (disposed) return
        surface = Surface(st)
        startPlayer(width, height)
    }

    override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) {
        applyAspectRatioTransform(width, height)
    }

    override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
        releasePlayer()
        return true
    }

    override fun onSurfaceTextureUpdated(st: SurfaceTexture) {}

    private fun startPlayer(viewW: Int, viewH: Int) {
        releasePlayer()
        val mp = MediaPlayer()
        try {
            if (videoBytes != null && videoBytes.isNotEmpty()) {
                val ds = ByteArrayMediaDataSource(videoBytes.copyOf())
                dataSource = ds
                mp.setDataSource(ds)
            } else if (!sourcePath.isNullOrEmpty() && File(sourcePath).exists()) {
                mp.setDataSource(sourcePath)
            } else {
                mp.release()
                return
            }
            mp.setSurface(surface)
            mp.isLooping = looping
            mp.setOnVideoSizeChangedListener { _, w, h ->
                videoWidth = w
                videoHeight = h
                applyAspectRatioTransform(textureView.width, textureView.height)
            }
            mp.setOnPreparedListener { player ->
                if (disposed) {
                    player.release()
                    return@setOnPreparedListener
                }
                prepared = true
                videoWidth = player.videoWidth
                videoHeight = player.videoHeight
                applyVolume()
                applyAspectRatioTransform(
                    if (textureView.width > 0) textureView.width else viewW,
                    if (textureView.height > 0) textureView.height else viewH,
                )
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
        } catch (_: Exception) {
            mp.release()
        }
    }

    private fun applyVolume() {
        val vol = if (isMuted) 0f else 1f
        try {
            mediaPlayer?.setVolume(vol, vol)
        } catch (_: IllegalStateException) {
            // Player not in valid state yet.
        }
    }

    private fun applyAspectRatioTransform(viewWidth: Int, viewHeight: Int) {
        if (viewWidth <= 0 || viewHeight <= 0 || videoWidth <= 0 || videoHeight <= 0) return
        val viewAspect = viewWidth.toFloat() / viewHeight.toFloat()
        val videoAspect = videoWidth.toFloat() / videoHeight.toFloat()
        var scaleX = 1f
        var scaleY = 1f
        if (videoAspect > viewAspect) {
            scaleY = viewAspect / videoAspect
        } else {
            scaleX = videoAspect / viewAspect
        }
        val matrix = Matrix()
        matrix.setScale(scaleX, scaleY, viewWidth / 2f, viewHeight / 2f)
        textureView.setTransform(matrix)
    }

    private fun releasePlayer() {
        prepared = false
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
        surface?.release()
        surface = null
    }

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        releasePlayer()
        videoBytes?.fill(0)
    }
}
