package com.resonanse.resonanse

import android.app.Activity
import android.app.ActivityManager
import android.content.ClipData
import android.content.ClipboardManager
import android.graphics.Color
import android.content.Intent
import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.OpenableColumns
import android.view.Display
import android.view.View
import android.webkit.MimeTypeMap
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.ryanheise.audioservice.AudioServiceActivity
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.content.FileProvider
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import java.io.File
import java.io.IOException

class MainActivity : AudioServiceActivity() {
    private val secureStorageAlias = "resonanse_secure_storage_v1"
    private val secureStoragePreferences = "resonanse_secure_values"
    private val audioPickerRequestCode = 41044
    private val maxAudioFileBytes = 50L * 1024L * 1024L
    private val maxEmbeddedArtworkBytes = 8 * 1024 * 1024
    private var pendingAudioPickerResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/external_links",
        ).setMethodCallHandler { call, result ->
            if (call.method != "openHttpsUrl") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val rawUrl = call.argument<String>("url")
            val uri = rawUrl?.let(Uri::parse)
            if (uri == null || uri.scheme != "https") {
                result.success(false)
                return@setMethodCallHandler
            }

            try {
                startActivity(Intent(Intent.ACTION_VIEW, uri))
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/diagnostic_share",
        ).setMethodCallHandler { call, result ->
            if (call.method != "shareText") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val text = call.argument<String>("text")?.trim()
            val title = call.argument<String>("title")?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: "Диагностический отчёт Resonanse"
            if (text.isNullOrEmpty() || text.length > 128 * 1024) {
                result.success(false)
                return@setMethodCallHandler
            }
            try {
                val shareIntent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, text)
                    putExtra(Intent.EXTRA_SUBJECT, title)
                }
                startActivity(Intent.createChooser(shareIntent, title))
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/account_export",
        ).setMethodCallHandler { call, result ->
            if (call.method != "shareJson") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val json = call.argument<String>("json")?.trim()
            if (json.isNullOrEmpty() || json.toByteArray(Charsets.UTF_8).size > 8 * 1024 * 1024) {
                result.success(false)
                return@setMethodCallHandler
            }
            try {
                val exportDirectory = File(cacheDir, "account_exports").apply {
                    if (!exists() && !mkdirs()) throw IOException("Could not create export cache")
                }
                exportDirectory.listFiles()?.forEach { it.delete() }
                val exportFile = File(exportDirectory, "resonanse-account-export.json")
                exportFile.writeText(json, Charsets.UTF_8)
                val exportUri = FileProvider.getUriForFile(
                    this,
                    "$packageName.fileprovider",
                    exportFile,
                )
                val title = "Экспорт данных Resonanse"
                val shareIntent = Intent(Intent.ACTION_SEND).apply {
                    type = "application/json"
                    putExtra(Intent.EXTRA_STREAM, exportUri)
                    putExtra(Intent.EXTRA_SUBJECT, title)
                    clipData = ClipData.newRawUri("Resonanse account export", exportUri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivity(Intent.createChooser(shareIntent, title))
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/secure_storage",
        ).setMethodCallHandler { call, result ->
            val key = call.argument<String>("key")
            if (key.isNullOrBlank()) {
                result.error("invalid_key", "Secure storage key is required", null)
                return@setMethodCallHandler
            }

            try {
                when (call.method) {
                    // A failed read must never destroy the stored value. A
                    // KeyPermanentlyInvalidatedException here is recoverable
                    // (biometric/lockscreen change, restored device); deleting
                    // the record would make an account with an uncopied
                    // recovery key permanently unrecoverable.
                    "read" -> try {
                        result.success(readSecureValue(key))
                    } catch (error: Exception) {
                        result.error(
                            "secure_storage_unavailable",
                            "Secure storage value could not be read",
                            error.javaClass.simpleName,
                        )
                    }
                    "write" -> {
                        val value = call.argument<String>("value")
                        if (value == null) {
                            result.error("invalid_value", "Secure storage value is required", null)
                        } else {
                            try {
                                writeSecureValue(key, value)
                                result.success(true)
                            } catch (error: Exception) {
                                // Only a failed write may leave a half-written
                                // or unreadable entry behind, so this is the
                                // one path allowed to drop the record.
                                removeSecureValue(key)
                                result.error(
                                    "secure_storage_error",
                                    "Secure storage write failed",
                                    error.javaClass.simpleName,
                                )
                            }
                        }
                    }
                    "delete" -> {
                        removeSecureValue(key)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error(
                    "secure_storage_error",
                    "Secure storage operation failed",
                    error.javaClass.simpleName,
                )
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/audio_picker",
        ).setMethodCallHandler { call, result ->
            if (call.method != "pickAudio") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingAudioPickerResult != null) {
                result.error("picker_busy", "Audio picker is already open", null)
                return@setMethodCallHandler
            }

            pendingAudioPickerResult = result
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "audio/*"
            }
            try {
                startActivityForResult(intent, audioPickerRequestCode)
            } catch (error: Exception) {
                pendingAudioPickerResult = null
                result.error("picker_unavailable", "No audio file picker is available", error.message)
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/audio_metadata",
        ).setMethodCallHandler { call, result ->
            if (call.method != "readFile") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")?.trim()
            if (path.isNullOrEmpty()) {
                result.error("invalid_path", "Audio file path is required", null)
                return@setMethodCallHandler
            }

            Thread {
                try {
                    val metadata = readAudioMetadata(path)
                    runOnUiThread { result.success(metadata) }
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error(
                            "metadata_read_failed",
                            "Could not read audio metadata",
                            error.message,
                        )
                    }
                }
            }.start()
        }

        val performanceChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.resonanse.app/performance",
        )
        this.performanceChannel = performanceChannel
        performanceChannel.setMethodCallHandler { call, result ->
            if (call.method == "setRefreshRatePolicy") {
                interactiveRefreshRate = call.argument<Boolean>("interactive") ?: true
                applyRefreshRatePolicy()
                result.success(null)
                return@setMethodCallHandler
            }
            if (call.method != "getProfile" && call.method != "getDiagnostics") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            if (call.method == "getDiagnostics") {
                val memoryInfo = ActivityManager.MemoryInfo().also(activityManager::getMemoryInfo)
                result.success(
                    mapOf(
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "supportedAbis" to Build.SUPPORTED_ABIS.toList(),
                        "isLowRamDevice" to activityManager.isLowRamDevice,
                        "memoryClassMb" to activityManager.memoryClass,
                        "availableMemoryMb" to (memoryInfo.availMem / (1024L * 1024L)),
                        "totalMemoryMb" to (memoryInfo.totalMem / (1024L * 1024L)),
                        "isLowMemory" to memoryInfo.lowMemory,
                        "thermalStatus" to currentThermalStatus(),
                    ),
                )
                return@setMethodCallHandler
            }
            result.success(
                mapOf(
                    "isLowRamDevice" to activityManager.isLowRamDevice,
                    "memoryClassMb" to activityManager.memoryClass,
                    "thermalStatus" to currentThermalStatus(),
                ) + displayProfile(),
            )
        }
        registerThermalStatusListener()
    }

    private var performanceChannel: MethodChannel? = null
    private var thermalStatusListener: PowerManager.OnThermalStatusChangedListener? = null

    /// PowerManager thermal status (0 NONE … 6 SHUTDOWN); 0 where the API is
    /// unavailable (below Android 10).
    private fun currentThermalStatus(): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return PowerManager.THERMAL_STATUS_NONE
        return try {
            (getSystemService(Context.POWER_SERVICE) as PowerManager).currentThermalStatus
        } catch (_: Exception) {
            PowerManager.THERMAL_STATUS_NONE
        }
    }

    /// Pushes thermal status changes to Dart, where PerformanceModeService
    /// lowers the background shader's quality rung before the SoC throttles
    /// the whole frame. Memory class alone never saw those devices coming.
    private fun registerThermalStatusListener() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || thermalStatusListener != null) return
        try {
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            val listener = PowerManager.OnThermalStatusChangedListener { status ->
                runOnUiThread {
                    performanceChannel?.invokeMethod("thermalStatus", status)
                }
            }
            powerManager.addThermalStatusListener(listener)
            thermalStatusListener = listener
        } catch (_: Exception) {
            // Thermal reporting is an optimisation input, never a requirement.
        }
    }

    private fun unregisterThermalStatusListener() {
        val listener = thermalStatusListener ?: return
        thermalStatusListener = null
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        try {
            (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .removeThermalStatusListener(listener)
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        unregisterThermalStatusListener()
        performanceChannel = null
        super.onDestroy()
    }

    @Deprecated("Deprecated in Android; required for compatibility with Android 8")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != audioPickerRequestCode) return

        val result = pendingAudioPickerResult ?: return
        pendingAudioPickerResult = null
        if (resultCode != Activity.RESULT_OK) {
            result.success(null)
            return
        }

        val uri = data?.data
        if (uri == null) {
            result.error("missing_file", "The file picker returned no audio file", null)
            return
        }

        Thread {
            try {
                val pickedFile = copyPickedAudioToCache(uri)
                runOnUiThread { result.success(pickedFile) }
            } catch (error: AudioFileTooLargeException) {
                runOnUiThread {
                    result.error(
                        "file_too_large",
                        "Audio file is larger than 50 MiB",
                        error.message,
                    )
                }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error(
                        "audio_copy_failed",
                        "Could not prepare the selected audio file",
                        error.message,
                    )
                }
            }
        }.start()
    }

    private fun copyPickedAudioToCache(uri: Uri): Map<String, Any> {
        val metadata = queryPickedAudioMetadata(uri)
        if (metadata.size != null && metadata.size > maxAudioFileBytes) {
            throw AudioFileTooLargeException()
        }

        val safeName = sanitizeAudioFileName(metadata.name, uri)
        val pickerCache = File(cacheDir, "audio_picker").apply {
            if (!exists() && !mkdirs()) {
                throw IOException("Could not create audio picker cache")
            }
        }
        val destination = File.createTempFile("upload_", "_$safeName", pickerCache)

        try {
            val input = contentResolver.openInputStream(uri)
                ?: throw IOException("Could not open selected audio file")
            var copiedBytes = 0L
            input.buffered().use { source ->
                destination.outputStream().buffered().use { target ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = source.read(buffer)
                        if (count < 0) break
                        copiedBytes += count
                        if (copiedBytes > maxAudioFileBytes) {
                            throw AudioFileTooLargeException()
                        }
                        target.write(buffer, 0, count)
                    }
                }
            }
            if (copiedBytes <= 0L) throw IOException("Selected audio file is empty")

            return mapOf(
                "path" to destination.absolutePath,
                "name" to safeName,
                "size" to copiedBytes,
            )
        } catch (error: Exception) {
            destination.delete()
            throw error
        }
    }

    private fun queryPickedAudioMetadata(uri: Uri): PickedAudioMetadata {
        var name: String? = null
        var size: Long? = null
        contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                    name = cursor.getString(nameIndex)
                }
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                    size = cursor.getLong(sizeIndex)
                }
            }
        }
        return PickedAudioMetadata(name, size)
    }

    private fun sanitizeAudioFileName(rawName: String?, uri: Uri): String {
        val cleanedName = rawName
            ?.substringAfterLast('/')
            ?.substringAfterLast('\\')
            ?.replace(Regex("[^\\p{L}\\p{N}._ -]"), "_")
            ?.trim()
            .orEmpty()
        val originalExtension = cleanedName.substringAfterLast('.', "").lowercase()
            .takeIf { it in setOf("mp3", "wav", "ogg", "m4a", "flac") }
        val mimeType = contentResolver.getType(uri)?.lowercase()
        val mimeExtension = when (mimeType) {
            "audio/mpeg", "audio/mp3" -> "mp3"
            "audio/wav", "audio/x-wav" -> "wav"
            "audio/ogg", "application/ogg" -> "ogg"
            "audio/mp4", "audio/m4a", "audio/x-m4a" -> "m4a"
            "audio/flac", "audio/x-flac" -> "flac"
            else -> mimeType
                ?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
                ?.takeIf { it in setOf("mp3", "wav", "ogg", "m4a", "flac") }
        }
        val extension = originalExtension ?: mimeExtension
        var baseName = if (originalExtension != null) {
            cleanedName.substringBeforeLast('.')
        } else {
            cleanedName
        }.trim().take(100)
        if (baseName.isBlank() || baseName == "." || baseName == "..") {
            baseName = "track"
        }
        return extension?.let { "$baseName.$it" } ?: baseName
    }

    private data class PickedAudioMetadata(val name: String?, val size: Long?)

    private fun readAudioMetadata(path: String): Map<String, Any?> {
        val file = File(path)
        if (!file.isFile || !file.canRead()) {
            throw IOException("Audio file is not readable")
        }

        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            val embeddedPicture = retriever.embeddedPicture
                ?.takeIf { it.isNotEmpty() && it.size <= maxEmbeddedArtworkBytes }
            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
            return mapOf(
                "title" to retriever
                    .extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() },
                "artist" to retriever
                    .extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() },
                "album" to retriever
                    .extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() },
                "durationMs" to durationMs,
                "picture" to embeddedPicture,
            )
        } finally {
            retriever.release()
        }
    }

    private class AudioFileTooLargeException : IOException("Audio file exceeds 50 MiB")

    private fun getOrCreateSecureKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(secureStorageAlias, null) as? SecretKey)?.let { return it }

        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        keyGenerator.init(
            KeyGenParameterSpec.Builder(
                secureStorageAlias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return keyGenerator.generateKey()
    }

    private fun writeSecureValue(key: String, value: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecureKey())
        val ciphertext = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val payload = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(ciphertext, Base64.NO_WRAP)
        getSharedPreferences(secureStoragePreferences, Context.MODE_PRIVATE)
            .edit()
            .putString(key, payload)
            .apply()
    }

    private fun removeSecureValue(key: String) {
        getSharedPreferences(secureStoragePreferences, Context.MODE_PRIVATE)
            .edit()
            .remove(key)
            .apply()
    }

    private fun readSecureValue(key: String): String? {
        val payload = getSharedPreferences(secureStoragePreferences, Context.MODE_PRIVATE)
            .getString(key, null) ?: return null
        val parts = payload.split(":", limit = 2)
        if (parts.size != 2) return null
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            getOrCreateSecureKey(),
            GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP)),
        )
        return String(
            cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)),
            Charsets.UTF_8,
        )
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableTransparentSystemBars()
        applyRefreshRatePolicy()
    }

    override fun onResume() {
        super.onResume()
        // Several OEM skins (MIUI, One UI, ColorOS) reset a window's preferred
        // display mode when the activity is re-shown or the power profile
        // changes, so the request is re-applied rather than made once.
        applyRefreshRatePolicy()
    }

    /// Whether the window currently asks for the fastest display mode. Driven
    /// from Dart (`setRefreshRatePolicy`): true while the user touches the
    /// screen and for a few seconds after, false when the app is just playing
    /// music with nobody interacting. Starts true so launch feels as before.
    private var interactiveRefreshRate = true

    /// Applies the current refresh-rate policy to the window.
    ///
    /// Interactive: the fastest display mode that keeps the current resolution.
    /// Android defaults many apps to 60 Hz on a 90/120 Hz panel unless the
    /// window states a preference: the OEM's "adaptive" policy only promotes
    /// apps it recognises. `preferredDisplayModeId` is the documented,
    /// API 23+ way for an app to opt in.
    ///
    /// Idle: the 60 Hz mode at the current resolution. Why not simply keep
    /// the fastest mode all the time: Impeller rasterises the whole scene on
    /// every vsync it is asked for, so while a track plays and the screen is
    /// on, a 120 Hz panel costs twice the GPU work of a 60 Hz one for the
    /// same picture — the ambient background refreshes at 30 Hz regardless,
    /// and the player animations were designed for 60. Touch is the one
    /// signal that the extra frames are actually being looked at (scrolling,
    /// gestures), so it is the one thing that raises the rate. Clearing the
    /// preference instead of pinning 60 was rejected: OEM defaults for
    /// unrecognised apps differ (some stay at 120), which would make the
    /// saving depend on the phone rather than on this policy.
    ///
    /// Modes are filtered to the current physical resolution on purpose. Some
    /// devices expose a faster mode only at a lower resolution, and silently
    /// dropping the user's screen resolution to gain frames is not a trade this
    /// app may make on its own.
    private fun applyRefreshRatePolicy() {
        val display = currentDisplay() ?: return
        val activeMode = display.mode ?: return
        val sameResolution = display.supportedModes
            ?.filter {
                it.physicalWidth == activeMode.physicalWidth &&
                    it.physicalHeight == activeMode.physicalHeight
            }
            ?.takeIf { it.isNotEmpty() }
            ?: return

        // A low-RAM device that cannot sustain 120 fps is better off at a stable
        // 60: a higher target there just converts into dropped frames and heat.
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val wantFastest = interactiveRefreshRate && !activityManager.isLowRamDevice

        val target = if (wantFastest) {
            sameResolution.maxByOrNull { it.refreshRate }
        } else {
            // Closest to 60 Hz without going below it: 48/30 Hz video modes are
            // not for UI, and a panel that only offers 90 keeps 90.
            sameResolution
                .filter { it.refreshRate >= 59f }
                .minByOrNull { Math.abs(it.refreshRate - 60f) }
                ?: sameResolution.minByOrNull { it.refreshRate }
        } ?: return
        if (window.attributes.preferredDisplayModeId == target.modeId) return

        try {
            val attributes = window.attributes
            attributes.preferredDisplayModeId = target.modeId
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                attributes.preferredRefreshRate = target.refreshRate
            }
            window.attributes = attributes
            // Dart sizes its raster-time budget from the refresh rate; tell it
            // the rate this window now asks for (delivered only once Dart has
            // registered its handler — earlier calls are simply dropped).
            performanceChannel?.invokeMethod("refreshRate", target.refreshRate.toDouble())
        } catch (_: Exception) {
            // A refused mode request must never be fatal: the app simply keeps
            // whatever rate the system chose.
        }
    }

    @Suppress("DEPRECATION")
    private fun currentDisplay(): Display? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            windowManager.defaultDisplay
        }
    } catch (_: Exception) {
        null
    }

    /// Refresh rates this window can actually use, for the Dart performance
    /// profile. Reports the current rate plus every rate available at the
    /// current resolution.
    private fun displayProfile(): Map<String, Any?> {
        val display = currentDisplay()
        val activeMode = display?.mode
        val availableRates = display?.supportedModes
            ?.filter {
                activeMode == null ||
                    (it.physicalWidth == activeMode.physicalWidth &&
                        it.physicalHeight == activeMode.physicalHeight)
            }
            ?.map { it.refreshRate.toDouble() }
            ?.distinct()
            ?.sorted()
            ?: emptyList()
        return mapOf(
            "refreshRate" to (activeMode?.refreshRate?.toDouble() ?: display?.refreshRate?.toDouble()),
            "availableRefreshRates" to availableRates,
        )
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
