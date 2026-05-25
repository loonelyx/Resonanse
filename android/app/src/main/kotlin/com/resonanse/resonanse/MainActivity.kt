package com.resonanse.resonanse

import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.View
import io.flutter.embedding.engine.FlutterEngine
import com.ryanheise.audioservice.AudioServiceActivity

class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableTransparentSystemBars()
    }

    private fun enableTransparentSystemBars() {
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility =
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
        }
    }

    override fun provideFlutterEngine(context: android.content.Context): FlutterEngine? {
        // Настройка ExoPlayer буферизации для предотвращения обрывов звука
        // Увеличиваем буферы для стабильного воспроизведения
        System.setProperty("exoplayer.bufferForPlaybackMs", "5000")
        System.setProperty("exoplayer.bufferForPlaybackAfterRebufferMs", "10000")
        System.setProperty("exoplayer.minBufferMs", "15000")
        System.setProperty("exoplayer.maxBufferMs", "50000")

        return super.provideFlutterEngine(context)
    }
}
