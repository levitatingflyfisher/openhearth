package com.openhearth.domovoi.client

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SharedMemory
import android.system.OsConstants
import com.openhearth.domovoi.ipc.IDomovoi
import com.openhearth.domovoi.ipc.IDomovoiStreamCallback
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Signature-locked Android AIDL + SharedMemory client plugin for OpenHearth Domovoi.
 *
 * Ghost-tier apps bind to com.openhearth.domovoi without ever declaring
 * android.permission.INTERNET. Large image and PCM16 buffers move via sealed
 * read-only SharedMemory (ashmem) FDs.
 */
class DomovoiClientPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var appContext: Context
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    private val localService = AtomicReference<IDomovoi?>(null)
    private val airlockService = AtomicReference<IDomovoi?>(null)
    private var localConnection: ServiceConnection? = null
    private var airlockConnection: ServiceConnection? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        unbindSafe(localConnection)
        unbindSafe(airlockConnection)
        localConnection = null
        airlockConnection = null
        ioExecutor.shutdownNow()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isDomovoiInstalled" -> result.success(isDomovoiInstalled())
            "getProtocolVersion" -> ioExecutor.execute {
                val svc = ensureBound(airlock = false)
                if (svc == null) {
                    postSuccess(result, 0)
                    return@execute
                }
                try {
                    postSuccess(result, svc.protocolVersion)
                } catch (e: Exception) {
                    postError(result, "IPC_VERSION_ERROR", e.message ?: "Protocol version call failed")
                }
            }
            "getStatusJson" -> ioExecutor.execute {
                val svc = ensureBound(airlock = false)
                if (svc == null) {
                    postSuccess(result, """{"installed":false,"mode":"LOCAL_ONLY","rssMb":0,"available":false}""")
                    return@execute
                }
                try {
                    postSuccess(result, svc.statusJson)
                } catch (e: Exception) {
                    postError(result, "IPC_STATUS_ERROR", e.message ?: "Status call failed")
                }
            }
            "completeText" -> handleCompleteText(call, result)
            "runLocalOcr" -> handleLocalOcr(call, result)
            "transcribeLocalPcm16" -> handleTranscribePcm16(call, result)
            "launchShareSheetBridge" -> handleShareSheet(call, result)
            "hintUnloadIdleModels" -> ioExecutor.execute {
                var signaled = false
                try {
                    val active = localService.get()
                    if (active != null && active.asBinder().isBinderAlive) {
                        active.hintUnloadIdleModels()
                        signaled = true
                    }
                } catch (_: Exception) {
                    // Best-effort hint.
                }
                postSuccess(result, signaled)
            }
            else -> result.notImplemented()
        }
    }

    private fun isDomovoiInstalled(): Boolean {
        return try {
            val pm = appContext.packageManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(
                    DOMOVOI_PACKAGE,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(DOMOVOI_PACKAGE, 0)
            }
            val bindIntent = Intent(ACTION_BIND_LOCAL).setPackage(DOMOVOI_PACKAGE)
            val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.resolveService(bindIntent, PackageManager.ResolveInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.resolveService(bindIntent, 0)
            }
            if (resolved == null) return false
            if (appContext.packageName != DOMOVOI_PACKAGE) {
                val sigCheck = pm.checkSignatures(appContext.packageName, DOMOVOI_PACKAGE)
                if (sigCheck != PackageManager.SIGNATURE_MATCH) return false
            }
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    private fun handleCompleteText(call: MethodCall, result: MethodChannel.Result) {
        val modelId = call.argument<String>("modelId") ?: "gemma4-e2b-it-int4"
        val prompt = call.argument<String>("prompt") ?: ""
        val maxTokens = call.argument<Int>("maxTokens") ?: 512
        val clearanceZone = call.argument<Int>("clearanceZone") ?: 0
        val routePolicy = call.argument<Int>("routePolicy") ?: 0
        val approvalToken = call.argument<String>("approvalToken") ?: ""

        // Hard-wired client-side fail-closed guard matching the server boundary.
        if (routePolicy != 0 && clearanceZone >= NEVER_LEAVE_THRESHOLD) {
            result.error(
                "NEVER_LEAVE_ZONE",
                "This item belongs to a Never-Leave vault and stays on your device.",
                null,
            )
            return
        }

        ioExecutor.execute {
            val svc = ensureBound(airlock = routePolicy != 0)
            if (svc == null) {
                postError(
                    result,
                    "DOMOVOI_UNAVAILABLE",
                    "Install OpenHearth Domovoi to use shared on-phone models.",
                )
                return@execute
            }

            val latch = CountDownLatch(1)
            val replyRef = AtomicReference<String?>(null)
            val errCodeRef = AtomicReference<String?>(null)
            val errMsgRef = AtomicReference<String?>(null)
            val reqId = UUID.randomUUID().toString()

            val callback = object : IDomovoiStreamCallback.Stub() {
                override fun onToken(requestId: String?, textDelta: String?) {}
                override fun onAudioChunk(
                    requestId: String?,
                    pcmShm: SharedMemory?,
                    byteLength: Int,
                    sampleRateHz: Int,
                ) {
                    pcmShm?.close()
                }

                override fun onComplete(
                    requestId: String?,
                    finalPayload: String?,
                    metadataJson: String?,
                ) {
                    replyRef.set(finalPayload ?: "")
                    latch.countDown()
                }

                override fun onError(
                    requestId: String?,
                    errorCode: String?,
                    userMessage: String?,
                ) {
                    errCodeRef.set(errorCode ?: "DOMOVOI_ERROR")
                    errMsgRef.set(userMessage ?: "Domovoi request failed.")
                    latch.countDown()
                }
            }

            try {
                svc.completeText(
                    reqId,
                    modelId,
                    prompt,
                    maxTokens,
                    clearanceZone,
                    routePolicy,
                    approvalToken,
                    callback,
                )
                if (!latch.await(30, TimeUnit.SECONDS)) {
                    svc.cancelRequest(reqId)
                    postError(result, "TIMEOUT", "Domovoi timed out waiting for a reply.")
                    return@execute
                }
                val errCode = errCodeRef.get()
                if (errCode != null) {
                    postError(result, errCode, errMsgRef.get() ?: "Domovoi request failed.")
                } else {
                    postSuccess(result, replyRef.get() ?: "")
                }
            } catch (e: Exception) {
                postError(result, "IPC_ERROR", e.message ?: "Domovoi IPC call failed.")
            }
        }
    }

    private fun handleLocalOcr(call: MethodCall, result: MethodChannel.Result) {
        val imageBytes = call.argument<ByteArray>("imageBytes")
        if (imageBytes == null || imageBytes.isEmpty()) {
            result.error("INVALID_ARGS", "imageBytes cannot be empty.", null)
            return
        }
        val width = call.argument<Int>("width") ?: 0
        val height = call.argument<Int>("height") ?: 0
        val pixelFormat = call.argument<String>("pixelFormat") ?: "jpeg"
        val clearanceZone = call.argument<Int>("clearanceZone") ?: 1

        ioExecutor.execute {
            val svc = ensureBound(airlock = false)
            if (svc == null) {
                postError(
                    result,
                    "DOMOVOI_UNAVAILABLE",
                    "Install OpenHearth Domovoi for shared offline OCR.",
                )
                return@execute
            }
            val shm = createReadOnlySharedMemory("domovoi_ocr", imageBytes)
            try {
                val out = svc.runLocalOcr(
                    UUID.randomUUID().toString(),
                    shm,
                    imageBytes.size,
                    width,
                    height,
                    pixelFormat,
                    clearanceZone,
                )
                postSuccess(result, out ?: "")
            } catch (e: Exception) {
                postError(result, "OCR_IPC_ERROR", e.message ?: "Local OCR IPC failed.")
            } finally {
                shm.close()
            }
        }
    }

    private fun handleTranscribePcm16(call: MethodCall, result: MethodChannel.Result) {
        val pcmBytes = call.argument<ByteArray>("pcmBytes")
        if (pcmBytes == null || pcmBytes.isEmpty()) {
            result.error("INVALID_ARGS", "pcmBytes cannot be empty.", null)
            return
        }
        val sampleCount = call.argument<Int>("sampleCount") ?: (pcmBytes.size / 2)
        val sampleRateHz = call.argument<Int>("sampleRateHz") ?: 16000
        val languageHint = call.argument<String>("languageHint") ?: "en"

        ioExecutor.execute {
            val svc = ensureBound(airlock = false)
            if (svc == null) {
                postError(
                    result,
                    "DOMOVOI_UNAVAILABLE",
                    "Install OpenHearth Domovoi for shared offline speech recognition.",
                )
                return@execute
            }
            val shm = createReadOnlySharedMemory("domovoi_pcm", pcmBytes)
            try {
                val out = svc.transcribeLocalPcm16(
                    UUID.randomUUID().toString(),
                    shm,
                    sampleCount,
                    sampleRateHz,
                    languageHint,
                )
                postSuccess(result, out ?: "")
            } catch (e: Exception) {
                postError(result, "STT_IPC_ERROR", e.message ?: "Local STT IPC failed.")
            } finally {
                shm.close()
            }
        }
    }

    private fun handleShareSheet(call: MethodCall, result: MethodChannel.Result) {
        val packet = call.argument<String>("packet") ?: ""
        try {
            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, packet)
            }
            val chooser = Intent.createChooser(sendIntent, "Send scrubbed packet").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(chooser)
            result.success(null)
        } catch (e: Exception) {
            result.error("SHARE_ERROR", e.message ?: "Could not open Share Sheet.", null)
        }
    }

    private fun createReadOnlySharedMemory(name: String, bytes: ByteArray): SharedMemory {
        val shm = SharedMemory.create(name, bytes.size)
        val buffer = shm.mapReadWrite()
        try {
            buffer.put(bytes)
        } finally {
            SharedMemory.unmap(buffer)
        }
        shm.setProtect(OsConstants.PROT_READ)
        return shm
    }

    private fun ensureBound(airlock: Boolean): IDomovoi? {
        val targetRef = if (airlock) airlockService else localService
        targetRef.get()?.let { existing ->
            if (existing.asBinder().isBinderAlive) return existing
        }

        val action = if (airlock) ACTION_BIND_AIRLOCK else ACTION_BIND_LOCAL
        val intent = Intent(action).apply { setPackage(DOMOVOI_PACKAGE) }
        val latch = CountDownLatch(1)

        val conn = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                targetRef.set(IDomovoi.Stub.asInterface(service))
                latch.countDown()
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                targetRef.set(null)
            }

            override fun onBindingDied(name: ComponentName?) {
                targetRef.set(null)
                latch.countDown()
            }

            override fun onNullBinding(name: ComponentName?) {
                targetRef.set(null)
                latch.countDown()
            }
        }

        val bound = try {
            appContext.bindService(intent, conn, Context.BIND_AUTO_CREATE)
        } catch (_: SecurityException) {
            false
        }
        if (!bound) return null

        val connected = latch.await(3, TimeUnit.SECONDS)
        val boundService = targetRef.get()
        if (!connected || boundService == null) {
            unbindSafe(conn)
            return null
        }

        if (airlock) {
            unbindSafe(airlockConnection)
            airlockConnection = conn
        } else {
            unbindSafe(localConnection)
            localConnection = conn
        }

        return boundService
    }

    private fun unbindSafe(conn: ServiceConnection?) {
        if (conn == null) return
        try {
            appContext.unbindService(conn)
        } catch (_: Exception) {
            // Already unbound.
        }
    }

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    companion object {
        const val CHANNEL_NAME = "com.openhearth.domovoi/client"
        const val DOMOVOI_PACKAGE = "com.openhearth.domovoi"
        const val ACTION_BIND_LOCAL = "com.openhearth.domovoi.ACTION_BIND_LOCAL"
        const val ACTION_BIND_AIRLOCK = "com.openhearth.domovoi.ACTION_BIND_AIRLOCK"
        const val NEVER_LEAVE_THRESHOLD = 100
    }
}
