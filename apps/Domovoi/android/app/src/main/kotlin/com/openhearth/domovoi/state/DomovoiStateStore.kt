package com.openhearth.domovoi.state

import android.content.Context
import android.os.Bundle

/**
 * Typed client for [DomovoiStateProvider]. Safe to call from main UI,
 * `:inference`, and `:airlock` processes with strict cross-process consistency.
 */
object DomovoiStateStore {
    const val KEY_AIRLOCK_ENABLED = "airlock_master_enabled"
    const val KEY_RESIDENT_MB = "resident_mb"
    const val KEY_LAST_TRIM = "last_trim_level"
    const val KEY_STOVE_HOST = "stove_host"
    const val KEY_STOVE_PORT = "stove_port"
    const val KEY_STOVE_PAIRED = "stove_paired"
    const val KEY_STOVE_ENC_KEY = "stove_enc_key"
    const val PROVIDER_KEY_PREFIX = "enc_key_"

    data class StoveConfig(
        val host: String,
        val port: Int,
        val encryptedKey: String?,
    ) {
        val isConfigured: Boolean
            get() = host.isNotBlank() && port in 1..65535 && !encryptedKey.isNullOrBlank()
    }

    data class StateSnapshot(
        val airlockEnabled: Boolean,
        val residentMb: Int,
        val lastTrimLevel: Int,
        val stoveHost: String,
        val stovePort: Int,
        val stovePaired: Boolean,
        val savedProviders: List<String>,
    )

    fun isAirlockEnabled(context: Context): Boolean {
        val extras = Bundle().apply { putBoolean(DomovoiStateProvider.EXTRA_DEFAULT, false) }
        val res = context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_GET_BOOL,
            KEY_AIRLOCK_ENABLED,
            extras,
        )
        return res?.getBoolean(DomovoiStateProvider.EXTRA_VALUE, false) ?: false
    }

    fun setAirlockEnabled(context: Context, enabled: Boolean) {
        val extras = Bundle().apply { putBoolean(DomovoiStateProvider.EXTRA_VALUE, enabled) }
        context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_PUT_BOOL,
            KEY_AIRLOCK_ENABLED,
            extras,
        )
    }

    fun getResidentMb(context: Context): Int = getInt(context, KEY_RESIDENT_MB, 0)

    fun setResidentMb(context: Context, mb: Int) = putInt(context, KEY_RESIDENT_MB, mb)

    fun getLastTrimLevel(context: Context): Int = getInt(context, KEY_LAST_TRIM, 0)

    fun setLastTrimLevel(context: Context, level: Int) = putInt(context, KEY_LAST_TRIM, level)

    fun putEncryptedProviderKey(context: Context, providerId: String, encryptedValue: String) {
        putString(context, "$PROVIDER_KEY_PREFIX$providerId", encryptedValue)
    }

    fun getEncryptedProviderKey(context: Context, providerId: String): String? {
        return getString(context, "$PROVIDER_KEY_PREFIX$providerId")
    }

    fun deleteProviderKey(context: Context, providerId: String) {
        deleteKey(context, "$PROVIDER_KEY_PREFIX$providerId")
    }

    fun listSavedProviders(context: Context): List<String> {
        val res = context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_LIST_PREFIX,
            PROVIDER_KEY_PREFIX,
            null,
        )
        val keys = res?.getStringArrayList(DomovoiStateProvider.EXTRA_KEYS) ?: emptyList()
        return keys.map { it.removePrefix(PROVIDER_KEY_PREFIX) }
    }

    fun saveStoveConfig(context: Context, host: String, port: Int, encryptedKey: String) {
        putString(context, KEY_STOVE_HOST, host)
        putInt(context, KEY_STOVE_PORT, port)
        putString(context, KEY_STOVE_ENC_KEY, encryptedKey)
    }

    fun getStoveConfig(context: Context): StoveConfig {
        val host = getString(context, KEY_STOVE_HOST) ?: ""
        val port = getInt(context, KEY_STOVE_PORT, 4663)
        val encKey = getString(context, KEY_STOVE_ENC_KEY)
        return StoveConfig(host = host, port = port, encryptedKey = encKey)
    }

    fun clearStoveConfig(context: Context) {
        deleteKey(context, KEY_STOVE_HOST)
        deleteKey(context, KEY_STOVE_PORT)
        deleteKey(context, KEY_STOVE_ENC_KEY)
    }

    fun getSnapshot(context: Context): StateSnapshot {
        val res = context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_GET_SNAPSHOT,
            null,
            null,
        )
        return StateSnapshot(
            airlockEnabled = res?.getBoolean(KEY_AIRLOCK_ENABLED, false) ?: false,
            residentMb = res?.getInt(KEY_RESIDENT_MB, 0) ?: 0,
            lastTrimLevel = res?.getInt(KEY_LAST_TRIM, 0) ?: 0,
            stoveHost = res?.getString(KEY_STOVE_HOST, "") ?: "",
            stovePort = res?.getInt(KEY_STOVE_PORT, 4663) ?: 4663,
            stovePaired = res?.getBoolean(KEY_STOVE_PAIRED, false) ?: false,
            savedProviders = res?.getStringArrayList(DomovoiStateProvider.EXTRA_PROVIDERS)
                ?: emptyList(),
        )
    }

    private fun getString(context: Context, key: String): String? {
        val res = context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_GET_STRING,
            key,
            null,
        )
        return res?.getString(DomovoiStateProvider.EXTRA_VALUE)
    }

    private fun putString(context: Context, key: String, value: String) {
        val extras = Bundle().apply { putString(DomovoiStateProvider.EXTRA_VALUE, value) }
        context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_PUT_STRING,
            key,
            extras,
        )
    }

    private fun deleteKey(context: Context, key: String) {
        context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_DELETE_KEY,
            key,
            null,
        )
    }

    private fun getInt(context: Context, key: String, defaultValue: Int): Int {
        val extras = Bundle().apply { putInt(DomovoiStateProvider.EXTRA_DEFAULT, defaultValue) }
        val res = context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_GET_INT,
            key,
            extras,
        )
        return res?.getInt(DomovoiStateProvider.EXTRA_VALUE, defaultValue) ?: defaultValue
    }

    private fun putInt(context: Context, key: String, value: Int) {
        val extras = Bundle().apply { putInt(DomovoiStateProvider.EXTRA_VALUE, value) }
        context.contentResolver.call(
            DomovoiStateProvider.CONTENT_URI,
            DomovoiStateProvider.METHOD_PUT_INT,
            key,
            extras,
        )
    }
}
