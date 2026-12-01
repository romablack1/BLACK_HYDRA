package com.blackhydra.black_hydra

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.BatteryManager
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.content.IntentFilter
import android.view.WindowManager
import android.text.TextUtils
import java.io.File
import java.io.FileOutputStream
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val platformChannelName = "black_hydra/platform"
    private val hostChannelName = "black_hydra/host"
    private val frameChannelName = "black_hydra/screen_frames"
    private val captureStatusChannelName = "black_hydra/screen_capture_status"
    private val projectionRequestCode = 8217
    private val notificationRequestCode = 8216
    private val filePickerRequestCode = 8218
    private var pendingFilePickerResult: MethodChannel.Result? = null
    private var pendingProjectionResult: MethodChannel.Result? = null
    private val projectionStartTimeout = Runnable {
        finishProjectionRequest(
            success = false,
            errorCode = "PROJECTION_START_TIMEOUT",
            message = "Android не подтвердил запуск MediaProjection за 15 секунд. Проверь разрешения и системное уведомление."
        )
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        currentActivity = this
    }

    override fun onDestroy() {
        if (currentActivity === this) currentActivity = null
        mainHandler.removeCallbacks(projectionStartTimeout)
        pendingFilePickerResult?.success(null)
        pendingFilePickerResult = null
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, platformChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "appDataDirectory" -> result.success(filesDir.absolutePath)
                    "downloadsDirectory" -> result.success(resolveDownloadsDirectory())
                    "pickUploadFile" -> launchFilePicker(result)
                    "clearPickedFileTemp" -> {
                        val directory = uploadStagingDirectory()
                        result.success(!directory.exists() || directory.deleteRecursively())
                    }
                    "launchMoonlight" -> launchMoonlight(result)
                    "openUrl" -> {
                        val raw = call.argument<String>("url")
                        if (raw.isNullOrBlank()) {
                            result.error("BAD_URL", "URL is empty", null)
                        } else {
                            try {
                                val uri = Uri.parse(raw)
                                if (uri.scheme != "https" && uri.scheme != "http") {
                                    result.error("BAD_SCHEME", "Only HTTP and HTTPS URLs are allowed.", null)
                                    return@setMethodCallHandler
                                }
                                startActivity(Intent(Intent.ACTION_VIEW, uri))
                                result.success(true)
                            } catch (error: Exception) {
                                result.error("OPEN_URL_FAILED", error.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, hostChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "downloadsDirectory" -> {
                        try { result.success(resolveDownloadsDirectory()) }
                        catch (error: Exception) { result.error("DOWNLOADS_DIR_FAILED", error.message, null) }
                    }
                    "pickUploadFile" -> launchFilePicker(result)
                    "clearPickedFileTemp" -> {
                        try {
                            val directory = uploadStagingDirectory()
                            if (directory.exists()) directory.deleteRecursively()
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("CLEAR_UPLOAD_TEMP_FAILED", error.message, null)
                        }
                    }
                    "isAccessibilityEnabled" -> result.success(isHydraAccessibilityEnabled())
                    "openAccessibilitySettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("ACCESSIBILITY_SETTINGS_FAILED", error.message, null)
                        }
                    }
                    "requestScreenCapture" -> requestScreenCapture(result)
                    "stopScreenCapture" -> {
                        stopService(Intent(this, ScreenCaptureService::class.java))
                        result.success(true)
                    }
                    "dispatchGesture" -> {
                        val service = HydraAccessibilityService.instance
                        if (service == null) {
                            result.success(false)
                        } else {
                            val action = call.argument<String>("action") ?: ""
                            val x = call.argument<Double>("x") ?: 0.0
                            val y = call.argument<Double>("y") ?: 0.0
                            val endX = call.argument<Double>("endX")
                            val endY = call.argument<Double>("endY")
                            val duration = call.argument<Int>("durationMs") ?: 250
                            result.success(service.dispatchRemoteGesture(action, x, y, endX, endY, duration))
                        }
                    }
                    "performGlobalAction" -> {
                        val action = call.argument<String>("action") ?: ""
                        result.success(HydraAccessibilityService.instance?.performRemoteGlobalAction(action) ?: false)
                    }
                    "setFocusedText" -> {
                        val text = call.argument<String>("text") ?: ""
                        result.success(HydraAccessibilityService.instance?.setFocusedText(text) ?: false)
                    }
                    "getDeviceTelemetry" -> {
                        try {
                            result.success(readDeviceTelemetry())
                        } catch (error: Exception) {
                            result.error("TELEMETRY_FAILED", error.message, null)
                        }
                    }
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        if (enabled) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, frameChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    frameSink = events
                }

                override fun onCancel(arguments: Any?) {
                    frameSink = null
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, captureStatusChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    captureStatusSink = events
                }

                override fun onCancel(arguments: Any?) {
                    captureStatusSink = null
                }
            })
    }

    private fun readDeviceTelemetry(): Map<String, Any?> {
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memoryInfo = ActivityManager.MemoryInfo()
        activityManager.getMemoryInfo(memoryInfo)
        val totalBytes = memoryInfo.totalMem.coerceAtLeast(0L)
        val availableBytes = memoryInfo.availMem.coerceIn(0L, totalBytes)

        val batteryManager = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        val capacity = batteryManager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            .takeIf { it in 0..100 }
        val batteryIntent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val temperatureTenths = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
            ?: Int.MIN_VALUE
        val temperature = if (temperatureTenths != Int.MIN_VALUE) temperatureTenths / 10.0 else null

        return mapOf(
            "ramTotalGb" to totalBytes.toDouble() / 1024.0 / 1024.0 / 1024.0,
            "ramFreeGb" to availableBytes.toDouble() / 1024.0 / 1024.0 / 1024.0,
            "ramUsedGb" to (totalBytes - availableBytes).toDouble() / 1024.0 / 1024.0 / 1024.0,
            "batteryPercent" to capacity,
            "batteryTemperatureC" to temperature
        )
    }

    private fun launchFilePicker(result: MethodChannel.Result) {
        if (pendingFilePickerResult != null) {
            result.error("FILE_PICKER_PENDING", "A file selection dialog is already open.", null)
            return
        }
        pendingFilePickerResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            startActivityForResult(intent, filePickerRequestCode)
        } catch (error: Exception) {
            pendingFilePickerResult = null
            result.error("FILE_PICKER_FAILED", error.message, null)
        }
    }

    private fun completeFilePicker(resultCode: Int, data: Intent?) {
        val pending = pendingFilePickerResult
        pendingFilePickerResult = null
        if (pending == null) return
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            pending.success(null)
            return
        }

        // ACTION_OPEN_DOCUMENT returns a content:// URI, not a filesystem path.
        // Stage it into app-private storage off the UI thread so large cloud or
        // SAF documents do not block Android's Activity/Flutter event loop.
        val uri = data.data!!
        Thread({
            var temporary: File? = null
            try {
                val displayName = queryDisplayName(uri) ?: "upload.bin"
                var safeName = File(displayName.replace('\\', '/')).name
                    .replace(Regex("[\\r\\n\\u0000<>:\"|?*]"), "_")
                    .trim()
                    .trimEnd('.', ' ')
                    .ifBlank { "upload.bin" }
                if (safeName == "." || safeName == "..") safeName = "upload.bin"
                if (safeName.startsWith('.')) safeName = "upload_${safeName.trimStart('.')}"
                if (safeName.endsWith(".part", ignoreCase = true)) safeName = "${safeName.dropLast(5)}.upload"
                val reservedBase = safeName.substringBefore('.').uppercase()
                if (reservedBase in setOf("CON", "PRN", "AUX", "NUL") ||
                    Regex("^(COM|LPT)[1-9]$", RegexOption.IGNORE_CASE).matches(reservedBase)) {
                    safeName = "upload_$safeName"
                }
                if (safeName.length > 180) safeName = safeName.take(180)
                val directory = uploadStagingDirectory()
                if (!directory.exists() && !directory.mkdirs()) {
                    throw IllegalStateException("Не удалось создать временную папку загрузки.")
                }
                val staged = File(directory, "${System.currentTimeMillis()}_${safeName}")
                val temporaryFile = File(directory, "${staged.name}.copying")
                temporary = temporaryFile
                val input = contentResolver.openInputStream(uri)
                    ?: throw IllegalStateException("Не удалось открыть выбранный документ.")
                var total = 0L
                input.use { source ->
                    FileOutputStream(temporaryFile).use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val count = source.read(buffer)
                            if (count < 0) break
                            if (count == 0) continue
                            output.write(buffer, 0, count)
                            total += count.toLong()
                        }
                        output.flush()
                        output.fd.sync()
                    }
                }
                if (temporaryFile.length() != total) {
                    throw IllegalStateException("Размер временного файла не совпал с количеством прочитанных байтов.")
                }
                if (!temporaryFile.renameTo(staged)) {
                    throw IllegalStateException("Не удалось завершить копирование выбранного документа.")
                }
                temporary = null
                runOnUiThread {
                    pending.success(mapOf("name" to safeName, "path" to staged.absolutePath, "size" to total))
                }
            } catch (error: Exception) {
                try { temporary?.delete() } catch (_: Exception) { }
                runOnUiThread {
                    pending.error("FILE_READ_FAILED", error.message ?: "Не удалось подготовить выбранный файл.", null)
                }
            }
        }, "BlackHydra-FilePicker-Staging").apply {
            isDaemon = true
            start()
        }
    }

    private fun uploadStagingDirectory(): File {
        val external = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: cacheDir
        return File(external, "BlackHydra_UploadStaging")
    }

    private fun queryDisplayName(uri: Uri): String? {
        var cursor: Cursor? = null
        return try {
            cursor = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            if (cursor != null && cursor.moveToFirst()) {
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0) cursor.getString(index) else null
            } else null
        } finally {
            cursor?.close()
        }
    }

    private fun resolveDownloadsDirectory(): String {
        val external = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir
        val directory = File(external, "BlackHydra_Drop")
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Не удалось создать каталог ${directory.absolutePath}")
        }
        return directory.absolutePath
    }

    private fun requestScreenCapture(result: MethodChannel.Result) {
        if (pendingProjectionResult != null) {
            result.error("PROJECTION_PENDING", "A screen capture permission request is already open.", null)
            return
        }
        pendingProjectionResult = result

        // The notification permission is useful but is not the MediaProjection
        // consent itself. If Android 13+ denies POST_NOTIFICATIONS, continue to
        // the mandatory system screen-capture consent dialog.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), notificationRequestCode)
            return
        }
        launchProjectionConsent()
    }

    private fun launchProjectionConsent() {
        try {
            val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            startActivityForResult(manager.createScreenCaptureIntent(), projectionRequestCode)
        } catch (error: Exception) {
            finishProjectionRequest(false, "PROJECTION_REQUEST_FAILED", error.message ?: "Не удалось запросить разрешение MediaProjection.")
        }
    }

    @Deprecated("Deprecated in Android API; retained for FlutterActivity compatibility")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != notificationRequestCode) return
        // Notification permission denial must not be treated as denial of the
        // separate MediaProjection user-consent dialog.
        launchProjectionConsent()
    }

    @Deprecated("Deprecated in Android API; retained for FlutterActivity compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == filePickerRequestCode) {
            completeFilePicker(resultCode, data)
            return
        }
        if (requestCode != projectionRequestCode) return

        if (resultCode != Activity.RESULT_OK || data == null) {
            finishProjectionRequest(false, "PROJECTION_DENIED", "Пользователь отменил системное разрешение на захват экрана.")
            return
        }

        try {
            val serviceIntent = Intent(this, ScreenCaptureService::class.java).apply {
                putExtra(ScreenCaptureService.EXTRA_RESULT_CODE, resultCode)
                putExtra(ScreenCaptureService.EXTRA_RESULT_DATA, data)
            }
            // Arm the timeout before asking Android to start the service. This
            // avoids a race where the service reports success before the timer
            // has been registered on the Activity thread.
            mainHandler.removeCallbacks(projectionStartTimeout)
            mainHandler.postDelayed(projectionStartTimeout, 15_000L)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(serviceIntent)
            } else {
                startService(serviceIntent)
            }
        } catch (error: Exception) {
            finishProjectionRequest(false, "PROJECTION_SERVICE_FAILED", error.message ?: "Не удалось запустить foreground service.")
        }
    }

    private fun finishProjectionRequest(success: Boolean, errorCode: String = "PROJECTION_FAILED", message: String? = null) {
        mainHandler.removeCallbacks(projectionStartTimeout)
        val pending = pendingProjectionResult
        pendingProjectionResult = null
        if (success) {
            pending?.success(true)
        } else {
            pending?.success(false)
            emitCaptureStatus(false, message ?: errorCode)
        }
    }

    private fun isHydraAccessibilityEnabled(): Boolean {
        val expected = ComponentName(this, HydraAccessibilityService::class.java).flattenToString()
        val enabled = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ) ?: return false
        val splitter = TextUtils.SimpleStringSplitter(':')
        splitter.setString(enabled)
        while (splitter.hasNext()) {
            if (splitter.next().equals(expected, ignoreCase = true)) return true
        }
        return false
    }

    private fun launchMoonlight(result: MethodChannel.Result) {
        val candidates = listOf("com.limelight", "com.limelight.unofficial", "com.limelight.debug")
        val launchIntent = candidates
            .asSequence()
            .mapNotNull { packageName -> packageManager.getLaunchIntentForPackage(packageName) }
            .firstOrNull()

        if (launchIntent == null) {
            result.error("MOONLIGHT_NOT_INSTALLED", "Moonlight for Android was not found. Install the official Moonlight client first.", null)
            return
        }
        try {
            startActivity(launchIntent)
            result.success(true)
        } catch (error: Exception) {
            result.error("MOONLIGHT_LAUNCH_FAILED", error.message, null)
        }
    }

    companion object {
        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        private var currentActivity: MainActivity? = null

        @Volatile
        private var frameSink: EventChannel.EventSink? = null

        @Volatile
        private var captureStatusSink: EventChannel.EventSink? = null

        fun completeProjectionStart(success: Boolean, message: String? = null) {
            mainHandler.post {
                val activity = currentActivity
                if (activity != null) {
                    if (success) activity.finishProjectionRequest(true)
                    else activity.finishProjectionRequest(false, "PROJECTION_START_FAILED", message)
                }
            }
        }

        fun emitScreenFrame(jpegBytes: ByteArray) {
            mainHandler.post {
                frameSink?.success(mapOf("mime" to "image/jpeg", "bytes" to jpegBytes))
            }
        }

        fun emitCaptureStatus(active: Boolean, message: String? = null) {
            mainHandler.post {
                captureStatusSink?.success(mapOf("active" to active, "message" to message))
            }
        }
    }
}
