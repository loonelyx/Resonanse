package com.resonanse.resonanse

import android.graphics.Color
import android.content.Intent
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.View
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.ryanheise.audioservice.AudioServiceActivity
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : AudioServiceActivity() {
    private val secureStorageAlias = "resonanse_secure_storage_v1"
    private val secureStoragePreferences = "resonanse_secure_values"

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
            "com.resonanse.app/secure_storage",
        ).setMethodCallHandler { call, result ->
            val key = call.argument<String>("key")
            if (key.isNullOrBlank()) {
                result.error("invalid_key", "Secure storage key is required", null)
                return@setMethodCallHandler
            }

            try {
                when (call.method) {
                    "read" -> result.success(readSecureValue(key))
                    "write" -> {
                        val value = call.argument<String>("value")
                        if (value == null) {
                            result.error("invalid_value", "Secure storage value is required", null)
                        } else {
                            writeSecureValue(key, value)
                            result.success(true)
                        }
                    }
                    "delete" -> {
                        getSharedPreferences(secureStoragePreferences, Context.MODE_PRIVATE)
                            .edit()
                            .remove(key)
                            .apply()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                getSharedPreferences(secureStoragePreferences, Context.MODE_PRIVATE)
                    .edit()
                    .remove(key)
                    .apply()
                result.error("secure_storage_error", "Secure storage operation failed", null)
            }
        }
    }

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
