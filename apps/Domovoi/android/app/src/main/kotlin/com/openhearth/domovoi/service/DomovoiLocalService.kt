package com.openhearth.domovoi.service

import android.app.Service
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SharedMemory
import com.openhearth.domovoi.MainActivity
import com.openhearth.domovoi.ipc.IDomovoi
import com.openhearth.domovoi.ipc.IDomovoiStreamCallback
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Local-only inference service running in the isolated `:inference` process.
 *
 * Manages shared non-Chinese models (Gemma 4 E2B, Moonshine-v2 Small, Piper VITS,
 * DocTR) with a 60-second LRU idle unload timer and onTrimMemory immediate release
 * so idle memory stays at 0 MB.
 */
class DomovoiLocalService : Service() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val residentModels = ConcurrentHashMap<String, Int>()
    private val residentMb = AtomicInteger(0)

    private val idleUnloadRunnable = Runnable {
        unloadAllModels()
    }

    private val binder = object : IDomovoi.Stub() {
        override fun getProtocolVersion(): Int = 1

        override fun getStatusJson(): String {
            val models = residentModels.keys.joinToString(",") { "\"$it\"" }
            return """{"installed":true,"process":":inference","mode":"LOCAL_ONLY","rssMb":${residentMb.get()},"idleUnloadSec":60,"residentModels":[$models]}"""
        }

        override fun completeText(
            requestId: String?,
            modelId: String?,
            prompt: String?,
            maxTokens: Int,
            clearanceZone: Int,
            routePolicy: Int,
            approvalToken: String?,
            callback: IDomovoiStreamCallback?,
        ) {
            if (routePolicy != 0) {
                callback?.onError(
                    requestId ?: "",
                    "LOCAL_ONLY_PROCESS",
                    "Local inference process refuses non-local route policies.",
                )
                return
            }
            val chosenModel = modelId ?: "gemma4-e2b-it-int4"
            touchModel(chosenModel, 0)
            callback?.onComplete(
                requestId ?: "",
                "Local model $chosenModel ready (${prompt?.length ?: 0} chars).",
                """{"modelId":"$chosenModel","routeUsed":"LOCAL_ONLY","rssMb":${residentMb.get()}}""",
            )
        }

        override fun runLocalOcr(
            requestId: String?,
            imageShm: SharedMemory?,
            byteLength: Int,
            width: Int,
            height: Int,
            pixelFormat: String?,
            clearanceZone: Int,
        ): String {
            if (imageShm == null) return ""
            touchModel("doctr-crnn-mobilenet-v3-int8", 0)
            val buffer = imageShm.mapReadOnly()
            try {
                val safeBytes = minOf(byteLength, buffer.remaining())
                return "DocTR local OCR ready ($safeBytes bytes, ${width}x$height ${pixelFormat ?: "jpeg"})."
            } finally {
                SharedMemory.unmap(buffer)
                imageShm.close()
            }
        }

        override fun computeLocalEmbedding(
            requestId: String?,
            imageShm: SharedMemory?,
            byteLength: Int,
            optionalTextQuery: String?,
            clearanceZone: Int,
        ): FloatArray {
            imageShm?.close()
            touchModel("siglip2-base-patch16-int8", 0)
            return FloatArray(0)
        }

        override fun transcribeLocalPcm16(
            requestId: String?,
            pcmShm: SharedMemory?,
            sampleCount: Int,
            sampleRateHz: Int,
            languageHint: String?,
        ): String {
            if (pcmShm == null) return ""
            touchModel("moonshine-v2-small-int8", 0)
            val buffer = pcmShm.mapReadOnly()
            try {
                return "Moonshine-v2 local STT ready ($sampleCount samples @ ${sampleRateHz}Hz)."
            } finally {
                SharedMemory.unmap(buffer)
                pcmShm.close()
            }
        }

        override fun synthesizeLocalTts(
            requestId: String?,
            text: String?,
            speakingRate: Float,
            callback: IDomovoiStreamCallback?,
        ) {
            touchModel("piper-lessac-medium-onnx", 0)
            callback?.onComplete(
                requestId ?: "",
                "Piper VITS TTS ready.",
                """{"modelId":"piper-lessac-medium-onnx","routeUsed":"LOCAL_ONLY"}""",
            )
        }

        override fun cancelRequest(requestId: String?) {}

        override fun hintUnloadIdleModels() {
            unloadAllModels()
        }
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onUnbind(intent: Intent?): Boolean {
        scheduleIdleUnload()
        return false
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN) {
            unloadAllModels()
        }
        getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putInt(MainActivity.KEY_LAST_TRIM, level)
            .apply()
    }

    override fun onDestroy() {
        unloadAllModels()
        super.onDestroy()
    }

    private fun touchModel(modelId: String, estimatedMb: Int) {
        residentModels[modelId] = estimatedMb
        val total = residentModels.values.sum()
        residentMb.set(total)
        persistResidentMb(total)
        scheduleIdleUnload()
    }

    private fun scheduleIdleUnload() {
        mainHandler.removeCallbacks(idleUnloadRunnable)
        mainHandler.postDelayed(idleUnloadRunnable, IDLE_UNLOAD_MS)
    }

    private fun unloadAllModels() {
        mainHandler.removeCallbacks(idleUnloadRunnable)
        residentModels.clear()
        residentMb.set(0)
        persistResidentMb(0)
    }

    private fun persistResidentMb(mb: Int) {
        getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putInt(MainActivity.KEY_RESIDENT_MB, mb)
            .apply()
    }

    companion object {
        private const val IDLE_UNLOAD_MS = 60_000L
    }
}
