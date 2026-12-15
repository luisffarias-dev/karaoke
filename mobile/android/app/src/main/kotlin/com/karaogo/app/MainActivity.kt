package com.karaogo.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.os.Environment
import android.app.ActivityManager
import android.os.Debug
import android.media.AudioManager
import android.media.AudioDeviceInfo
import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private val CHANNEL = "karaoke/permissions"
    private val REQUEST_MIC_CODE = 1001
    private var pendingResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        window.addFlags(
            WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).setMethodCallHandler { call, result ->

            if (call.method == "wifiSettings" || call.method == "storageSettings") {
                try {
                    val intent = if (call.method == "wifiSettings") {
                        Intent(Settings.ACTION_WIFI_SETTINGS)
                    } else if (Build.VERSION.SDK_INT >= 30) {
                        Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName"))
                    } else {
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                    }
                    try { startActivity(intent) } catch (_: Exception) {
                        startActivity(Intent(Settings.ACTION_SETTINGS))
                    }
                    result.success(true)
                } catch (e: Exception) { result.error("SETTINGS", e.message, null) }
            } else if (call.method == "diagnostics") {
                val manager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
                val memory = ActivityManager.MemoryInfo()
                manager.getMemoryInfo(memory)
                result.success(mapOf(
                    "ramAvailableMb" to memory.availMem / 1048576,
                    "ramTotalMb" to memory.totalMem / 1048576,
                    "appPssMb" to Debug.getPss() / 1024,
                    "lowMemory" to memory.lowMemory,
                    "thermalStatus" to if (Build.VERSION.SDK_INT >= 29) (getSystemService(POWER_SERVICE) as android.os.PowerManager).currentThermalStatus else -1,
                    "storageAllowed" to if (Build.VERSION.SDK_INT >= 30) Environment.isExternalStorageManager() else (ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED)
                ))
            } else if (call.method == "audioDevices") {
                val manager = getSystemService(AUDIO_SERVICE) as AudioManager
                result.success(manager.getDevices(AudioManager.GET_DEVICES_ALL).map { device ->
                    val kind = when (device.type) {
                        AudioDeviceInfo.TYPE_HDMI -> "HDMI"
                        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Headset"
                        AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> "Fone"
                        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET -> "USB"
                        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "Microfone interno"
                        else -> "Tipo ${device.type}"
                    }
                    mapOf("id" to device.id, "name" to "$kind - ${device.productName}", "input" to device.isSource, "output" to device.isSink)
                })
            } else if (call.method == "requestMic") {

                if (
                    ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                ) {
                    result.success(true)
                } else if (pendingResult != null) {
                    result.error(
                        "REQUEST_PENDING",
                        "Solicitação de permissão em andamento.",
                        null
                    )
                } else {
                    pendingResult = result

                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(Manifest.permission.RECORD_AUDIO),
                        REQUEST_MIC_CODE
                    )
                }

            } else {
                result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(
            requestCode,
            permissions,
            grantResults
        )

        if (requestCode == REQUEST_MIC_CODE) {
            val granted =
                grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED

            pendingResult?.success(granted)
            pendingResult = null
        }
    }
}