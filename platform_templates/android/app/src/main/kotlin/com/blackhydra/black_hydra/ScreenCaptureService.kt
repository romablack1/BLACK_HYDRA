package com.blackhydra.black_hydra

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.DisplayMetrics
import android.view.WindowManager
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicLong

class ScreenCaptureService : Service() {
    private var foregroundReady = false
    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var workerThread: HandlerThread? = null
    private var workerHandler: Handler? = null
    private var projectionCallback: MediaProjection.Callback? = null
    private val lastFrameAt = AtomicLong(0L)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        try {
            // The Activity starts this service only after the user has accepted
            // createScreenCaptureIntent(). Android 14+ requires the mediaProjection
            // foreground type before getMediaProjection() is called.
            startForegroundCompat()
            foregroundReady = true
        } catch (error: Exception) {
            MainActivity.completeProjectionStart(false, "Не удалось запустить foreground service: ${error.message}")
            MainActivity.emitCaptureStatus(false, "Foreground service failed: ${error.message}")
            stopSelf()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!foregroundReady) return START_NOT_STICKY
        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, 0) ?: 0
        val data = if (Build.VERSION.SDK_INT >= 33) {
            intent?.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_RESULT_DATA)
        }
        if (data == null || resultCode == 0) {
            MainActivity.completeProjectionStart(false, "Не получен результат системного разрешения MediaProjection.")
            MainActivity.emitCaptureStatus(false, "Нет данных разрешения MediaProjection.")
            stopSelf(startId)
            return START_NOT_STICKY
        }
        startProjection(resultCode, data)
        return START_NOT_STICKY
    }

    private fun startForegroundCompat() {
        val notification = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
                .setContentTitle("BLACK HYDRA — трансляция экрана")
                .setContentText("Экран передаётся только авторизованным клиентам узла.")
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setCategory(Notification.CATEGORY_SERVICE)
                .setOngoing(true)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setContentTitle("BLACK HYDRA — трансляция экрана")
                .setContentText("Трансляция экрана активна.")
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setOngoing(true)
                .build()
        }
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(CHANNEL_ID, "BLACK HYDRA screen capture", NotificationManager.IMPORTANCE_LOW)
        channel.description = "Показывает, когда BLACK HYDRA передаёт экран устройства."
        manager.createNotificationChannel(channel)
    }

    private fun startProjection(resultCode: Int, data: Intent) {
        if (projection != null) stopCapture()
        try {
            val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val createdProjection = manager.getMediaProjection(resultCode, data)
                ?: throw IllegalStateException("MediaProjectionManager вернул null.")
            projection = createdProjection

            val metrics = DisplayMetrics()
            val windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay.getRealMetrics(metrics)
            val width = metrics.widthPixels.coerceAtLeast(1)
            val height = metrics.heightPixels.coerceAtLeast(1)
            val density = metrics.densityDpi

            val captureThread = HandlerThread("HydraScreenCapture").apply { start() }
            workerThread = captureThread
            val captureHandler = Handler(captureThread.looper)
            workerHandler = captureHandler

            val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
            imageReader = reader
            reader.setOnImageAvailableListener({ availableReader -> onImageAvailable(availableReader) }, captureHandler)

            val callback = object : MediaProjection.Callback() {
                override fun onStop() {
                    stopCapture(stopProjection = false)
                    MainActivity.emitCaptureStatus(false, "Системная трансляция экрана Android остановлена.")
                    stopSelf()
                }
            }
            projectionCallback = callback
            createdProjection.registerCallback(callback, captureHandler)

            // Android 14+ permits one VirtualDisplay per user-approved projection.
            val createdDisplay = createdProjection.createVirtualDisplay(
                "BLACK HYDRA Screen",
                width,
                height,
                density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                captureHandler
            ) ?: throw IllegalStateException("MediaProjection.createVirtualDisplay вернул null.")
            virtualDisplay = createdDisplay

            MainActivity.emitCaptureStatus(true, "MediaProjection активен.")
            MainActivity.completeProjectionStart(true)
        } catch (error: Exception) {
            stopCapture()
            MainActivity.emitCaptureStatus(false, "Не удалось начать захват экрана: ${error.message}")
            MainActivity.completeProjectionStart(false, error.message ?: "MediaProjection failed")
            stopSelf()
        }
    }

    private fun onImageAvailable(reader: ImageReader) {
        var image: Image? = null
        var fullBitmap: Bitmap? = null
        var croppedBitmap: Bitmap? = null
        var outputBitmap: Bitmap? = null
        var stream: ByteArrayOutputStream? = null
        try {
            val acquired = reader.acquireLatestImage() ?: return
            image = acquired
            val now = System.currentTimeMillis()
            if (now - lastFrameAt.get() < FRAME_INTERVAL_MS) return
            lastFrameAt.set(now)

            val plane = acquired.planes.firstOrNull() ?: return
            val buffer = plane.buffer
            val pixelStride = plane.pixelStride
            val rowStride = plane.rowStride
            if (pixelStride <= 0 || rowStride <= 0) return
            val rowPadding = (rowStride - pixelStride * acquired.width).coerceAtLeast(0)
            val paddedWidth = acquired.width + rowPadding / pixelStride
            fullBitmap = Bitmap.createBitmap(paddedWidth, acquired.height, Bitmap.Config.ARGB_8888)
            fullBitmap?.copyPixelsFromBuffer(buffer)
            croppedBitmap = Bitmap.createBitmap(fullBitmap ?: return, 0, 0, acquired.width, acquired.height)
            fullBitmap?.recycle()
            fullBitmap = null

            val cropped = croppedBitmap ?: return
            val maxDimension = 1280
            val scale = minOf(1.0, maxDimension.toDouble() / maxOf(cropped.width, cropped.height))
            outputBitmap = if (scale < 1.0) {
                Bitmap.createScaledBitmap(
                    cropped,
                    (cropped.width * scale).toInt().coerceAtLeast(1),
                    (cropped.height * scale).toInt().coerceAtLeast(1),
                    true
                )
            } else {
                cropped
            }
            if (outputBitmap !== cropped) {
                cropped.recycle()
            }
            // outputBitmap owns the final pixels in both branches; clear the
            // second reference so the finally block recycles it only once.
            croppedBitmap = null

            val outputStream = ByteArrayOutputStream()
            stream = outputStream
            outputBitmap?.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, outputStream)
            val frameBytes = outputStream.toByteArray()
            if (frameBytes.isNotEmpty()) MainActivity.emitScreenFrame(frameBytes)
        } catch (_: Exception) {
            // A dropped frame is preferable to terminating the foreground capture service.
        } finally {
            try { stream?.close() } catch (_: Exception) {}
            try { outputBitmap?.recycle() } catch (_: Exception) {}
            try { croppedBitmap?.recycle() } catch (_: Exception) {}
            try { fullBitmap?.recycle() } catch (_: Exception) {}
            try { image?.close() } catch (_: Exception) {}
        }
    }

    private fun stopCapture(stopProjection: Boolean = true) {
        try { virtualDisplay?.release() } catch (_: Exception) {}
        virtualDisplay = null
        try { imageReader?.setOnImageAvailableListener(null, null) } catch (_: Exception) {}
        try { imageReader?.close() } catch (_: Exception) {}
        imageReader = null
        try {
            val callback = projectionCallback
            if (callback != null) projection?.unregisterCallback(callback)
        } catch (_: Exception) {}
        projectionCallback = null
        if (stopProjection) {
            try { projection?.stop() } catch (_: Exception) {}
        }
        projection = null
        try { workerThread?.quitSafely() } catch (_: Exception) {}
        workerThread = null
        workerHandler = null
    }

    override fun onDestroy() {
        stopCapture()
        if (foregroundReady) {
            if (Build.VERSION.SDK_INT >= 24) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        }
        MainActivity.emitCaptureStatus(false, "Захват экрана остановлен.")
        super.onDestroy()
    }

    companion object {
        const val EXTRA_RESULT_CODE = "hydra_projection_result_code"
        const val EXTRA_RESULT_DATA = "hydra_projection_result_data"
        private const val CHANNEL_ID = "black_hydra_screen_capture"
        private const val NOTIFICATION_ID = 8218
        private const val FRAME_INTERVAL_MS = 1000L
        private const val JPEG_QUALITY = 62
    }
}
