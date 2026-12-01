package com.openhearth.domovoi.vault

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException

/**
 * Read-only model vault ContentProvider guarded by signature permission
 * com.openhearth.permission.USE_DOMOVOI.
 */
class ModelVaultProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") {
            throw SecurityException("ModelVaultProvider is strictly read-only.")
        }
        val ctx = context ?: throw FileNotFoundException("Provider context unavailable.")
        val fileName = uri.lastPathSegment?.replace("..", "")
            ?: throw FileNotFoundException("Missing model asset name.")
        val modelsDir = File(ctx.filesDir, "models")
        val target = File(modelsDir, fileName)
        if (!target.canonicalPath.startsWith(modelsDir.canonicalPath) || !target.exists()) {
            throw FileNotFoundException("Model asset not installed: $fileName")
        }
        return ParcelFileDescriptor.open(target, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String = "application/octet-stream"

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}
