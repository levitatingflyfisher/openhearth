package com.openhearth.domovoi

import android.content.Context
import android.content.Intent
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, HOST_CHANNEL)
            .setMethodCallHandler { call, result -> handleHostCall(call, result) }
    }

    private fun handleHostCall(call: MethodCall, result: MethodChannel.Result) {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        when (call.method) {
            "setAirlockEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                prefs.edit().putBoolean(KEY_AIRLOCK_ENABLED, enabled).commit()
                result.success(enabled)
            }
            "getAirlockEnabled" -> {
                result.success(prefs.getBoolean(KEY_AIRLOCK_ENABLED, false))
            }
            "saveProviderKey" -> {
                val provider = call.argument<String>("provider") ?: ""
                val apiKey = call.argument<String>("apiKey") ?: ""
                if (provider.isBlank() || apiKey.isBlank()) {
                    result.error("INVALID_ARGS", "Provider and key are required.", null)
                    return
                }
                try {
                    val encrypted = encryptWithKeystore(apiKey)
                    prefs.edit().putString("enc_key_$provider", encrypted).apply()
                    result.success(true)
                } catch (e: Exception) {
                    result.error("KEYSTORE_ERROR", e.message ?: "Keystore encryption failed.", null)
                }
            }
            "hasProviderKey" -> {
                val provider = call.argument<String>("provider") ?: ""
                result.success(!prefs.getString("enc_key_$provider", null).isNullOrEmpty())
            }
            "deleteProviderKey" -> {
                val provider = call.argument<String>("provider") ?: ""
                prefs.edit().remove("enc_key_$provider").apply()
                result.success(true)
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
                val residentMb = prefs.getInt(KEY_RESIDENT_MB, 0)
                val lastTrimLevel = prefs.getInt(KEY_LAST_TRIM, 0)
                result.success(
                    mapOf(
                        "residentMb" to residentMb,
                        "idleUnloadSeconds" to 60,
                        "lastTrimLevel" to lastTrimLevel,
                        "airlockEnabled" to prefs.getBoolean(KEY_AIRLOCK_ENABLED, false),
                    ),
                )
            }
            "unloadIdleModels" -> {
                prefs.edit().putInt(KEY_RESIDENT_MB, 0).apply()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun getOrCreateKeystoreSecretKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = keyStore.getKey(KEYSTORE_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            ANDROID_KEYSTORE,
        )
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun encryptWithKeystore(plainText: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKeystoreSecretKey())
        val iv = cipher.iv
        val cipherText = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(iv.size + cipherText.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(cipherText, 0, combined, iv.size, cipherText.size)
        return Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    companion object {
        const val HOST_CHANNEL = "com.openhearth.domovoi/host"
        const val PREFS_NAME = "domovoi_airlock_prefs"
        const val KEY_AIRLOCK_ENABLED = "airlock_master_enabled"
        const val KEY_RESIDENT_MB = "resident_mb"
        const val KEY_LAST_TRIM = "last_trim_level"
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val KEYSTORE_ALIAS = "openhearth_domovoi_airlock_key_v1"
    }
}
