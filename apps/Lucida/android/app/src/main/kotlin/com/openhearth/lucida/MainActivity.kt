package com.openhearth.lucida

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.openhearth.lucida/media_permissions"
        private const val MEDIA_PERMISSION_REQUEST_CODE = 4201
    }

    private var pendingPermissionResult: MethodChannel.Result? = null

    private fun requiredReadImagesPermission(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestReadImagesPermission" -> {
                        val permission = requiredReadImagesPermission()
                        if (ContextCompat.checkSelfPermission(this, permission) ==
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success("granted")
                            return@setMethodCallHandler
                        }
                        if (pendingPermissionResult != null) {
                            result.success("denied")
                            return@setMethodCallHandler
                        }
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(permission),
                            MEDIA_PERMISSION_REQUEST_CODE,
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == MEDIA_PERMISSION_REQUEST_CODE) {
            val callback = pendingPermissionResult
            pendingPermissionResult = null
            if (callback != null) {
                val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
                if (granted) {
                    callback.success("granted")
                } else {
                    val permission = requiredReadImagesPermission()
                    val canAskAgain = ActivityCompat.shouldShowRequestPermissionRationale(
                        this,
                        permission,
                    )
                    callback.success(if (canAskAgain) "denied" else "permanentlyDenied")
                }
            }
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}
