package com.openhearth.domovoi

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import com.openhearth.domovoi.ipc.IDomovoi
import com.openhearth.domovoi.state.DomovoiStateStore
import com.openhearth.domovoi.state.KeystoreVault
import com.openhearth.domovoi.vault.ModelVaultInspector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, HOST_CHANNEL)
            .setMethodCallHandler { call, result -> handleHostCall(call, result) }
    }

    override fun onDestroy() {
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun handleHostCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setAirlockEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                ioExecutor.execute {
                    DomovoiStateStore.setAirlockEnabled(applicationContext, enabled)
                    postSuccess(result, enabled)
                }
            }
            "getAirlockEnabled" -> {
                ioExecutor.execute {
                    postSuccess(result, DomovoiStateStore.isAirlockEnabled(applicationContext))
                }
            }
            "saveProviderKey" -> {
                val provider = call.argument<String>("provider") ?: ""
                val apiKey = call.argument<String>("apiKey") ?: ""
                if (provider.isBlank() || apiKey.isBlank()) {
                    result.error("INVALID_ARGS", "Provider and key are required.", null)
                    return
                }
                ioExecutor.execute {
                    try {
                        val encrypted = encryptWithKeystore(apiKey)
                        // Verify round-trip Keystore decryption before committing.
                        val verified = decryptWithKeystore(encrypted)
                        if (verified != apiKey) {
                            postError(result, "KEYSTORE_ERROR", "Keystore round-trip verification failed.")
                            return@execute
                        }
                        DomovoiStateStore.putEncryptedProviderKey(applicationContext, provider, encrypted)
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        postError(result, "KEYSTORE_ERROR", e.message ?: "Keystore encryption failed.")
                    }
                }
            }
            "hasProviderKey" -> {
                val provider = call.argument<String>("provider") ?: ""
                ioExecutor.execute {
                    val encrypted = DomovoiStateStore.getEncryptedProviderKey(applicationContext, provider)
                    val usable = if (encrypted.isNullOrBlank()) {
                        false
                    } else {
                        try {
                            decryptWithKeystore(encrypted).isNotBlank()
                        } catch (_: Exception) {
                            false
                        }
                    }
                    postSuccess(result, usable)
                }
            }
            "getSavedProviders" -> {
                ioExecutor.execute {
                    val providers = DomovoiStateStore.listSavedProviders(applicationContext).filter { id ->
                        val enc = DomovoiStateStore.getEncryptedProviderKey(applicationContext, id)
                        if (enc.isNullOrBlank()) {
                            false
                        } else {
                            try {
                                decryptWithKeystore(enc).isNotBlank()
                            } catch (_: Exception) {
                                false
                            }
                        }
                    }
                    postSuccess(result, providers)
                }
            }
            "deleteProviderKey" -> {
                val provider = call.argument<String>("provider") ?: ""
                ioExecutor.execute {
                    DomovoiStateStore.deleteProviderKey(applicationContext, provider)
                    postSuccess(result, true)
                }
            }
            "saveStoveConfig" -> {
                val host = call.argument<String>("host")?.trim() ?: ""
                val port = call.argument<Int>("port") ?: 4663
                val derivedKeyBase64 = call.argument<String>("derivedKeyBase64")?.trim() ?: ""
                if (host.isBlank() || port !in 1..65535 || derivedKeyBase64.isBlank()) {
                    result.error("INVALID_ARGS", "Stove host, port, and derived key are required.", null)
                    return
                }
                ioExecutor.execute {
                    try {
                        val encrypted = encryptWithKeystore(derivedKeyBase64)
                        val verified = decryptWithKeystore(encrypted)
                        if (verified != derivedKeyBase64) {
                            postError(result, "KEYSTORE_ERROR", "Stove key verification failed.")
                            return@execute
                        }
                        DomovoiStateStore.saveStoveConfig(applicationContext, host, port, encrypted)
                        postSuccess(result, true)
                    } catch (e: Exception) {
                        postError(result, "KEYSTORE_ERROR", e.message ?: "Stove key encryption failed.")
                    }
                }
            }
            "getStoveConfig" -> {
                ioExecutor.execute {
                    val cfg = DomovoiStateStore.getStoveConfig(applicationContext)
                    val keyUsable = cfg.encryptedKey?.let { enc ->
                        try {
                            decryptWithKeystore(enc).isNotBlank()
                        } catch (_: Exception) {
                            false
                        }
                    } ?: false
                    postSuccess(
                        result,
                        mapOf(
                            "host" to cfg.host,
                            "port" to cfg.port,
                            "paired" to (cfg.isConfigured && keyUsable),
                        ),
                    )
                }
            }
            "clearStoveConfig" -> {
                ioExecutor.execute {
                    DomovoiStateStore.clearStoveConfig(applicationContext)
                    postSuccess(result, true)
                }
            }
            "getModelsDirectory" -> {
                ioExecutor.execute {
                    postSuccess(result, ModelVaultInspector.modelsDir(applicationContext).absolutePath)
                }
            }
            "listInstalledModels" -> {
                ioExecutor.execute {
                    val artifacts = ModelVaultInspector.listInstalledArtifacts(applicationContext)
                    val mapped = artifacts.map { art ->
                        mapOf(
                            "fileName" to art.fileName,
                            "sizeBytes" to art.sizeBytes,
                            "sha256" to art.sha256,
                        )
                    }
                    postSuccess(result, mapped)
                }
            }
            "deleteModelFile" -> {
                val fileName = call.argument<String>("fileName") ?: ""
                ioExecutor.execute {
                    val deleted = ModelVaultInspector.deleteSafeArtifact(applicationContext, fileName)
                    postSuccess(result, deleted)
                }
            }
            "launchShareSheet" -> {
                val packet = call.argument<String>("packet") ?: ""
                val sendIntent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, packet)
                }
                val chooser = Intent.createChooser(sendIntent, "Share scrubbed packet")
                startActivity(chooser)
                result.success(true)
            }
            "getVaultMetrics" -> {
                ioExecutor.execute {
                    val snapshot = DomovoiStateStore.getSnapshot(applicationContext)
                    val artifacts = ModelVaultInspector.listInstalledArtifacts(applicationContext)
                    postSuccess(
                        result,
                        mapOf(
                            "residentMb" to snapshot.residentMb,
                            "idleUnloadSeconds" to 60,
                            "lastTrimLevel" to snapshot.lastTrimLevel,
                            "airlockEnabled" to snapshot.airlockEnabled,
                            "stoveHost" to snapshot.stoveHost,
                            "stovePort" to snapshot.stovePort,
                            "stovePaired" to snapshot.stovePaired,
                            "savedProviders" to snapshot.savedProviders,
                            "installedFiles" to artifacts.map { it.fileName },
                            "onnxRuntimeAvailable" to ModelVaultInspector.isOnnxRuntimeAvailable(),
                            "litertRuntimeAvailable" to ModelVaultInspector.isLiteRtRuntimeAvailable(),
                        ),
                    )
                }
            }
            "unloadIdleModels" -> {
                ioExecutor.execute {
                    val signaled = signalLocalServiceUnload()
                    postSuccess(result, signaled)
                }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Binds to `DomovoiLocalService` in `:inference` and invokes
     * `IDomovoi.hintUnloadIdleModels()` over Android Binder.
     */
    private fun signalLocalServiceUnload(): Boolean {
        val intent = Intent(ACTION_BIND_LOCAL).setPackage(packageName)
        val latch = CountDownLatch(1)
        val binderRef = AtomicReference<IDomovoi?>(null)
        val conn = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                binderRef.set(IDomovoi.Stub.asInterface(service))
                latch.countDown()
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                binderRef.set(null)
            }

            override fun onBindingDied(name: ComponentName?) {
                binderRef.set(null)
                latch.countDown()
            }

            override fun onNullBinding(name: ComponentName?) {
                binderRef.set(null)
                latch.countDown()
            }
        }

        val bound = try {
            applicationContext.bindService(intent, conn, Context.BIND_AUTO_CREATE)
        } catch (_: Exception) {
            false
        }
        if (!bound) return false

        return try {
            val connected = latch.await(3, TimeUnit.SECONDS)
            val svc = binderRef.get()
            if (connected && svc != null) {
                svc.hintUnloadIdleModels()
                true
            } else {
                false
            }
        } catch (_: Exception) {
            false
        } finally {
            try {
                applicationContext.unbindService(conn)
            } catch (_: Exception) {
                // Already unbound.
            }
        }
    }

    internal fun encryptWithKeystore(plainText: String): String =
        KeystoreVault.encryptWithKeystore(plainText)

    internal fun decryptWithKeystore(encodedCipherText: String): String =
        KeystoreVault.decryptWithKeystore(encodedCipherText)

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    companion object {
        const val HOST_CHANNEL = "com.openhearth.domovoi/host"
        const val ACTION_BIND_LOCAL = "com.openhearth.domovoi.ACTION_BIND_LOCAL"
    }
}
