package com.openhearth.domovoi.service

import android.app.Service
import android.content.ComponentCallbacks2
import android.content.Intent
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SharedMemory
import com.openhearth.domovoi.ipc.IDomovoi
import com.openhearth.domovoi.ipc.IDomovoiStreamCallback
import com.openhearth.domovoi.state.DomovoiStateStore
import com.openhearth.domovoi.vault.ModelVaultInspector
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Local-only inference service running in the isolated `:inference` process.
 *
 * Inspects real SHA-256-verified weight files in `filesDir/models/` and honest
 * native runtime availability. Never returns placeholder "ready" completions
 * when weights or native ONNX/LiteRT runtimes are absent.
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
            val artifacts = ModelVaultInspector.listInstalledArtifacts(applicationContext)
            val payload = JSONObject().apply {
                put("installed", true)
                put("process", ":inference")
                put("mode", "LOCAL_ONLY")
                put("rssMb", residentMb.get())
                put("idleUnloadSec", 60)
                put("lastTrimLevel", DomovoiStateStore.getLastTrimLevel(applicationContext))
                put("onnxRuntimeAvailable", ModelVaultInspector.isOnnxRuntimeAvailable())
                put("litertRuntimeAvailable", ModelVaultInspector.isLiteRtRuntimeAvailable())
                put("residentModels", JSONArray(residentModels.keys.toList()))
                put("installedFiles", JSONArray(artifacts.map { it.fileName }))
            }
            return payload.toString()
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
            val req = requestId ?: ""
            if (routePolicy != 0) {
                callback?.onError(
                    req,
                    "LOCAL_ONLY_PROCESS",
                    "Local inference process refuses non-local route policies.",
                )
                return
            }
            val chosenModel = modelId?.takeIf { it.isNotBlank() } ?: "gemma4-e2b-it-int4"
            val check = ModelVaultInspector.checkModelInstalled(applicationContext, chosenModel)
            if (!check.installed) {
                callback?.onError(
                    req,
                    "MODEL_NOT_INSTALLED",
                    buildMissingModelMessage(check),
                )
                return
            }
            if (!ModelVaultInspector.isLiteRtRuntimeAvailable()) {
                callback?.onError(
                    req,
                    "RUNTIME_UNAVAILABLE",
                    "Verified weights for '$chosenModel' are on disk, but the native LiteRT LLM runtime is not linked in this build.",
                )
                return
            }
            callback?.onError(
                req,
                "RUNTIME_UNINITIALIZED",
                "Native LiteRT session runner is not configured for '$chosenModel'.",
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
            if (imageShm == null || byteLength <= 0) {
                throw IllegalArgumentException("INVALID_ARGS: imageShm must contain non-empty image bytes.")
            }
            try {
                val receiptNetCheck = ModelVaultInspector.checkModelInstalled(
                    applicationContext,
                    "openhearth-receiptnet-3ch-int8",
                )
                val doctrCheck = ModelVaultInspector.checkModelInstalled(
                    applicationContext,
                    "doctr-crnn-mobilenet-v3-int8",
                )
                if (!receiptNetCheck.installed && !doctrCheck.installed) {
                    throw IllegalStateException(
                        "MODEL_NOT_INSTALLED: No verified local OCR weights found in filesDir/models/.",
                    )
                }
                if (!ModelVaultInspector.isOnnxRuntimeAvailable()) {
                    throw UnsupportedOperationException(
                        "RUNTIME_UNAVAILABLE: OCR weights are present on disk, but native ONNX Runtime is not linked in this build.",
                    )
                }
                throw UnsupportedOperationException(
                    "RUNTIME_UNINITIALIZED: Native ONNX OCR session runner is not configured in this build.",
                )
            } finally {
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
            try {
                val check = ModelVaultInspector.checkModelInstalled(
                    applicationContext,
                    "siglip2-base-patch16-int8",
                )
                if (!check.installed) {
                    throw IllegalStateException("MODEL_NOT_INSTALLED: ${buildMissingModelMessage(check)}")
                }
                if (!ModelVaultInspector.isOnnxRuntimeAvailable()) {
                    throw UnsupportedOperationException(
                        "RUNTIME_UNAVAILABLE: Embedding weights are present, but native ONNX Runtime is not linked in this build.",
                    )
                }
                throw UnsupportedOperationException(
                    "RUNTIME_UNINITIALIZED: Native ONNX embedding session runner is not configured in this build.",
                )
            } finally {
                imageShm?.close()
            }
        }

        override fun transcribeLocalPcm16(
            requestId: String?,
            pcmShm: SharedMemory?,
            sampleCount: Int,
            sampleRateHz: Int,
            languageHint: String?,
        ): String {
            if (pcmShm == null || sampleCount <= 0) {
                throw IllegalArgumentException("INVALID_ARGS: pcmShm must contain non-empty audio samples.")
            }
            try {
                val check = ModelVaultInspector.checkModelInstalled(
                    applicationContext,
                    "moonshine-v2-small-int8",
                )
                if (!check.installed) {
                    throw IllegalStateException("MODEL_NOT_INSTALLED: ${buildMissingModelMessage(check)}")
                }
                if (!ModelVaultInspector.isOnnxRuntimeAvailable()) {
                    throw UnsupportedOperationException(
                        "RUNTIME_UNAVAILABLE: Moonshine STT weights are present, but native ONNX Runtime is not linked in this build.",
                    )
                }
                throw UnsupportedOperationException(
                    "RUNTIME_UNINITIALIZED: Native ONNX STT session runner is not configured in this build.",
                )
            } finally {
                pcmShm.close()
            }
        }

        override fun synthesizeLocalTts(
            requestId: String?,
            text: String?,
            speakingRate: Float,
            callback: IDomovoiStreamCallback?,
        ) {
            val req = requestId ?: ""
            val check = ModelVaultInspector.checkModelInstalled(
                applicationContext,
                "piper-lessac-medium-onnx",
            )
            if (!check.installed) {
                callback?.onError(req, "MODEL_NOT_INSTALLED", buildMissingModelMessage(check))
                return
            }
            if (!ModelVaultInspector.isOnnxRuntimeAvailable()) {
                callback?.onError(
                    req,
                    "RUNTIME_UNAVAILABLE",
                    "Piper VITS weights are present, but native ONNX Runtime is not linked in this build.",
                )
                return
            }
            callback?.onError(
                req,
                "RUNTIME_UNINITIALIZED",
                "Native ONNX TTS session runner is not configured in this build.",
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
        DomovoiStateStore.setLastTrimLevel(applicationContext, level)
    }

    override fun onDestroy() {
        unloadAllModels()
        super.onDestroy()
    }

    private fun buildMissingModelMessage(check: ModelVaultInspector.ModelInstallCheck): String {
        if (check.mismatchedFiles.isNotEmpty()) {
            return "Model '${check.modelId}' failed SHA-256 integrity verification for: ${check.mismatchedFiles.joinToString(", ")}."
        }
        return "Model '${check.modelId}' is not installed in filesDir/models/ (missing: ${check.missingFiles.joinToString(", ")})."
    }

    private fun scheduleIdleUnload() {
        mainHandler.removeCallbacks(idleUnloadRunnable)
        mainHandler.postDelayed(idleUnloadRunnable, IDLE_UNLOAD_MS)
    }

    private fun unloadAllModels() {
        mainHandler.removeCallbacks(idleUnloadRunnable)
        residentModels.clear()
        residentMb.set(0)
        DomovoiStateStore.setResidentMb(applicationContext, 0)
    }

    companion object {
        private const val IDLE_UNLOAD_MS = 60_000L
    }
}
