import java.util.Properties
import java.io.FileInputStream
import java.security.KeyStore
import java.security.MessageDigest

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

fun releaseSigningValue(propertyName: String, environmentName: String): String? =
    System.getenv(environmentName)?.trim()?.takeIf { it.isNotEmpty() }
        ?: (keystoreProperties[propertyName] as String?)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

val releaseStorePath = releaseSigningValue("storeFile", "CM_KEYSTORE_PATH")
val releaseStorePassword = releaseSigningValue("storePassword", "CM_KEYSTORE_PASSWORD")
val releaseKeyAlias = releaseSigningValue("keyAlias", "CM_KEY_ALIAS")
val releaseKeyPassword = releaseSigningValue("keyPassword", "CM_KEY_PASSWORD")
val releaseSigningConfigured = listOf(
    releaseStorePath,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
).all { !it.isNullOrBlank() }
val releaseSigningRequested = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}
val expectedReleaseCertificateSha256 =
    "29fc301b471ffafd3693e35f7a8cfe76118b8318ff089d5d84f5ddc29c483b9a"

if (releaseSigningRequested && !releaseSigningConfigured) {
    throw GradleException(
        "Release signing is required. Configure android/key.properties or " +
            "CM_KEYSTORE_PATH, CM_KEYSTORE_PASSWORD, CM_KEY_ALIAS and CM_KEY_PASSWORD.",
    )
}
if (releaseSigningRequested && !file(releaseStorePath!!).isFile) {
    throw GradleException("Release keystore does not exist: $releaseStorePath")
}
if (releaseSigningRequested) {
    val certificateSha256 = try {
        val storeType = if (
            releaseStorePath!!.endsWith(".p12", ignoreCase = true) ||
            releaseStorePath!!.endsWith(".pfx", ignoreCase = true)
        ) {
            "PKCS12"
        } else {
            "JKS"
        }
        val keyStore = KeyStore.getInstance(storeType)
        FileInputStream(file(releaseStorePath!!)).use {
            keyStore.load(it, releaseStorePassword!!.toCharArray())
        }
        val certificate = keyStore.getCertificate(releaseKeyAlias!!)
            ?: throw GradleException("Release signing alias has no certificate")
        MessageDigest.getInstance("SHA-256")
            .digest(certificate.encoded)
            .joinToString("") { byte -> "%02x".format(byte) }
    } catch (error: GradleException) {
        throw error
    } catch (_error: Exception) {
        throw GradleException("Unable to verify the configured release certificate")
    }
    if (certificateSha256 != expectedReleaseCertificateSha256) {
        throw GradleException(
            "Unexpected Android release certificate. See " +
                "docs/release/ANDROID_SIGNING_CERTIFICATE.json.",
        )
    }
}

android {
    namespace = "com.resonanse.resonanse"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    signingConfigs {
        if (releaseSigningConfigured) {
            create("release") {
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                storeFile = file(releaseStorePath!!)
                storePassword = releaseStorePassword
            }
        }
    }

    defaultConfig {
        applicationId = "com.resonanse.resonanse"
        minSdk = flutter.minSdkVersion
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
        }
        getByName("profile") {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            signingConfig = signingConfigs.getByName("debug")
        }
        release {
            if (releaseSigningConfigured) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

flutter {
    source = "../.."
}
