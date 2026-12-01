package com.openhearth.domovoi.service

import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.SharedMemory
import android.util.Base64
import com.openhearth.domovoi.ipc.IDomovoi
import com.openhearth.domovoi.ipc.IDomovoiStreamCallback
import com.openhearth.domovoi.state.DomovoiStateStore
import com.openhearth.domovoi.state.KeystoreVault
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.SecureRandom
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.HttpsURLConnection

/**
 * Opt-in Airlock and Home Stove relay running in the isolated `:airlock` process.
 *
 * Reads live state from `DomovoiStateProvider` (SQLite via Binder) so all
 * processes observe consistent state immediately. Master Switch defaults OFF,
 * Never-Leave Zones (`clearanceZone >= 100`) are unconditionally refused, and
 * outbound routes require real decrypted Keystore credentials and live transport.
 */
class DomovoiAirlockRelayService : Service() {
    private val relayExecutor = Executors.newCachedThreadPool()
    private val secureRandom = SecureRandom()

    private val binder = object : IDomovoi.Stub() {
        override fun getProtocolVersion(): Int = 1

        override fun getStatusJson(): String {
            val snapshot = DomovoiStateStore.getSnapshot(applicationContext)
            val mode = if (snapshot.airlockEnabled) "SMART_ASSIST" else "LOCAL_ONLY"
            val payload = JSONObject().apply {
                put("installed", true)
                put("process", ":airlock")
                put("mode", mode)
                put("airlockEnabled", snapshot.airlockEnabled)
                put("stovePaired", snapshot.stovePaired)
                put("stoveHost", snapshot.stoveHost)
                put("stovePort", snapshot.stovePort)
                put("savedProviders", JSONArray(snapshot.savedProviders))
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
            if (clearanceZone >= NEVER_LEAVE_THRESHOLD) {
                callback?.onError(
                    req,
                    "NEVER_LEAVE_ZONE",
                    "Locked folders and vaults never leave this device.",
                )
                return
            }

            when (routePolicy) {
                ROUTE_HOME_STOVE -> relayExecutor.execute {
                    handleStoveRelay(req, prompt ?: "", callback)
                }
                ROUTE_CLOUD_OPT_IN -> relayExecutor.execute {
                    handleCloudRelay(
                        requestId = req,
                        modelId = modelId ?: "",
                        prompt = prompt ?: "",
                        maxTokens = maxTokens.coerceIn(1, 4096),
                        clearanceZone = clearanceZone,
                        approvalToken = approvalToken,
                        callback = callback,
                    )
                }
                else -> callback?.onError(
                    req,
                    "INVALID_ROUTE",
                    "Use DomovoiLocalService for local-only requests.",
                )
            }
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

    override fun onDestroy() {
        relayExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun handleStoveRelay(
        requestId: String,
        prompt: String,
        callback: IDomovoiStreamCallback?,
    ) {
        val cfg = DomovoiStateStore.getStoveConfig(applicationContext)
        if (!cfg.isConfigured || cfg.encryptedKey == null) {
            callback?.onError(
                requestId,
                "STOVE_NOT_PAIRED",
                "Home Stove is not paired. Pair a Stove with your household phrase first.",
            )
            return
        }
        val keyBytes = try {
            val decodedB64 = KeystoreVault.decryptWithKeystore(cfg.encryptedKey)
            Base64.decode(decodedB64, Base64.NO_WRAP)
        } catch (_: Exception) {
            callback?.onError(
                requestId,
                "STOVE_KEY_INVALID",
                "Stored Home Stove key could not be decrypted from Android Keystore.",
            )
            return
        }
        if (keyBytes.size != 32) {
            callback?.onError(
                requestId,
                "STOVE_KEY_INVALID",
                "Stored Home Stove key has unexpected length (${keyBytes.size} bytes).",
            )
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            callback?.onError(
                requestId,
                "STOVE_CIPHER_UNAVAILABLE",
                "ChaCha20-Poly1305 native relay requires Android 9 (API 28) or newer.",
            )
            return
        }

        val baseUrl = "http://${cfg.host}:${cfg.port}"
        try {
            val challengeConn = (URL("$baseUrl/stove/challenge").openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
            }
            val challengeCode = challengeConn.responseCode
            if (challengeCode !in 200..299) {
                callback?.onError(
                    requestId,
                    "STOVE_REFUSED",
                    "Home Stove rejected challenge request (HTTP $challengeCode).",
                )
                return
            }
            val challengeBody = challengeConn.inputStream.bufferedReader().use { it.readText() }
            val challenge = JSONObject(challengeBody).optString("challenge", "")
            if (challenge.isBlank()) {
                callback?.onError(requestId, "STOVE_PROTOCOL_ERROR", "Home Stove returned an empty challenge.")
                return
            }

            val askPlain = JSONObject().put("prompt", prompt).toString().toByteArray(Charsets.UTF_8)
            val askFrame = sealStoveFrame(askPlain, keyBytes, "ask", challenge)

            val askConn = (URL("$baseUrl/stove/ask").openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("Content-Type", "application/octet-stream")
                setRequestProperty("x-stove-challenge", challenge)
                setFixedLengthStreamingMode(askFrame.size)
            }
            askConn.outputStream.use { it.write(askFrame) }
            val askCode = askConn.responseCode
            if (askCode !in 200..299) {
                callback?.onError(
                    requestId,
                    "STOVE_REFUSED",
                    "Home Stove refused the encrypted ask (HTTP $askCode).",
                )
                return
            }
            val answerFrame = askConn.inputStream.use { it.readBytes() }
            val answerPlain = openStoveFrame(answerFrame, keyBytes, "answer", challenge)
            val answerText = JSONObject(String(answerPlain, Charsets.UTF_8)).optString("text", "")
            callback?.onComplete(
                requestId,
                answerText,
                JSONObject().put("routePolicy", ROUTE_HOME_STOVE).put("stoveHost", cfg.host).toString(),
            )
        } catch (e: IOException) {
            callback?.onError(
                requestId,
                "STOVE_UNREACHABLE",
                "Home Stove at ${cfg.host}:${cfg.port} is unreachable: ${e.message ?: "network error"}",
            )
        } catch (e: Exception) {
            callback?.onError(
                requestId,
                "STOVE_PROTOCOL_ERROR",
                "Home Stove encrypted exchange failed: ${e.message ?: "protocol error"}",
            )
        }
    }

    private fun handleCloudRelay(
        requestId: String,
        modelId: String,
        prompt: String,
        maxTokens: Int,
        clearanceZone: Int,
        approvalToken: String?,
        callback: IDomovoiStreamCallback?,
    ) {
        if (!DomovoiStateStore.isAirlockEnabled(applicationContext)) {
            callback?.onError(
                requestId,
                "AIRLOCK_OFF",
                "Cloud Assist is OFF (On-Device Only mode). Nothing leaves this device.",
            )
            return
        }
        if (approvalToken.isNullOrBlank()) {
            callback?.onError(
                requestId,
                "APPROVAL_REQUIRED",
                "Open Review Before Sending and approve the outbound text first.",
            )
            return
        }

        val savedProviders = DomovoiStateStore.listSavedProviders(applicationContext)
        val chosenProvider = resolveProvider(modelId, savedProviders)
        if (chosenProvider == null) {
            callback?.onError(
                requestId,
                "PROVIDER_KEY_MISSING",
                "No Cloud Assist provider API key is saved in Android Keystore.",
            )
            return
        }

        val encryptedKey = DomovoiStateStore.getEncryptedProviderKey(applicationContext, chosenProvider)
        val apiKey = if (encryptedKey.isNullOrBlank()) {
            null
        } else {
            try {
                KeystoreVault.decryptWithKeystore(encryptedKey)
            } catch (_: Exception) {
                null
            }
        }
        if (apiKey.isNullOrBlank()) {
            callback?.onError(
                requestId,
                "PROVIDER_KEY_INVALID",
                "Saved API key for '$chosenProvider' could not be decrypted from Android Keystore.",
            )
            return
        }

        try {
            val reply = when (chosenProvider) {
                "google_ai_studio" -> callGoogleAiStudio(apiKey, prompt, maxTokens)
                "anthropic" -> callAnthropic(apiKey, prompt, maxTokens)
                "openai" -> callOpenAi(apiKey, prompt, maxTokens)
                else -> throw IllegalStateException("Unsupported provider '$chosenProvider'.")
            }
            callback?.onComplete(
                requestId,
                reply,
                JSONObject()
                    .put("routePolicy", ROUTE_CLOUD_OPT_IN)
                    .put("clearanceZone", clearanceZone)
                    .put("provider", chosenProvider)
                    .put("airlockEnabled", true)
                    .toString(),
            )
        } catch (e: IOException) {
            callback?.onError(
                requestId,
                "PROVIDER_OFFLINE",
                "Could not reach '$chosenProvider': ${e.message ?: "network unavailable"}",
            )
        } catch (e: Exception) {
            callback?.onError(
                requestId,
                "PROVIDER_HTTP_ERROR",
                e.message ?: "Provider request failed.",
            )
        }
    }

    private fun resolveProvider(modelId: String, savedProviders: List<String>): String? {
        if (savedProviders.isEmpty()) return null
        val lower = modelId.lowercase()
        if (lower.contains("claude") && savedProviders.contains("anthropic")) return "anthropic"
        if (lower.contains("gpt") && savedProviders.contains("openai")) return "openai"
        if ((lower.contains("gemini") || lower.contains("gemma")) && savedProviders.contains("google_ai_studio")) {
            return "google_ai_studio"
        }
        return listOf("google_ai_studio", "anthropic", "openai").firstOrNull { savedProviders.contains(it) }
            ?: savedProviders.firstOrNull()
    }

    private fun callGoogleAiStudio(apiKey: String, prompt: String, maxTokens: Int): String {
        val url = URL("https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        val body = JSONObject()
            .put(
                "contents",
                JSONArray().put(
                    JSONObject().put(
                        "parts",
                        JSONArray().put(JSONObject().put("text", prompt)),
                    ),
                ),
            )
            .put("generationConfig", JSONObject().put("maxOutputTokens", maxTokens))
            .toString()
        val responseText = postHttpsJson(
            url = url,
            body = body,
            headers = mapOf("x-goog-api-key" to apiKey),
        )
        val root = JSONObject(responseText)
        val candidates = root.optJSONArray("candidates")
            ?: throw IllegalStateException("Google AI Studio returned no candidates.")
        val first = candidates.optJSONObject(0)
            ?: throw IllegalStateException("Google AI Studio candidate list was empty.")
        val parts = first.optJSONObject("content")?.optJSONArray("parts")
            ?: throw IllegalStateException("Google AI Studio response had no content parts.")
        return parts.optJSONObject(0)?.optString("text", "") ?: ""
    }

    private fun callAnthropic(apiKey: String, prompt: String, maxTokens: Int): String {
        val url = URL("https://api.anthropic.com/v1/messages")
        val body = JSONObject()
            .put("model", "claude-3-5-haiku-latest")
            .put("max_tokens", maxTokens)
            .put(
                "messages",
                JSONArray().put(JSONObject().put("role", "user").put("content", prompt)),
            )
            .toString()
        val responseText = postHttpsJson(
            url = url,
            body = body,
            headers = mapOf(
                "x-api-key" to apiKey,
                "anthropic-version" to "2023-06-01",
            ),
        )
        val content = JSONObject(responseText).optJSONArray("content")
            ?: throw IllegalStateException("Anthropic returned no content blocks.")
        return content.optJSONObject(0)?.optString("text", "") ?: ""
    }

    private fun callOpenAi(apiKey: String, prompt: String, maxTokens: Int): String {
        val url = URL("https://api.openai.com/v1/chat/completions")
        val body = JSONObject()
            .put("model", "gpt-4o-mini")
            .put("max_tokens", maxTokens)
            .put(
                "messages",
                JSONArray().put(JSONObject().put("role", "user").put("content", prompt)),
            )
            .toString()
        val responseText = postHttpsJson(
            url = url,
            body = body,
            headers = mapOf("Authorization" to "Bearer $apiKey"),
        )
        val choices = JSONObject(responseText).optJSONArray("choices")
            ?: throw IllegalStateException("OpenAI returned no choices.")
        return choices.optJSONObject(0)?.optJSONObject("message")?.optString("content", "") ?: ""
    }

    private fun postHttpsJson(
        url: URL,
        body: String,
        headers: Map<String, String>,
    ): String {
        val conn = (url.openConnection() as HttpsURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = CONNECT_TIMEOUT_MS
            readTimeout = READ_TIMEOUT_MS
            setRequestProperty("Content-Type", "application/json; charset=utf-8")
            for ((k, v) in headers) {
                setRequestProperty(k, v)
            }
        }
        val payloadBytes = body.toByteArray(Charsets.UTF_8)
        conn.setFixedLengthStreamingMode(payloadBytes.size)
        conn.outputStream.use { it.write(payloadBytes) }

        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
        if (code !in 200..299) {
            throw IllegalStateException("Provider HTTP $code: ${text.take(200)}")
        }
        return text
    }

    private fun sealStoveFrame(
        plaintext: ByteArray,
        key: ByteArray,
        endpoint: String,
        challenge: String,
    ): ByteArray {
        val nonce = ByteArray(12).also { secureRandom.nextBytes(it) }
        val cipher = Cipher.getInstance("ChaCha20-Poly1305")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
        cipher.updateAAD("domovoi-stove/v1|$endpoint|$challenge".toByteArray(Charsets.UTF_8))
        val sealed = cipher.doFinal(plaintext)
        val frame = ByteArray(nonce.size + sealed.size)
        System.arraycopy(nonce, 0, frame, 0, nonce.size)
        System.arraycopy(sealed, 0, frame, nonce.size, sealed.size)
        return frame
    }

    private fun openStoveFrame(
        frame: ByteArray,
        key: ByteArray,
        endpoint: String,
        challenge: String,
    ): ByteArray {
        if (frame.size < 28) {
            throw IllegalArgumentException("Stove frame too short (${frame.size} bytes).")
        }
        val nonce = frame.copyOfRange(0, 12)
        val cipherAndTag = frame.copyOfRange(12, frame.size)
        val cipher = Cipher.getInstance("ChaCha20-Poly1305")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
        cipher.updateAAD("domovoi-stove/v1|$endpoint|$challenge".toByteArray(Charsets.UTF_8))
        return cipher.doFinal(cipherAndTag)
    }

    companion object {
        private const val NEVER_LEAVE_THRESHOLD = 100
        private const val ROUTE_HOME_STOVE = 1
        private const val ROUTE_CLOUD_OPT_IN = 2
        private const val CONNECT_TIMEOUT_MS = 8_000
        private const val READ_TIMEOUT_MS = 25_000
    }
}
