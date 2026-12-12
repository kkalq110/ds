package com.example.bounding_worker

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class GroundDistanceSensors(context: Context, messenger: BinaryMessenger) :
    SensorEventListener {
    private val sensors = context.getSystemService(SensorManager::class.java)
    private val cameras = context.getSystemService(CameraManager::class.java)
    private val channel = MethodChannel(messenger, "bounding_worker/ground_distance")
    private var gravity: List<Double>? = null
    private var gravityAt = 0L
    private var gyroAt = 0L
    private var rotationSpeedSquared = 0.0
    private var hasGyro = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> result.success(call.argument<String>("cameraId")?.let(::start))
                "gravity" -> result.success(freshGravity())
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(cameraId: String): Map<String, Double>? {
        stop()
        val geometry = try {
            readGeometry(cameraId)
        } catch (_: Exception) {
            null
        } ?: return null
        val manager = sensors ?: return null
        val gravitySensor = manager.getDefaultSensor(Sensor.TYPE_GRAVITY) ?: return null
        if (!manager.registerListener(this, gravitySensor, SensorManager.SENSOR_DELAY_GAME)) {
            return null
        }
        hasGyro = manager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)?.let {
            manager.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME)
        } == true
        return geometry
    }

    private fun readGeometry(cameraId: String): Map<String, Double>? {
        val info = cameras?.getCameraCharacteristics(cameraId) ?: return null
        val active = info.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: return null
        val raw = info.get(CameraCharacteristics.SENSOR_INFO_PRE_CORRECTION_ACTIVE_ARRAY_SIZE)
        val calibrated = info.get(CameraCharacteristics.LENS_INTRINSIC_CALIBRATION)

        val fx: Double
        val fy: Double
        val cx: Double
        val cy: Double
        val skew: Double
        if (raw != null && calibrated != null && calibrated.size >= 5) {
            fx = calibrated[0].toDouble()
            fy = calibrated[1].toDouble()
            cx = calibrated[2].toDouble() + raw.left - active.left
            cy = calibrated[3].toDouble() + raw.top - active.top
            skew = calibrated[4].toDouble()
        } else {
            // 베이스 렌즈가 하나로 확인될 때 센서 크기와 초점 거리로 화각을 근사합니다.
            val focal = info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)
                ?.singleOrNull() ?: return null
            val physical = info.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE) ?: return null
            val pixels = info.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE) ?: return null
            fx = focal.toDouble() * pixels.width / physical.width
            fy = focal.toDouble() * pixels.height / physical.height
            cx = active.width() / 2.0
            cy = active.height() / 2.0
            skew = 0.0
        }
        return mapOf(
            "width" to active.width().toDouble(),
            "height" to active.height().toDouble(),
            "fx" to fx, "fy" to fy, "cx" to cx, "cy" to cy, "skew" to skew,
        )
    }

    private fun freshGravity(): List<Double>? {
        val now = SystemClock.elapsedRealtimeNanos()
        if (now - gravityAt > 250_000_000L) return null
        if (hasGyro && (now - gyroAt > 250_000_000L || rotationSpeedSquared > 0.49)) {
            return null
        }
        return gravity
    }

    override fun onSensorChanged(event: SensorEvent) {
        val x = event.values[0].toDouble()
        val y = event.values[1].toDouble()
        val z = event.values[2].toDouble()
        when (event.sensor.type) {
            Sensor.TYPE_GRAVITY -> {
                gravity = listOf(x, y, z)
                gravityAt = event.timestamp
            }
            Sensor.TYPE_GYROSCOPE -> {
                rotationSpeedSquared = x * x + y * y + z * z
                gyroAt = event.timestamp
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    fun stop() {
        sensors?.unregisterListener(this)
        gravity = null
        gravityAt = 0L
        hasGyro = false
        gyroAt = 0L
        rotationSpeedSquared = 0.0
    }

    fun close() {
        stop()
        channel.setMethodCallHandler(null)
    }
}
