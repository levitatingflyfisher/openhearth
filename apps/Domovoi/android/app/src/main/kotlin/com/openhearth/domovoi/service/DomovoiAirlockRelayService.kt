package com.openhearth.domovoi.service

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.os.SharedMemory
import com.openhearth.domovoi.MainActivity
import com.openhearth.domovoi.ipc.IDomovoi
import com.openhearth.domovoi.ipc.IDomovoiStreamCallback

/**
 * Opt-in Airlock and Home Stove relay running in the isolated `:airlock` process.
 *
 * Master Switch defaults to OFF (0 bytes leave).
 * Unconditionally refuses any request with clearanceZone >= 100
 * (Lucida Locked, Folio Vault, Bulwark Secrets) regardless of switch state.
 */
class DomovoiAirlockRelayService : Service() {
    private val binder = object : IDomovoi.Stub() {
        override fun getProtocolVersion(): Int = 1

        override fun getStatusJson(): String {
            val enabled = isAirlockEnabled()
            val mode = if (enabled) "SMART_ASSIST" else "LOCAL_ONLY"
            return """{"installed":true,"process":":airlock","mode":"$mode","airlockEnabled":$enabled}"""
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
            if (clearanceZone >= NEVER_LEAVE_THRESHOLD) {
                callback?.onError(
                    requestId ?: "",
                    "NEVER_LEAVE_ZONE",
                    "This item belongs to a Never-Leave vault and stays on your device.",
                )
                return
            }
            if (!isAirlockEnabled()) {
                callback?.onError(
                    requestId ?: "",
                    "AIRLOCK_OFF",
                    "Smart Assist is OFF (Local Only mode). Zero bytes left your phone.",
                )
                return
            }
            if (routePolicy == 2 && approvalToken.isNullOrBlank()) {
                callback?.onError(
                    requestId ?: "",
                    "APPROVAL_REQUIRED",
                    "Review and approve the Airlock redaction preview before sending.",
                )
                return
            }
            callback?.onComplete(
                requestId ?: "",
                "Airlock relay verified request (${prompt?.length ?: 0} scrubbed chars).",
                """{"routePolicy":$routePolicy,"clearanceZone":$clearanceZone,"airlockEnabled":true}""",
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
            imageShm?.close()
            throw SecurityException("OCR is strictly local and never runs in :airlock.")
        }

        override fun computeLocalEmbedding(
            requestId: String?,
            imageShm: SharedMemory?,
            byteLength: Int,
            optionalTextQuery: String?,
            clearanceZone: Int,
        ): FloatArray {
            imageShm?.close()
            throw SecurityException("Embeddings are strictly local and never run in :airlock.")
        }

        override fun transcribeLocalPcm16(
            requestId: String?,
            pcmShm: SharedMemory?,
            sampleCount: Int,
            sampleRateHz: Int,
            languageHint: String?,
        ): String {
            pcmShm?.close()
            throw SecurityException("Speech recognition is strictly local and never runs in :airlock.")
        }

        override fun synthesizeLocalTts(
            requestId: String?,
            text: String?,
            speakingRate: Float,
            callback: IDomovoiStreamCallback?,
        ) {
            callback?.onError(
                requestId ?: "",
                "LOCAL_ONLY_TASK",
                "Speech synthesis stays in :inference.",
            )
        }

        override fun cancelRequest(requestId: String?) {}

        override fun hintUnloadIdleModels() {}
    }

    override fun onBind(intent: Intent?): IBinder = binder

    private fun isAirlockEnabled(): Boolean {
        return getSharedPreferences(MainActivity.PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(MainActivity.KEY_AIRLOCK_ENABLED, false)
    }

    companion object {
        private const val NEVER_LEAVE_THRESHOLD = 100
    }
}
