package com.llcdomain.stilllife

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    companion object {
        private const val FRAME_EXTRACTOR_CHANNEL = "com.llcdomain.stilllife/frame_extractor"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FRAME_EXTRACTOR_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "extractFrames") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val videoPath = call.argument<String>("videoPath")
                val outputDir = call.argument<String>("outputDir")
                val fps = call.argument<Double>("fps") ?: 1.0
                val maxLongEdge = call.argument<Int>("maxLongEdge") ?: 1280
                val jpegQuality = call.argument<Int>("jpegQuality") ?: 85
                if (videoPath.isNullOrBlank() || outputDir.isNullOrBlank() || fps <= 0.0) {
                    result.error("INVALID_ARGS", "Missing videoPath, outputDir, or valid fps", null)
                    return@setMethodCallHandler
                }

                Thread {
                    try {
                        val count = extractFramesNative(
                            videoPath = videoPath,
                            outputDir = outputDir,
                            fps = fps,
                            maxLongEdge = maxLongEdge,
                            jpegQuality = jpegQuality
                        )
                        runOnUiThread { result.success(count) }
                    } catch (e: Exception) {
                        runOnUiThread {
                            result.error("EXTRACTION_FAILED", e.message ?: "Frame extraction failed", null)
                        }
                    }
                }.start()
            }
    }

    private fun extractFramesNative(
        videoPath: String,
        outputDir: String,
        fps: Double,
        maxLongEdge: Int,
        jpegQuality: Int
    ): Int {
        val outDirFile = File(outputDir)
        if (!outDirFile.exists()) {
            outDirFile.mkdirs()
        }
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(videoPath)
            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            if (durationMs <= 0L) {
                return 0
            }
            val srcWidth = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull() ?: 0
            val srcHeight = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull() ?: 0

            val stepUs = max(1L, (1_000_000.0 / fps).toLong())
            val durationUs = durationMs * 1000L
            var index = 0
            var timeUs = 0L

            while (timeUs <= durationUs) {
                val bitmap = retrieveBoundedFrame(retriever, timeUs, srcWidth, srcHeight, maxLongEdge)
                if (bitmap != null) {
                    index += 1
                    val outFile = File(outDirFile, String.format("frame_%05d.jpg", index))
                    FileOutputStream(outFile).use { fos ->
                        bitmap.compress(Bitmap.CompressFormat.JPEG, jpegQuality.coerceIn(50, 95), fos)
                    }
                    bitmap.recycle()
                }
                timeUs += stepUs
            }
            return index
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun retrieveBoundedFrame(
        retriever: MediaMetadataRetriever,
        timeUs: Long,
        srcWidth: Int,
        srcHeight: Int,
        maxLongEdge: Int
    ): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1 && srcWidth > 0 && srcHeight > 0) {
            val longEdge = max(srcWidth, srcHeight)
            val targetW = if (longEdge > maxLongEdge) {
                (srcWidth * (maxLongEdge.toDouble() / longEdge)).roundToInt().coerceAtLeast(1)
            } else {
                srcWidth
            }
            val targetH = if (longEdge > maxLongEdge) {
                (srcHeight * (maxLongEdge.toDouble() / longEdge)).roundToInt().coerceAtLeast(1)
            } else {
                srcHeight
            }
            val scaled = retriever.getScaledFrameAtTime(
                timeUs,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                targetW,
                targetH
            )
            if (scaled != null) return scaled
        }

        val raw = retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            ?: return null
        val longEdge = max(raw.width, raw.height)
        if (longEdge <= maxLongEdge) return raw
        val scale = min(1.0, maxLongEdge.toDouble() / longEdge)
        val dstW = (raw.width * scale).roundToInt().coerceAtLeast(1)
        val dstH = (raw.height * scale).roundToInt().coerceAtLeast(1)
        val resized = Bitmap.createScaledBitmap(raw, dstW, dstH, true)
        if (resized !== raw) {
            raw.recycle()
        }
        return resized
    }
}
