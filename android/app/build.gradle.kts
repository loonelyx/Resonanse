import java.util.Properties
import java.io.FileInputStream
import java.security.KeyStore
import java.security.MessageDigest
import java.util.zip.ZipFile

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

// Keep the native libraries packaged by Android plugins aligned with the
// Flutter engine/application binaries requested by `--target-platform`.
// Without this, a single-ABI Flutter build may still inherit plugin `.so`
// files for other ABIs. Android then advertises those incomplete ABIs and a
// 32-bit device can install the APK only to fail before Flutter starts.
val flutterPlatformToAndroidAbi =
    mapOf(
        "android-arm" to "armeabi-v7a",
        "android-arm64" to "arm64-v8a",
        "android-x64" to "x86_64",
    )
val requestedFlutterPlatforms =
    providers.gradleProperty("target-platform").orNull
        ?.split(',')
        ?.map(String::trim)
        ?.filter(String::isNotEmpty)
        ?.takeIf(List<String>::isNotEmpty)
        ?: flutterPlatformToAndroidAbi.keys.toList()
val splitPerAbiRequested =
    providers.gradleProperty("split-per-abi").orNull?.toBooleanStrictOrNull() == true
val requestedAndroidAbis =
    requestedFlutterPlatforms.map { platform ->
        flutterPlatformToAndroidAbi[platform]
            ?: throw GradleException("Unsupported Flutter target platform: $platform")
    }.toSet()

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
        // Android 7.0+ is intentional; Android 8.0/8.1 physical devices are
        // part of the supported compatibility range.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        resourceConfigurations += listOf("ru")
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
            // R8 with resource shrinking: the release APK was shipping
            // unminified with Dart/Kotlin symbols in the clear, and
            // codemagic.yaml already expects mapping.txt as an artifact.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    // Flutter's Gradle plugin configures broad default ABI filters. Override
    // them after plugin application so a restricted build cannot accidentally
    // package third-party native libraries for an ABI that lacks libflutter.so
    // and libapp.so.
    buildTypes.configureEach {
        if (!splitPerAbiRequested) {
            ndk.abiFilters.clear()
            ndk.abiFilters.addAll(requestedAndroidAbis)
        }
    }
}

flutter {
    source = "../.."
}

fun registerFlutterApkAbiVerification(variantName: String) {
    val capitalizedVariant = variantName.replaceFirstChar(Char::uppercaseChar)
    val outputDirectory = layout.buildDirectory.dir("outputs/apk/$variantName")
    val verificationTask =
        tasks.register("verify${capitalizedVariant}ApkNativeRuntime") {
            group = "verification"
            description =
                "Verifies that every ABI advertised by $variantName APKs has a complete Flutter runtime."

            doLast {
                val apks =
                    outputDirectory.get().asFile
                        .listFiles { file -> file.isFile && file.extension == "apk" }
                        ?.sortedBy { file -> file.name }
                        .orEmpty()
                if (apks.isEmpty()) {
                    throw GradleException("No $variantName APK found in ${outputDirectory.get().asFile}")
                }

                val verifiedAbis = mutableSetOf<String>()
                apks.forEach { apk ->
                    ZipFile(apk).use { zip ->
                        val entries = zip.entries().asSequence().map { entry -> entry.name }.toSet()
                        val packagedAbis =
                            entries.mapNotNull { name ->
                                Regex("^lib/([^/]+)/[^/]+\\.so$").matchEntire(name)?.groupValues?.get(1)
                            }.toSet()
                        if (packagedAbis.isEmpty()) {
                            throw GradleException("${apk.name} contains no Android native libraries")
                        }
                        packagedAbis.forEach { abi ->
                            val missing =
                                listOf("libflutter.so", "libapp.so").filter { library ->
                                    "lib/$abi/$library" !in entries
                                }
                            if (missing.isNotEmpty()) {
                                throw GradleException(
                                    "${apk.name} advertises incomplete ABI $abi; missing ${missing.joinToString()}",
                                )
                            }
                        }
                        verifiedAbis.addAll(packagedAbis)
                    }
                }

                if (verifiedAbis != requestedAndroidAbis) {
                    throw GradleException(
                        "APK ABI set $verifiedAbis does not match requested Flutter ABI set $requestedAndroidAbis",
                    )
                }
                logger.lifecycle(
                    "Verified complete Flutter runtime for ${verifiedAbis.sorted().joinToString()} " +
                        "across ${apks.joinToString { apk -> apk.name }}",
                )
            }
        }

    tasks.matching { task -> task.name == "assemble$capitalizedVariant" }.configureEach {
        finalizedBy(verificationTask)
    }
}

registerFlutterApkAbiVerification("profile")
registerFlutterApkAbiVerification("release")
