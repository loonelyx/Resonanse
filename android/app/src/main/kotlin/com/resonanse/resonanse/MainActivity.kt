package com.resonanse.resonanse

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import com.ryanheise.audioservice.AudioServiceActivity

class MainActivity : AudioServiceActivity() {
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
