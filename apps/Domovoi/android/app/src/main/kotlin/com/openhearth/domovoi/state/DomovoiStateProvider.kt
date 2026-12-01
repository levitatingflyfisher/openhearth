package com.openhearth.domovoi.state

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.net.Uri
import android.os.Bundle

/**
 * Single-source-of-truth SQLite-backed internal ContentProvider (`exported=false`)
 * serving live cross-process state across main UI, `:inference`, and `:airlock`
 * over Android Binder without stale per-process `MODE_PRIVATE` SharedPreferences.
 */
class DomovoiStateProvider : ContentProvider() {
    private lateinit var dbHelper: StateDbHelper

    override fun onCreate(): Boolean {
        val ctx = context ?: return false
        dbHelper = StateDbHelper(ctx.applicationContext)
        return true
    }

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val out = Bundle()
        when (method) {
            METHOD_GET_STRING -> {
                if (!arg.isNullOrEmpty()) {
                    out.putString(EXTRA_VALUE, readValue(arg))
                }
            }
            METHOD_PUT_STRING -> {
                val value = extras?.getString(EXTRA_VALUE)
                if (!arg.isNullOrEmpty() && value != null) {
                    writeValue(arg, value)
                    out.putBoolean(EXTRA_OK, true)
                }
            }
            METHOD_DELETE_KEY -> {
                if (!arg.isNullOrEmpty()) {
                    deleteValue(arg)
                    out.putBoolean(EXTRA_OK, true)
                }
            }
            METHOD_GET_BOOL -> {
                val defaultValue = extras?.getBoolean(EXTRA_DEFAULT, false) ?: false
                val raw = if (!arg.isNullOrEmpty()) readValue(arg) else null
                out.putBoolean(EXTRA_VALUE, raw?.toBooleanStrictOrNull() ?: defaultValue)
            }
            METHOD_PUT_BOOL -> {
                val value = extras?.getBoolean(EXTRA_VALUE, false) ?: false
                if (!arg.isNullOrEmpty()) {
                    writeValue(arg, value.toString())
                    out.putBoolean(EXTRA_OK, true)
                }
            }
            METHOD_GET_INT -> {
                val defaultValue = extras?.getInt(EXTRA_DEFAULT, 0) ?: 0
                val raw = if (!arg.isNullOrEmpty()) readValue(arg) else null
                out.putInt(EXTRA_VALUE, raw?.toIntOrNull() ?: defaultValue)
            }
            METHOD_PUT_INT -> {
                val value = extras?.getInt(EXTRA_VALUE, 0) ?: 0
                if (!arg.isNullOrEmpty()) {
                    writeValue(arg, value.toString())
                    out.putBoolean(EXTRA_OK, true)
                }
            }
            METHOD_LIST_PREFIX -> {
                val prefix = arg ?: ""
                out.putStringArrayList(EXTRA_KEYS, listKeysWithPrefix(prefix))
            }
            METHOD_GET_SNAPSHOT -> {
                out.putBoolean(
                    DomovoiStateStore.KEY_AIRLOCK_ENABLED,
                    readValue(DomovoiStateStore.KEY_AIRLOCK_ENABLED)?.toBooleanStrictOrNull() ?: false,
                )
                out.putInt(
                    DomovoiStateStore.KEY_RESIDENT_MB,
                    readValue(DomovoiStateStore.KEY_RESIDENT_MB)?.toIntOrNull() ?: 0,
                )
                out.putInt(
                    DomovoiStateStore.KEY_LAST_TRIM,
                    readValue(DomovoiStateStore.KEY_LAST_TRIM)?.toIntOrNull() ?: 0,
                )
                out.putString(
                    DomovoiStateStore.KEY_STOVE_HOST,
                    readValue(DomovoiStateStore.KEY_STOVE_HOST) ?: "",
                )
                out.putInt(
                    DomovoiStateStore.KEY_STOVE_PORT,
                    readValue(DomovoiStateStore.KEY_STOVE_PORT)?.toIntOrNull() ?: 4663,
                )
                out.putBoolean(
                    DomovoiStateStore.KEY_STOVE_PAIRED,
                    !readValue(DomovoiStateStore.KEY_STOVE_ENC_KEY).isNullOrEmpty() &&
                        !readValue(DomovoiStateStore.KEY_STOVE_HOST).isNullOrEmpty(),
                )
                val providerKeys = listKeysWithPrefix(DomovoiStateStore.PROVIDER_KEY_PREFIX)
                val providers = ArrayList(
                    providerKeys.map { it.removePrefix(DomovoiStateStore.PROVIDER_KEY_PREFIX) },
                )
                out.putStringArrayList(EXTRA_PROVIDERS, providers)
            }
        }
        return out
    }

    private fun readValue(key: String): String? {
        val db = dbHelper.readableDatabase
        db.query(
            TABLE_KV,
            arrayOf(COL_VALUE),
            "$COL_KEY = ?",
            arrayOf(key),
            null,
            null,
            null,
        ).use { cursor ->
            return if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    }

    private fun writeValue(key: String, value: String) {
        val db = dbHelper.writableDatabase
        val values = ContentValues().apply {
            put(COL_KEY, key)
            put(COL_VALUE, value)
        }
        db.insertWithOnConflict(TABLE_KV, null, values, SQLiteDatabase.CONFLICT_REPLACE)
    }

    private fun deleteValue(key: String) {
        val db = dbHelper.writableDatabase
        db.delete(TABLE_KV, "$COL_KEY = ?", arrayOf(key))
    }

    private fun listKeysWithPrefix(prefix: String): ArrayList<String> {
        val keys = ArrayList<String>()
        val db = dbHelper.readableDatabase
        db.query(
            TABLE_KV,
            arrayOf(COL_KEY),
            "$COL_KEY LIKE ?",
            arrayOf("$prefix%"),
            null,
            null,
            "$COL_KEY ASC",
        ).use { cursor ->
            while (cursor.moveToNext()) {
                keys.add(cursor.getString(0))
            }
        }
        return keys
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String = "vnd.android.cursor.item/vnd.openhearth.domovoi.state"

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0

    private class StateDbHelper(context: Context) :
        SQLiteOpenHelper(context, DB_NAME, null, DB_VERSION) {
        override fun onConfigure(db: SQLiteDatabase) {
            super.onConfigure(db)
            db.enableWriteAheadLogging()
        }

        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                "CREATE TABLE $TABLE_KV ($COL_KEY TEXT PRIMARY KEY NOT NULL, $COL_VALUE TEXT NOT NULL)",
            )
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
            db.execSQL("DROP TABLE IF EXISTS $TABLE_KV")
            onCreate(db)
        }
    }

    companion object {
        const val AUTHORITY = "com.openhearth.domovoi.state"
        val CONTENT_URI: Uri = Uri.parse("content://$AUTHORITY")

        const val METHOD_GET_STRING = "get_string"
        const val METHOD_PUT_STRING = "put_string"
        const val METHOD_DELETE_KEY = "delete_key"
        const val METHOD_GET_BOOL = "get_bool"
        const val METHOD_PUT_BOOL = "put_bool"
        const val METHOD_GET_INT = "get_int"
        const val METHOD_PUT_INT = "put_int"
        const val METHOD_LIST_PREFIX = "list_prefix"
        const val METHOD_GET_SNAPSHOT = "get_snapshot"

        const val EXTRA_VALUE = "value"
        const val EXTRA_DEFAULT = "default"
        const val EXTRA_OK = "ok"
        const val EXTRA_KEYS = "keys"
        const val EXTRA_PROVIDERS = "providers"

        private const val DB_NAME = "domovoi_state.db"
        private const val DB_VERSION = 1
        private const val TABLE_KV = "kv_state"
        private const val COL_KEY = "k"
        private const val COL_VALUE = "v"
    }
}
