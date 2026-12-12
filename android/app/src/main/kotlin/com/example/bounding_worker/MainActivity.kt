package com.example.bounding_worker

import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.speech.SpeechRecognizer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var groundDistance: GroundDistanceSensors? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        groundDistance = GroundDistanceSensors(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bounding_worker/audio")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasLocalRecognizer" -> result.success(
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
                    )
                    "listenTone" -> {
                        val tone = try {
                            ToneGenerator(AudioManager.STREAM_MUSIC, 70)
                        } catch (_: RuntimeException) {
                            null
                        }
                        tone?.startTone(ToneGenerator.TONE_PROP_BEEP, 140)
                        // 효과음이 마이크에 들어가지 않도록 잠깐 기다립니다.
                        Handler(Looper.getMainLooper()).postDelayed({
                            tone?.release()
                            result.success(null)
                        }, 220)
                    }
                    "warningVibration" -> result.success(playWarningVibration())
                    else -> result.notImplemented()
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        groundDistance?.close()
        groundDistance = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    private fun playWarningVibration(): Boolean {
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            getSystemService(Vibrator::class.java)
        } ?: return false
        if (!vibrator.hasVibrator()) return false

        // View의 터치 피드백과 별도로 두 번의 경고 진동을 보냅니다.
        val pattern = longArrayOf(0, 240, 100, 240)
        when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> vibrator.vibrate(
                VibrationEffect.createWaveform(pattern, -1),
                VibrationAttributes.createForUsage(VibrationAttributes.USAGE_ACCESSIBILITY)
            )
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O -> vibrator.vibrate(
                VibrationEffect.createWaveform(pattern, -1)
            )
            else -> vibrator.vibrate(pattern, -1)
        }
        return true
    }
}
